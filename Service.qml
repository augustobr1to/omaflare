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
  // Under Attack and Development Mode requests waiting for a fresh read of
  // the zone's setting: every change is planned from what Cloudflare says
  // now, never from the cached value, which the dashboard may have changed.
  property var _pendingAttack: ({})
  property var _pendingDev: ({})
  // Reads waiting for a free reader.
  property var _readQueue: []
  property string lastError: ""
  property string errorKind: ""
  property string flashKey: ""
  // A level named by the status, such as the one kept by an "off" that found
  // the zone no longer Under Attack.
  property string flashArg: ""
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

  function flash(key, arg) {
    flashArg = arg || ""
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
    var gen = _secGen[key.slice(4)] || 0
    var queue = _readQueue.slice()
    for (var q = 0; q < queue.length; q++) {
      if (queue[q].key !== key) continue
      // Already waiting: it starts later, so it answers under today's generation.
      queue[q] = { key: key, command: command, gen: gen }
      _readQueue = queue
      return
    }
    queue.push({ key: key, command: command, gen: gen })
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

  // A read of `key` waiting in the queue or running on a reader.
  function readPending(key) {
    for (var q = 0; q < _readQueue.length; q++) if (_readQueue[q].key === key) return true
    for (var i = 0; i < readers.count; i++) {
      var worker = readers.objectAt(i)
      if (worker && worker.busy && worker.key === key) return true
    }
    return false
  }

  function readFinished(key, gen, exitCode, out, err) {
    loading = setIn(loading, key, undefined)
    var id = key.slice(4)
    if (key.indexOf("dns:") !== 0 && gen !== (_secGen[id] || 0)) {
      // Started before an action or a change request on this zone: read
      // again, unless a newer read of it is already waiting or running.
      var again = zoneById(id)
      if (readPending(key)) loading = setIn(loading, key, true)
      else if (again && key.indexOf("sec:") === 0) loadSecurity(again, true)
      else if (again && _pendingDev[id] !== undefined) runRead(key, Model.settingCommand(id, "development_mode"))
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
      // An Under Attack request that waited for this read is planned from it.
      if (_pendingAttack[id] !== undefined) {
        var on = _pendingAttack[id]
        _pendingAttack = setIn(_pendingAttack, id, undefined)
        var zone = zoneById(id)
        if (zone) applyAttack(zone, on, Model.freshValue(exitCode, out, "security_level"))
      }
    } else if (key.indexOf("dev:") === 0) {
      if (exitCode !== 0) fail(err)
      if (_pendingDev[id] !== undefined) {
        var devOn = _pendingDev[id]
        _pendingDev = setIn(_pendingDev, id, undefined)
        var devZone = zoneById(id)
        if (devZone) applyDev(devZone, devOn, Model.freshValue(exitCode, out, "development_mode"))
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

  // Read a zone's setting afresh for a change request. A read of it already
  // under way started before the request, so it is redone (see readFinished).
  function readFresh(zone, prefix, command) {
    if (command.length === 0) return false
    bumpGen(zone.id)
    runRead(prefix + zone.id, command)
    return true
  }

  // The current setting couldn't be read, so nothing was changed.
  function readFailed() {
    if (errorKind !== "auth") errorKind = "readFailed"
  }

  // Turn Development Mode on or off. Returns "reading first" (the change is
  // planned once a fresh read of the zone's setting arrives), "busy" or
  // "unknown zone"; the outcome shows on the status line.
  function setDevMode(zone, on) {
    if (!zone) return "unknown zone"
    if (demoing) return applyDev(zone, on, zone.devSeconds > 0 ? "on" : "off")
    if (actionProc.busy) return "busy"
    _pendingDev = setIn(_pendingDev, zone.id, on)
    if (readFresh(zone, "dev:", Model.settingCommand(zone.id, "development_mode"))) return "reading first"
    _pendingDev = setIn(_pendingDev, zone.id, undefined)
    return "unknown zone"
  }

  // Carry out a Development Mode request, planned from `fresh` ("on", "off",
  // or "" when the read failed or timed out).
  function applyDev(zone, on, fresh) {
    var d = Model.devDecision(fresh, on)
    if (d.reply === "read failed") { readFailed(); return d.reply }
    if (demoing) {
      if (d.write) {
        var list = []
        for (var i = 0; i < zones.length; i++) {
          var z = zones[i]
          if (z.id === zone.id) { var copy = {}; for (var k in z) copy[k] = z[k]; copy.devSeconds = on ? 10800 : 0; z = copy }
          list.push(z)
        }
        zones = list
      }
      flash(d.flash)
      return d.reply
    }
    if (!d.write) {
      // Already as asked, perhaps from the dashboard: show it, change nothing.
      flash(d.flash)
      loadZones()
      return d.reply
    }
    if (!runAction(Model.devModeCommand(zone.id, on), zone.id, d.flash)) {
      // Another change was running; say so rather than drop it quietly.
      lastError = ""
      errorKind = "devBusy"
      return "busy"
    }
    return d.reply
  }

  // Turn Under Attack on or off. Returns "reading level first" (the change is
  // planned once a fresh read of the zone's level arrives), "busy" or
  // "unknown zone"; the outcome shows on the status line. The level is always
  // read again first, so a level set from the dashboard since the last read
  // is neither overwritten nor saved as the one to restore.
  function setUnderAttack(zone, on) {
    if (!zone) return "unknown zone"
    if (demoing) return applyAttack(zone, on, security[zone.id] || "medium")
    if (actionProc.busy) return "busy"
    _pendingAttack = setIn(_pendingAttack, zone.id, on)
    if (readFresh(zone, "sec:", Model.settingCommand(zone.id, "security_level"))) return "reading level first"
    _pendingAttack = setIn(_pendingAttack, zone.id, undefined)
    return "unknown zone"
  }

  // Carry out an Under Attack request, planned from `fresh`, the level read
  // just now ("" when the read failed or timed out). Returns what happened:
  //   "ok", "restored to medium", "already on", "not on; kept <level>",
  //   "read failed" or "busy".
  function applyAttack(zone, on, fresh) {
    var d = Model.attackDecision(fresh, on, levelsBefore, zone.id)
    if (d.reply === "read failed") { readFailed(); return d.reply }
    if (demoing) {
      if (d.write) security = setIn(security, zone.id, d.level)
      flash(d.flash, d.kept)
      return d.reply
    }
    if (!d.write) {
      // An "off" that found another level drops the stale saved one.
      if (d.levels !== null) storeLevels(d.levels)
      flash(d.flash, d.kept)
      return d.reply
    }
    if (!runAction(Model.securityCommand(zone.id, d.level), zone.id, d.flash)) {
      // Another change was running; say so rather than drop it quietly.
      lastError = ""
      errorKind = "attackBusy"
      return "busy"
    }
    _actionAttackOff = !on
    if (d.levels !== null) storeLevels(d.levels)
    security = setIn(security, zone.id, d.level)
    return d.reply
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
