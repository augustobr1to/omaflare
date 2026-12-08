import QtQuick
import Quickshell
import "Model.js" as Model

// Talks to the Cloudflare CLI, `cf`. Every command goes in as an argv list,
// never through a shell, so nothing the API returns can become a command.
//
// Network: every `cf` call except `cf auth whoami` reaches the Cloudflare
// API. While the panel is closed only `cf auth whoami` runs, every
// refreshIntervalMin (default 10). Zones are read when the panel opens and
// every minute while it stays open; DNS records and a zone's security level
// only when you open them.
Item {
  id: root
  visible: false

  property var settings: ({})
  property bool panelOpen: false
  // "connected", "attack", "signedout" or "large": canned data, run nothing.
  property string demo: ""
  readonly property bool demoing: demo !== ""

  readonly property int idleInterval: {
    var m = Number(settings && settings.refreshIntervalMin)
    return Math.max(1, Math.min(1440, isFinite(m) && m > 0 ? m : 10)) * 60000
  }

  property bool installed: true
  // Nothing runs until `which` has answered, so a missing CLI never gets spawned.
  property bool probed: false
  property var whoami: Model.parseWhoami("")
  property var zones: []
  property bool zonesLoaded: false
  readonly property bool loadingZones: zonesProc.running
  // DNS records and security level by zone id, and what is loading.
  property var records: ({})
  property var security: ({})
  property var loading: ({})
  // The level each zone had before Under Attack, so turning it off restores
  // it. Kept in the plugin's `levelsBefore` setting so a shell reload between
  // on and off doesn't lose it; `persistLevels` asks the panel to save it.
  signal persistLevels(var levels)
  readonly property var levelsBefore: _levelsLocal !== null ? _levelsLocal
    : Model.parseLevelsBefore(settings ? settings.levelsBefore : null)
  property var _levelsLocal: null
  // Under Attack requests waiting for the zone's level to be read first.
  property var _pendingAttack: ({})
  // Reads waiting for a free reader.
  property var _readQueue: []
  property string lastError: ""
  property string errorKind: ""
  property string flashKey: ""
  property string _flashOnSuccess: ""
  property string _actionZone: ""
  // Set while the running action is an Under Attack "off", so its saved level
  // is dropped only if Cloudflare accepted it.
  property bool _actionAttackOff: false
  // A generation per zone, bumped when an action on it starts and ends. A
  // security read started under an older generation may describe the level
  // from before the action, so its answer is dropped and the read redone.
  property var _secGen: ({})
  readonly property bool busy: actionProc.busy

  readonly property bool signedIn: whoami.authenticated
  // A zone left in Development Mode or Under Attack: worth the bar's color.
  readonly property bool somethingOn: {
    for (var i = 0; i < zones.length; i++) if (zones[i].devSeconds > 0 || security[zones[i].id] === "under_attack") return true
    return false
  }

  function flash(key) {
    flashKey = key
    flashTimer.restart()
  }

  function setIn(map, key, value) {
    var next = {}
    for (var k in map) if (k !== key) next[k] = map[k]
    if (value !== undefined) next[key] = value
    return next
  }

  function applyDemo() {
    if (demo === "") {
      whoami = Model.parseWhoami("")
      zones = []
      zonesLoaded = false
      records = ({})
      security = ({})
      Qt.callLater(refresh)
      return
    }
    var canned = Model.demo(demo)
    installed = true
    lastError = ""
    errorKind = ""
    whoami = Model.parseWhoami(canned.whoami)
    zones = Model.parseZones(canned.zones).zones
    zonesLoaded = true
    var sec = {}
    if (zones.length > 0) sec[zones[0].id] = canned.security
    security = sec
    records = ({})
  }

  function refresh() {
    if (demoing || !probed) return
    if (!installed) { whichProc.start(["which", "cf"]); return }
    whoamiProc.start(Model.whoamiCommand())
  }

  function loadZones() {
    if (demoing || !probed || !installed || !signedIn) return
    zonesProc.start(Model.zonesCommand())
  }

  function loadRecords(zone, force) {
    if (!zone) return
    if (demoing) { records = setIn(records, zone.id, Model.parseRecords(Model.demo(demo).records)); return }
    if (!force && records[zone.id]) return
    var command = Model.recordsCommand(zone.id)
    if (command.length === 0 || loading["dns:" + zone.id]) return
    runRead("dns:" + zone.id, command)
  }

  function loadSecurity(zone, force) {
    if (!zone || demoing || (!force && security[zone.id] !== undefined)) return
    var command = Model.settingCommand(zone.id, "security_level")
    if (command.length === 0 || loading["sec:" + zone.id]) return
    runRead("sec:" + zone.id, command)
  }

  function bumpGen(id) {
    if (id === "") return
    _secGen = setIn(_secGen, id, (_secGen[id] || 0) + 1)
  }

  // Start a read on a free reader, or queue it until one is free.
  function runRead(key, command) {
    loading = setIn(loading, key, true)
    for (var q = 0; q < _readQueue.length; q++) if (_readQueue[q].key === key) return
    var queue = _readQueue.slice()
    queue.push({ key: key, command: command, gen: _secGen[key.slice(4)] || 0 })
    _readQueue = queue
    pumpReads()
  }

  function pumpReads() {
    for (var i = 0; i < readers.count && _readQueue.length > 0; i++) {
      var worker = readers.objectAt(i)
      if (!worker || worker.busy) continue
      var queue = _readQueue.slice()
      var job = queue.shift()
      _readQueue = queue
      worker.key = job.key
      worker.gen = job.gen
      worker.start(job.command)
    }
  }

  function readFinished(key, gen, exitCode, out, err) {
    loading = setIn(loading, key, undefined)
    var id = key.slice(4)
    if (key.indexOf("sec:") === 0 && gen !== (_secGen[id] || 0)) {
      // Started before an action on this zone finished: read again.
      var again = zoneById(id)
      if (again) loadSecurity(again, true)
      Qt.callLater(pumpReads)
      return
    }
    if (key.indexOf("dns:") === 0) {
      var parsed = Model.parseRecords(out)
      if (exitCode === 0 && parsed.ok) records = setIn(records, id, parsed)
      else fail(err)
    } else if (key.indexOf("sec:") === 0) {
      var setting = Model.parseSetting(out)
      if (exitCode === 0 && setting.ok) security = setIn(security, id, setting.value)
      else fail(err)
      // An Under Attack request that waited for this read goes ahead now.
      if (_pendingAttack[id] !== undefined) {
        var on = _pendingAttack[id]
        _pendingAttack = setIn(_pendingAttack, id, undefined)
        var zone = zoneById(id)
        if (zone && security[id] !== undefined && setUnderAttack(zone, on) === "busy") {
          // Another change was running; say so rather than drop it quietly.
          lastError = ""
          errorKind = "attackBusy"
        }
      }
    }
    Qt.callLater(pumpReads)
  }

  function zoneById(id) {
    for (var i = 0; i < zones.length; i++) if (zones[i].id === id) return zones[i]
    return null
  }

  function fail(stderr) {
    errorKind = Model.classifyError(stderr)
    lastError = Model.firstLine(stderr)
    if (errorKind === "auth") whoami = Model.parseWhoami(JSON.stringify({ authenticated: false, profile: { name: whoami.profile } }))
  }

  function runAction(command, zoneId, flashKey) {
    if (command.length === 0 || actionProc.running) return false
    if (demoing) { flash(flashKey); return true }
    lastError = ""
    errorKind = ""
    if (!actionProc.start(command)) return false
    _actionZone = zoneId
    _flashOnSuccess = flashKey
    _actionAttackOff = false
    bumpGen(zoneId)
    return true
  }

  function setDevMode(zone, on) {
    if (!zone) return false
    if (demoing) {
      var list = []
      for (var i = 0; i < zones.length; i++) {
        var z = zones[i]
        if (z.id === zone.id) { var copy = {}; for (var k in z) copy[k] = z[k]; copy.devSeconds = on ? 10800 : 0; z = copy }
        list.push(z)
      }
      zones = list
      flash(on ? "devOn" : "devOff")
      return true
    }
    return runAction(Model.devModeCommand(zone.id, on), zone.id, on ? "devOn" : "devOff")
  }

  // Turn Under Attack on or off. Returns what happened, for the panel and IPC:
  //   "ok", "restored to medium", "reading level first", "already on",
  //   "not on", "busy" or "unknown level". Nothing changes while the zone's
  //   current level is unknown: it is read first and the request carried out
  //   once it arrives, so "off" never lowers a zone that wasn't Under Attack.
  function setUnderAttack(zone, on) {
    if (!zone) return "unknown zone"
    var current = security[zone.id]
    if (current === undefined && demoing) current = "medium"
    if (current === undefined) {
      _pendingAttack = setIn(_pendingAttack, zone.id, on)
      loadSecurity(zone, true)
      return "reading level first"
    }
    var plan = Model.attackPlan(current, on, levelsBefore[zone.id])
    if (!plan.ok) return plan.reason === "already" ? "already on" : plan.reason === "notOn" ? "not on" : "unknown level"
    var flashKey = on ? "attackOn" : (plan.fallback ? "attackOffMedium" : "attackOff")
    if (demoing) { security = setIn(security, zone.id, plan.level); flash(flashKey); return plan.fallback ? "restored to medium" : "ok" }
    if (!runAction(Model.securityCommand(zone.id, plan.level), zone.id, flashKey)) return "busy"
    _actionAttackOff = !on
    var saved = Model.levelsBeforeAttack(levelsBefore, zone.id, on, plan)
    if (saved !== null) storeLevels(saved)
    security = setIn(security, zone.id, plan.level)
    return plan.fallback ? "restored to medium" : "ok"
  }

  function storeLevels(next) {
    _levelsLocal = next
    persistLevels(next)
  }

  // Refresh from the header, the bar or IPC: zones again, and every security
  // level already shown read again, since the dashboard may have changed it.
  function refreshAll() {
    refresh()
    loadZones()
    var known = Object.keys(security)
    if (known.length === 0) return
    security = ({})
    for (var i = 0; i < known.length; i++) {
      var zone = zoneById(known[i])
      if (zone) loadSecurity(zone, true)
    }
  }

  // `r` on a zone: read everything about it again, its level included.
  function refreshZone(zone) {
    refresh()
    loadZones()
    if (!zone) return
    if (security[zone.id] !== undefined) {
      security = setIn(security, zone.id, undefined)
      loadSecurity(zone, true)
    }
    if (records[zone.id]) loadRecords(zone, true)
  }

  function purge(zone) {
    return zone ? runAction(Model.purgeCommand(zone.id), zone.id, "purged") : false
  }

  function login() { if (!demoing) Quickshell.execDetached(Model.loginCommand()); afterLogin.restart() }
  function logout() { if (!demoing) Quickshell.execDetached(Model.logoutCommand()); afterLogin.restart() }

  function openDashboard(zone) {
    if (!demoing) Quickshell.execDetached(["xdg-open", Model.dashboardUrl(zone)])
  }

  function copy(text) {
    var value = String(text || "")
    if (value === "") return false
    if (!demoing) Quickshell.execDetached(["wl-copy", "--", value])
    flash("copied")
    return true
  }

  onPanelOpenChanged: if (panelOpen) { refresh(); loadZones() }
  onSignedInChanged: if (signedIn && panelOpen) loadZones()
  onDemoChanged: applyDemo()
  Component.onCompleted: if (demoing) applyDemo()

  Timer {
    interval: root.panelOpen ? 60000 : root.idleInterval
    running: !root.demoing && root.probed && root.installed
    repeat: true
    triggeredOnStart: true
    onTriggered: { root.refresh(); if (root.panelOpen) root.loadZones() }
  }

  // After a login or logout in the terminal, look again a few times.
  Timer {
    id: afterLogin
    interval: 5000
    repeat: true
    property int tries: 0
    onRunningChanged: if (running) tries = 0
    onTriggered: {
      tries++
      root.refresh()
      if (tries >= 12) stop()
    }
  }

  Timer {
    id: flashTimer
    interval: 2400
    onTriggered: root.flashKey = ""
  }

  Run {
    id: whichProc
    Component.onCompleted: start(["which", "cf"])
    onFinished: function(exitCode, out, err) {
      root.probed = true
      if (root.demoing) return
      root.installed = exitCode === 0
      if (root.installed) root.refresh()
    }
  }

  Run {
    id: whoamiProc
    onFinished: function(exitCode, out, err) {
      if (root.demoing) return
      var parsed = Model.parseWhoami(out)
      if (parsed.ok) root.whoami = parsed
      else if (exitCode !== 0) root.fail(err)
    }
  }

  Run {
    id: zonesProc
    onFinished: function(exitCode, out, err) {
      if (root.demoing) return
      var parsed = Model.parseZones(out)
      if (exitCode === 0 && parsed.ok) {
        root.zones = parsed.zones
        root.zonesLoaded = true
        if (root.errorKind !== "") { root.lastError = ""; root.errorKind = "" }
      } else {
        root.fail(err)
      }
    }
  }

  Run {
    id: actionProc
    timeout: 60000
    onFinished: function(exitCode, out, err) {
      if (exitCode === 0) root.flash(root._flashOnSuccess)
      else root.fail(err)
      var id = root._actionZone
      var cleared = Model.levelsAfterAttack(root.levelsBefore, id, !root._actionAttackOff, exitCode === 0)
      if (cleared !== null) root.storeLevels(cleared)
      root._actionAttackOff = false
      // Whatever the outcome, read the zone's level again rather than trust
      // the optimistic one; reads started before now are stale.
      root.bumpGen(id)
      root.security = root.setIn(root.security, id, undefined)
      var zone = root.zoneById(id)
      if (zone) root.loadSecurity(zone, true)
      root.loadZones()
    }
  }

  // Two reads at a time: records and a security level can load together.
  Instantiator {
    id: readers
    model: 2
    delegate: Run {
      property string key: ""
      property int gen: 0
      onFinished: function(exitCode, out, err) { root.readFinished(key, gen, exitCode, out, err) }
    }
  }
}
