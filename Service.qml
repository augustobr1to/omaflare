import QtQuick
import Quickshell
import Quickshell.Io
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
  // The level a zone had before Under Attack, so turning it off restores it.
  property var _levelBefore: ({})
  property string lastError: ""
  property string errorKind: ""
  property string flashKey: ""
  property string _flashOnSuccess: ""
  property string _actionZone: ""
  readonly property bool busy: actionProc.running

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
    if (!installed) { if (!whichProc.running) whichProc.running = true; return }
    if (!whoamiProc.running) whoamiProc.running = true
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

  function loadSecurity(zone) {
    if (!zone || demoing || security[zone.id] !== undefined) return
    var command = Model.settingCommand(zone.id, "security_level")
    if (command.length === 0 || loading["sec:" + zone.id]) return
    runRead("sec:" + zone.id, command)
  }

  function runRead(key, command) {
    for (var i = 0; i < readers.count; i++) {
      var worker = readers.objectAt(i)
      if (worker && !worker.busy) {
        loading = setIn(loading, key, true)
        worker.start(key, command)
        return
      }
    }
  }

  function readFinished(key, exitCode, out, err) {
    loading = setIn(loading, key, undefined)
    var id = key.slice(4)
    if (key.indexOf("dns:") === 0) {
      var parsed = Model.parseRecords(out)
      if (exitCode === 0 && parsed.ok) records = setIn(records, id, parsed)
      else fail(err)
    } else if (key.indexOf("sec:") === 0) {
      var setting = Model.parseSetting(out)
      if (exitCode === 0 && setting.ok) security = setIn(security, id, setting.value)
    }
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
    _actionZone = zoneId
    _flashOnSuccess = flashKey
    return actionProc.start(command)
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

  function setUnderAttack(zone, on) {
    if (!zone) return false
    var current = security[zone.id]
    var level = on ? "under_attack" : (_levelBefore[zone.id] || "medium")
    if (on && current && current !== "under_attack") _levelBefore = setIn(_levelBefore, zone.id, current)
    if (demoing) { security = setIn(security, zone.id, level); flash(on ? "attackOn" : "attackOff"); return true }
    if (!runAction(Model.securityCommand(zone.id, level), zone.id, on ? "attackOn" : "attackOff")) return false
    security = setIn(security, zone.id, level)
    return true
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

  Process {
    id: whichProc
    command: ["which", "cf"]
    running: true
    onExited: function(exitCode) {
      root.probed = true
      if (root.demoing) return
      root.installed = exitCode === 0
      if (root.installed) root.refresh()
    }
  }

  Process {
    id: whoamiProc
    command: Model.whoamiCommand()
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (root.demoing) return
        var parsed = Model.parseWhoami(text)
        if (parsed.ok) root.whoami = parsed
      }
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
    onFinished: function(exitCode, out, err) {
      if (exitCode === 0) root.flash(root._flashOnSuccess)
      else {
        root.fail(err)
        // Undo the optimistic level; the next read tells the truth.
        root.security = root.setIn(root.security, root._actionZone, undefined)
      }
      root.loadZones()
    }
  }

  // Two reads at a time: records and a security level can load together.
  Instantiator {
    id: readers
    model: 2
    delegate: Process {
      id: worker
      property string key: ""
      property bool busy: false
      property bool gotExit: false
      property int gotStreams: 0
      property int code: -1
      property string out: ""
      property string err: ""

      function start(k, command) {
        key = k
        busy = true
        gotExit = false
        gotStreams = 0
        out = ""
        err = ""
        worker.command = command
        worker.running = true
      }

      function settle() {
        if (!busy || !gotExit || gotStreams < 2) return
        busy = false
        root.readFinished(key, code, out, err)
      }

      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: { worker.out = String(text || ""); worker.gotStreams++; worker.settle() }
      }
      stderr: StdioCollector {
        waitForEnd: true
        onStreamFinished: { worker.err = String(text || "").slice(0, 4096); worker.gotStreams++; worker.settle() }
      }
      onExited: function(exitCode) {
        code = exitCode
        gotExit = true
        settle()
      }
    }
  }
}
