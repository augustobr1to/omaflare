import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Omaflare: Cloudflare zones from the bar, through the Cloudflare CLI (`cf`).
//
// The bar shows the icon alone, in the urgent color while a zone is left in
// Development Mode or Under Attack. The panel follows the composition of
// Omarchy's agents panel and of Omascale: a hero with square buttons in its
// corner, then one block per zone (name, quick actions, then labelled lines),
// with its DNS records folding out underneath.
//
// Keyboard: j/k or arrows move, Enter shows DNS records, x purge (twice),
// m Development Mode, u Under Attack, o dashboard, c copy (then a digit or
// Enter), i details, / search, r refresh, Esc closes.
Panel {
  id: omaflare
  moduleName: "augustobr1to.omaflare"
  ipcTarget: "augustobr1to.omaflare"
  manageIpc: false

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property real labelColumnRatio: 0.3

  readonly property int dashIndex: 0
  readonly property int refreshIndex: 1
  readonly property int accountIndex: 2
  readonly property int firstZone: 3
  property string query: ""
  property string demoState: ""
  readonly property var filtered: Model.filterZones(cf.zones, query, 40)
  readonly property var shownZones: filtered.shown
  readonly property int zoneCount: shownZones.length
  readonly property bool searchable: cf.zones.length > 8
  readonly property int lastIndex: firstZone + Math.max(0, zoneCount - 1)
  property int cursor: firstZone
  property bool cursorActive: false
  property string copyFor: ""
  property int copyIndex: 0
  property string detailsFor: ""
  property string dnsFor: ""
  // Purge, Development Mode and Under Attack wait for a second press on the
  // same zone: "<action>:<zone id>" while armed.
  property string armed: ""
  readonly property string armedZoneId: Model.armedZone(armed)

  readonly property var selectedZone: cursor >= firstZone && cursor - firstZone < zoneCount ? shownZones[cursor - firstZone] : null

  readonly property bool vertical: bar ? bar.vertical : false
  readonly property string labelMode: String(setting("label", "Off"))
  readonly property string barLabel: {
    if (vertical || labelMode === "Off") return ""
    if (labelMode === "Title") return "Omaflare"
    if (labelMode === "Profile") return cf.signedIn ? cf.whoami.profile : ""
    return ""
  }
  readonly property real openPanelIndicatorWidth: barLabel !== "" ? button.paintedContentWidth : 0

  readonly property string stateText: !cf.installed ? strings.t("meta.missing")
    : !cf.whoami.ok ? strings.t("meta.checking")
    : !cf.signedIn ? strings.t("meta.signedOut")
    : cf.zonesLoaded ? strings.tn("meta.zones", cf.zones.length).arg(Commons.I18n.formatNumber(cf.zones.length)).arg(cf.whoami.profile || "default")
    : strings.t("meta.signedIn").arg(cf.whoami.profile || "default")

  function hoverAt(index) {
    cursorActive = true
    cursor = index
  }

  function zoneById(id) {
    for (var i = 0; i < cf.zones.length; i++) if (cf.zones[i].id === id) return cf.zones[i]
    return null
  }

  function zoneByName(name) { return Model.zoneByName(cf.zones, name) }

  function toggleCopy(zone) {
    if (!zone) return
    copyFor = copyFor === zone.id ? "" : zone.id
    copyIndex = 0
  }

  function copyChoice(index) {
    var options = Model.copyOptions(zoneById(copyFor))
    if (index < 0 || index >= options.length) return
    cf.copy(options[index].value)
    copyFor = ""
  }

  function toggleDetails(zone) {
    if (!zone) return
    detailsFor = detailsFor === zone.id ? "" : zone.id
    if (detailsFor !== "") cf.loadSecurity(zone)
  }

  function toggleDns(zone) {
    if (!zone) return
    dnsFor = dnsFor === zone.id ? "" : zone.id
    if (dnsFor !== "") cf.loadRecords(zone, false)
  }

  // First press arms, second fires. Returns true when it fired.
  function confirm(action, zone) {
    if (!zone) return false
    var step = Model.arm(armed, action, zone.id)
    armed = step.armed
    if (step.fire) armTimer.stop()
    else armTimer.restart()
    return step.fire
  }

  function purge(zone) {
    if (confirm("purge", zone)) cf.purge(zone)
  }

  function toggleDev(zone) {
    if (confirm("dev", zone)) cf.setDevMode(zone, zone.devSeconds <= 0)
  }

  function toggleAttack(zone) {
    if (!zone) return
    // Read the level on the first press, so the second knows which way to go.
    if (cf.security[zone.id] === undefined) cf.loadSecurity(zone, false)
    if (confirm("attack", zone)) cf.setUnderAttack(zone, cf.security[zone.id] !== "under_attack")
  }

  // What the armed action will do, for the status line.
  function armedText() {
    var zone = zoneById(armedZoneId)
    if (!zone) return ""
    var action = Model.armedAction(armed)
    if (action === "purge") return strings.t("purge.confirm").arg(zone.name)
    if (action === "dev") return (zone.devSeconds > 0 ? strings.t("dev.confirmOff") : strings.t("dev.confirmOn")).arg(zone.name)
    var level = cf.security[zone.id]
    if (level === undefined) return strings.t("attack.confirm").arg(zone.name)
    return (level === "under_attack" ? strings.t("attack.confirmOff") : strings.t("attack.confirmOn")).arg(zone.name)
  }

  // Applied locally first so the panel redraws at once; the shell.json write
  // comes back through the bar as the same value.
  function persistSettings(values) {
    var entry = { id: omaflare.moduleName }
    for (var existing in omaflare.settings) if (existing !== "id") entry[existing] = omaflare.settings[existing]
    for (var key in values) entry[key] = values[key]
    omaflare.settings = entry
    if (omaflare.bar && omaflare.bar.shell && typeof omaflare.bar.shell.updateEntryInline === "function")
      omaflare.bar.shell.updateEntryInline(omaflare.moduleName, entry)
  }

  function moveCursor(dx, dy) {
    if (copyFor !== "") {
      if (dx !== 0) {
        var count = Model.copyOptions(zoneById(copyFor)).length
        copyIndex = Math.max(0, Math.min(count - 1, copyIndex + dx))
        return
      }
      copyFor = ""
    }
    if (!cursorActive) { cursorActive = true; return }
    cursor = Math.max(0, Math.min(lastIndex, cursor + (dy !== 0 ? dy : dx)))
  }

  function activate() {
    if (copyFor !== "") { copyChoice(copyIndex); return }
    if (cursor === dashIndex) cf.openDashboard(null)
    else if (cursor === refreshIndex) { cf.refreshAll() }
    else if (cursor === accountIndex) { if (cf.signedIn) cf.logout(); else cf.login() }
    else toggleDns(selectedZone)
  }

  function statusText(zone) {
    if (zone.paused) return strings.t("zone.paused")
    return strings.t("zone." + zone.status)
  }

  function devText(zone) {
    var m = Model.minutesLeft(zone.devSeconds)
    return m > 0 ? strings.tn("dev.on", m).arg(Commons.I18n.formatNumber(m)) : strings.t("dev.off")
  }

  function securityText(zone) {
    if (cf.loading["sec:" + zone.id] === true) return strings.t("loading")
    var level = cf.security[zone.id]
    if (level === undefined) return ""
    return levelText(level)
  }

  function levelText(level) {
    return Model.SECURITY_LEVELS.indexOf(level) !== -1 ? strings.t("security." + level) : level
  }

  // The status after a change; some name the level they left in place.
  function flashText() {
    var text = strings.t("status." + cf.flashKey)
    return cf.flashArg !== "" ? text.arg(levelText(cf.flashArg)) : text
  }

  function errorText() {
    if (cf.errorKind === "auth") return strings.t("error.auth")
    if (cf.errorKind === "denied") return strings.t("error.denied")
    if (cf.errorKind === "network") return strings.t("error.network")
    if (cf.errorKind === "rate") return strings.t("error.rate")
    if (cf.errorKind === "timeout") return strings.t("error.timeout")
    if (cf.errorKind === "attackBusy") return strings.t("error.attackBusy")
    if (cf.errorKind === "devBusy") return strings.t("error.devBusy")
    if (cf.errorKind === "readFailed") return strings.t("error.readFailed")
    return cf.lastError
  }

  function ensureVisible(item) {
    var flick = panel.loadedContent ? panel.loadedContent.flick : null
    if (!flick || !item) return
    var pos = item.mapToItem(flick.contentItem, 0, 0)
    var margin = Style.space(8)
    if (pos.y < flick.contentY + margin) flick.contentY = Math.max(0, pos.y - margin)
    else if (pos.y + item.height > flick.contentY + flick.height - margin)
      flick.contentY = Math.min(Math.max(0, flick.contentHeight - flick.height), pos.y + item.height + margin - flick.height)
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    cursorActive = false
    cursor = firstZone
    copyFor = ""
    armed = ""
    if (panel.loadedContent) panel.loadedContent.flick.contentY = 0
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  } else if (panel.loadedContent) {
    panel.loadedContent.search.text = ""
  }
  onLastIndexChanged: if (cursor > lastIndex) cursor = lastIndex
  onCursorChanged: {
    if (copyFor !== "" && (!selectedZone || selectedZone.id !== copyFor)) copyFor = ""
    if (armed !== "" && (!selectedZone || selectedZone.id !== armedZoneId)) armed = ""
  }

  Timer {
    id: armTimer
    interval: 4000
    onTriggered: omaflare.armed = ""
  }


  Service {
    id: cf
    settings: omaflare.settings
    panelOpen: omaflare.opened
    demo: omaflare.demoState
    // Only ever the user's own Under Attack choices, saved so "off" can put
    // back the level a zone had before.
    onPersistLevels: function(levels) { omaflare.persistSettings({ levelsBefore: levels }) }
  }

  ShellIpc {
    target: omaflare.ipcTarget
    function open(): void { omaflare.open() }
    function close(): void { omaflare.close() }
    function show(): void { omaflare.open() }
    function hide(): void { omaflare.close() }
    function toggle(): void { omaflare.toggle() }
    function refresh(): string { cf.refreshAll(); return "ok" }
    function status(): string {
      if (!cf.installed) return "missing"
      return cf.signedIn ? "signed in as " + (cf.whoami.profile || "default") : "signed out"
    }
    function zones(): string {
      var names = []
      for (var i = 0; i < cf.zones.length; i++) names.push(cf.zones[i].name)
      return names.join("\n")
    }
    function login(): string { cf.login(); return "ok" }
    function logout(): string { cf.logout(); return "ok" }
    // purge <zone>: purge everything cached for a zone, by name. No second
    // press here: a script asking is the confirmation.
    function purge(name: string): string {
      var z = omaflare.zoneByName(name)
      if (!z) return "unknown"
      return cf.purge(z) ? "ok" : "busy"
    }
    // devmode <zone> <on|off>: the zone's Development Mode is read again
    // first and changed only if it isn't already so. Replies reading first,
    // busy or unknown zone; the outcome shows on the status line.
    function devmode(name: string, value: string): string {
      var z = omaflare.zoneByName(name)
      if (!z) return "unknown"
      if (value !== "on" && value !== "off") return "value must be on or off"
      return cf.setDevMode(z, value === "on")
    }
    // attack <zone> <on|off>: Under Attack mode. The zone's level is always
    // read again first and the change planned from it: on saves that level
    // to restore, off only acts on a zone that is still Under Attack and
    // restores the saved level, or medium. Replies reading level first, busy
    // or unknown zone; the outcome (on, off, restored to medium, already on,
    // not on and kept, couldn't read) shows on the status line.
    function attack(name: string, value: string): string {
      var z = omaflare.zoneByName(name)
      if (!z) return "unknown"
      if (value !== "on" && value !== "off") return "value must be on or off"
      return cf.setUnderAttack(z, value === "on")
    }
    function dns(name: string): string {
      var z = omaflare.zoneByName(name)
      if (!z) return "unknown"
      omaflare.toggleDns(z)
      return omaflare.dnsFor !== "" ? "shown" : "hidden"
    }
    function details(name: string): string {
      var z = omaflare.zoneByName(name)
      if (!z) return "unknown"
      omaflare.toggleDetails(z)
      return omaflare.detailsFor !== "" ? "shown" : "hidden"
    }
    function dashboard(name: string): string {
      cf.openDashboard(name === "" ? null : omaflare.zoneByName(name))
      return "ok"
    }
    // copy <zone> <name|zoneId|accountId|nameServers>
    function copy(name: string, what: string): string {
      var z = omaflare.zoneByName(name)
      if (!z) return "unknown"
      var options = Model.copyOptions(z)
      for (var o = 0; o < options.length; o++) if (options[o].kind === what) return cf.copy(options[o].value) ? "ok" : "nothing to copy"
      return "this zone has no " + what
    }
    function search(text: string): string {
      omaflare.query = text
      if (panel.loadedContent) panel.loadedContent.search.text = text
      return String(omaflare.zoneCount)
    }
    // demo connected|attack|signedout|large; demo "" goes back to real.
    function demo(kind: string): string {
      omaflare.demoState = ["connected", "attack", "signedout", "large"].indexOf(kind) !== -1 ? kind : ""
      return omaflare.demoState || "real"
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: omaflare.bar
    text: "\u{E792}"
    dimmed: !cf.signedIn
    active: cf.signedIn && cf.somethingOn
    labelText: omaflare.barLabel
    tooltipText: cf.somethingOn ? strings.t("tooltip.somethingOn") : omaflare.stateText
    onPressed: function(b) {
      if (b === Qt.RightButton) cf.openDashboard(null)
      else if (b === Qt.MiddleButton) { cf.refreshAll() }
      else omaflare.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: omaflare
    bar: omaflare.bar
    open: omaflare.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(440))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(640))

    content: PanelKeyCatcher {
      id: keys
      property alias flick: flick
      property alias search: search
      blocked: search.activeFocus
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      onMoveRequested: function(dx, dy) { omaflare.moveCursor(dx, dy) }
      onActivateRequested: { if (!omaflare.cursorActive) omaflare.cursorActive = true; else omaflare.activate() }
      onCloseRequested: {
        if (omaflare.copyFor !== "") omaflare.copyFor = ""
        else if (omaflare.armed !== "") omaflare.armed = ""
        else omaflare.close()
      }
      onTabRequested: function(direction) { omaflare.switchPanel(direction) }
      onTextKey: function(t) {
        if (omaflare.copyFor !== "" && /^[1-9]$/.test(t)) { omaflare.copyChoice(parseInt(t, 10) - 1); return }
        var k = t.toLowerCase()
        // Zone keys act only on a zone the cursor visibly marks, so letters
        // typed into a panel that has no search field can't change a zone.
        var z = omaflare.cursorActive ? omaflare.selectedZone : null
        if ("xmuocid".indexOf(k) !== -1 && !z) { omaflare.cursorActive = true; return }
        if (k === "x") omaflare.purge(z)
        else if (k === "m") omaflare.toggleDev(z)
        else if (k === "u") omaflare.toggleAttack(z)
        else if (k === "o") cf.openDashboard(z)
        else if (k === "c") omaflare.toggleCopy(z)
        else if (k === "i") omaflare.toggleDetails(z)
        else if (k === "d") omaflare.toggleDns(z)
        else if (k === "r") cf.refreshZone(z)
        else if (k === "/" && search.visible) search.forceActiveFocus()
      }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: flick.width
          spacing: Style.space(14)

          PanelHero {
            width: parent.width
            foreground: omaflare.foreground
            fontFamily: omaflare.fontFamily
            iconOpacity: cf.signedIn ? 1.0 : 0.5
            title: "Omaflare"
            meta: omaflare.stateText
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: "\u{E792}"
                color: cf.somethingOn ? omaflare.urgent : omaflare.foreground
                font.family: omaflare.fontFamily
                font.pixelSize: Style.font.display
              }
            }
            trailingControl: Component {
              Row {
                spacing: Style.space(6)

                HeroButton {
                  fontFamily: omaflare.fontFamily
                  glyph: "\u{F03CC}"
                  tooltip: strings.t("dashboard")
                  hasCursor: omaflare.cursorActive && omaflare.cursor === omaflare.dashIndex
                  onHovered: omaflare.hoverAt(omaflare.dashIndex)
                  onClicked: cf.openDashboard(null)
                }

                HeroButton {
                  visible: cf.signedIn
                  fontFamily: omaflare.fontFamily
                  glyph: "\u{F0450}"
                  tooltip: strings.t("refresh")
                  opacity: cf.loadingZones ? 0.5 : 1
                  hasCursor: omaflare.cursorActive && omaflare.cursor === omaflare.refreshIndex
                  onHovered: omaflare.hoverAt(omaflare.refreshIndex)
                  onClicked: { cf.refreshAll() }
                }

                HeroButton {
                  visible: cf.installed
                  fontFamily: omaflare.fontFamily
                  glyph: cf.signedIn ? "\u{F0343}" : "\u{F0342}"
                  tooltip: cf.signedIn ? strings.t("logout") : strings.t("login")
                  hasCursor: omaflare.cursorActive && omaflare.cursor === omaflare.accountIndex
                  onHovered: omaflare.hoverAt(omaflare.accountIndex)
                  onClicked: { if (cf.signedIn) cf.logout(); else cf.login() }
                }
              }
            }
          }

          Text {
            width: parent.width
            visible: text !== ""
            textFormat: Text.PlainText
            text: omaflare.armed !== "" ? omaflare.armedText()
              : cf.flashKey !== "" ? omaflare.flashText()
              : cf.lastError !== "" || cf.errorKind !== "" ? omaflare.errorText() : ""
            color: omaflare.armed !== "" || (cf.flashKey === "" && (cf.lastError !== "" || cf.errorKind !== "")) ? omaflare.urgent : omaflare.dim
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          // Signed out: one click opens a terminal running `cf auth login`.
          Rectangle {
            visible: cf.installed && cf.whoami.ok && !cf.signedIn
            width: parent.width
            implicitHeight: loginText.implicitHeight + Style.space(20)
            radius: Style.cornerRadius
            color: Util.alpha(omaflare.accent, loginMouse.containsMouse ? 0.22 : 0.12)

            Text {
              id: loginText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.margins: Style.space(12)
              textFormat: Text.PlainText
              text: strings.t("login.needed")
              color: omaflare.foreground
              font.family: omaflare.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
            }

            MouseArea {
              id: loginMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: cf.login()
            }
          }

          PanelSeparator { foreground: omaflare.foreground; visible: cf.signedIn }

          Text {
            visible: cf.signedIn && cf.zones.length === 0
            width: parent.width
            textFormat: Text.PlainText
            text: cf.zonesLoaded ? strings.t("zones.empty") : strings.t("zones.loading")
            color: omaflare.dim
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          TextField {
            id: search
            visible: omaflare.searchable
            width: parent.width
            foreground: omaflare.foreground
            placeholderText: strings.t("search.placeholder")
            onVisibleChanged: if (!visible && text !== "") text = ""
            onTextChanged: {
              omaflare.query = text
              flick.contentY = 0
            }
            onAccepted: {
              if (omaflare.zoneCount > 0) omaflare.hoverAt(omaflare.firstZone)
              keys.forceActiveFocus()
            }
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Down || event.key === Qt.Key_Up) {
                if (event.key === Qt.Key_Down && omaflare.zoneCount > 0) omaflare.hoverAt(omaflare.firstZone)
                keys.forceActiveFocus()
                event.accepted = true
              } else if (event.key === Qt.Key_Escape) {
                if (search.text !== "") search.text = ""
                else keys.forceActiveFocus()
                event.accepted = true
              }
            }
          }

          Text {
            visible: cf.zones.length > 0 && omaflare.zoneCount === 0
            width: parent.width
            textFormat: Text.PlainText
            text: strings.t("zones.noMatch")
            color: omaflare.dim
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Column {
            width: parent.width
            visible: cf.signedIn && omaflare.zoneCount > 0
            spacing: Style.space(18)

            Repeater {
              model: omaflare.shownZones
              delegate: ZoneBlock {}
            }
          }

          Text {
            visible: omaflare.filtered.hidden > 0
            width: parent.width
            textFormat: Text.PlainText
            text: strings.tn("zones.more", omaflare.filtered.hidden).arg(Commons.I18n.formatNumber(omaflare.filtered.hidden))
            color: omaflare.dim
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
          }

          Text {
            visible: cf.signedIn
            width: parent.width
            topPadding: Style.space(2)
            textFormat: Text.PlainText
            text: strings.t("hint")
            color: omaflare.dim
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
          }
        }
      }
    }
  }

  component ZoneBlock: Column {
    id: block
    required property var modelData
    required property int index
    readonly property var zone: modelData
    readonly property int cursorIndex: omaflare.firstZone + index
    readonly property bool hasCursor: omaflare.cursorActive && omaflare.cursor === cursorIndex
    readonly property bool lit: hasCursor || headMouse.containsMouse
    readonly property bool devOn: zone.devSeconds > 0
    readonly property bool attackOn: cf.security[zone.id] === "under_attack"
    readonly property bool copying: omaflare.copyFor === zone.id
    readonly property bool detailed: omaflare.detailsFor === zone.id
    readonly property bool showingDns: omaflare.dnsFor === zone.id
    readonly property var dns: cf.records[zone.id]
    readonly property var copyOptions: copying ? Model.copyOptions(zone) : []

    width: parent ? parent.width : 0
    spacing: Style.space(8)
    onHasCursorChanged: if (hasCursor) omaflare.ensureVisible(block)

    Item {
      width: parent.width
      implicitHeight: Math.max(zoneIcon.implicitHeight, actions.implicitHeight)

      MouseArea {
        id: headMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: omaflare.hoverAt(block.cursorIndex)
        onClicked: omaflare.toggleDns(block.zone)
      }

      Text {
        id: zoneIcon
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: "\u{F059F}"
        color: block.devOn || block.attackOn ? omaflare.urgent : block.zone.status === "active" && !block.zone.paused ? omaflare.accent : omaflare.dim
        font.family: omaflare.fontFamily
        font.pixelSize: Style.font.heading
      }

      Text {
        id: nameText
        anchors.left: zoneIcon.right
        anchors.leftMargin: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        // Sized from the row's width, not from x, so a right-to-left layout
        // (which mirrors anchors) keeps the same room for the name.
        width: Math.max(0, Math.min(implicitWidth, parent.width - zoneIcon.width - actions.width - Style.space(18)))
        textFormat: Text.PlainText
        text: block.zone.name
        color: block.lit ? omaflare.accent : omaflare.foreground
        opacity: block.zone.status === "active" ? 1 : 0.6
        font.family: omaflare.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
        elide: Text.ElideRight
      }

      Row {
        id: actions
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(2)

        PanelActionButton {
          iconText: "\u{F00E2}"
          tooltipText: strings.t("action.purge")
          foreground: (omaflare.armed === "purge:" + block.zone.id) ? omaflare.urgent : omaflare.foreground
          hoverColor: (omaflare.armed === "purge:" + block.zone.id) ? omaflare.urgent : omaflare.accent
          fontFamily: omaflare.fontFamily
          enabled: !cf.busy
          opacity: enabled ? 1 : 0.3
          onHovered: function(h) { if (h) omaflare.hoverAt(block.cursorIndex) }
          onClicked: { omaflare.hoverAt(block.cursorIndex); omaflare.purge(block.zone) }
        }

        PanelActionButton {
          iconText: "\u{F05B7}"
          tooltipText: block.devOn ? strings.t("action.devOff") : strings.t("action.devOn")
          foreground: block.devOn || omaflare.armed === "dev:" + block.zone.id ? omaflare.urgent : omaflare.foreground
          hoverColor: omaflare.accent
          fontFamily: omaflare.fontFamily
          enabled: !cf.busy
          opacity: enabled ? 1 : 0.3
          onHovered: function(h) { if (h) omaflare.hoverAt(block.cursorIndex) }
          onClicked: { omaflare.hoverAt(block.cursorIndex); omaflare.toggleDev(block.zone) }
        }

        PanelActionButton {
          iconText: "\u{F0ECC}"
          tooltipText: block.attackOn ? strings.t("action.attackOff") : strings.t("action.attackOn")
          foreground: block.attackOn || omaflare.armed === "attack:" + block.zone.id ? omaflare.urgent : omaflare.foreground
          hoverColor: omaflare.accent
          fontFamily: omaflare.fontFamily
          enabled: !cf.busy
          opacity: enabled ? 1 : 0.3
          onHovered: function(h) { if (h) omaflare.hoverAt(block.cursorIndex) }
          onClicked: { omaflare.hoverAt(block.cursorIndex); omaflare.toggleAttack(block.zone) }
        }

        PanelActionButton {
          iconText: "\u{F01D6}"
          tooltipText: strings.t("action.dns")
          foreground: block.showingDns ? omaflare.accent : omaflare.foreground
          hoverColor: omaflare.accent
          fontFamily: omaflare.fontFamily
          onHovered: function(h) { if (h) omaflare.hoverAt(block.cursorIndex) }
          onClicked: omaflare.toggleDns(block.zone)
        }

        PanelActionButton {
          iconText: "\u{F018F}"
          tooltipText: strings.t("action.copy")
          foreground: omaflare.foreground
          hoverColor: omaflare.accent
          fontFamily: omaflare.fontFamily
          onHovered: function(h) { if (h) omaflare.hoverAt(block.cursorIndex) }
          onClicked: { omaflare.hoverAt(block.cursorIndex); omaflare.toggleCopy(block.zone) }
        }

        PanelActionButton {
          iconText: "\u{F03CC}"
          tooltipText: strings.t("action.dashboard")
          foreground: omaflare.foreground
          hoverColor: omaflare.accent
          fontFamily: omaflare.fontFamily
          onHovered: function(h) { if (h) omaflare.hoverAt(block.cursorIndex) }
          onClicked: cf.openDashboard(block.zone)
        }

        PanelActionButton {
          iconText: block.detailed ? "\u{F0143}" : "\u{F0140}"
          tooltipText: strings.t("action.details")
          foreground: omaflare.foreground
          hoverColor: omaflare.accent
          fontFamily: omaflare.fontFamily
          onHovered: function(h) { if (h) omaflare.hoverAt(block.cursorIndex) }
          onClicked: omaflare.toggleDetails(block.zone)
        }
      }
    }

    Flow {
      visible: block.copying
      width: parent.width
      spacing: Style.space(6)

      Repeater {
        model: block.copyOptions

        Rectangle {
          id: chip
          required property var modelData
          required property int index
          readonly property bool hot: chipMouse.containsMouse || omaflare.copyIndex === index
          implicitWidth: chipText.implicitWidth + Style.space(16)
          implicitHeight: chipText.implicitHeight + Style.space(10)
          radius: Style.cornerRadius
          color: Util.alpha(hot ? omaflare.accent : omaflare.foreground, hot ? 0.16 : 0.05)

          Text {
            id: chipText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: strings.t("copy.chip").arg(Commons.I18n.formatNumber(chip.index + 1)).arg(strings.t("copy." + chip.modelData.kind))
            color: chip.hot ? omaflare.accent : omaflare.foreground
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.caption
          }

          MouseArea {
            id: chipMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onEntered: omaflare.copyIndex = chip.index
            onClicked: omaflare.copyChoice(chip.index)
          }

          PanelToolTip {
            visible: chipMouse.containsMouse
            fontFamily: omaflare.fontFamily
            text: chip.modelData.value
          }
        }
      }
    }

    ValueRow {
      label: strings.t("row.status")
      value: block.zone.plan !== "" ? strings.t("status.withPlan").arg(omaflare.statusText(block.zone)).arg(block.zone.plan) : omaflare.statusText(block.zone)
      alarming: block.zone.status !== "active" || block.zone.paused
    }

    ValueRow {
      visible: block.devOn
      label: strings.t("row.dev")
      value: omaflare.devText(block.zone)
      alarming: true
    }

    ValueRow {
      visible: omaflare.securityText(block.zone) !== "" && (block.detailed || block.attackOn)
      label: strings.t("row.security")
      value: omaflare.securityText(block.zone)
      alarming: block.attackOn
    }

    ValueRow {
      visible: block.detailed && block.zone.accountName !== ""
      label: strings.t("row.account")
      value: block.zone.accountName
    }

    ValueRow {
      visible: block.detailed && block.zone.nameServers.length > 0
      label: strings.t("row.nameServers")
      value: block.zone.nameServers.join(", ")
    }

    ValueRow {
      visible: block.detailed && !block.devOn
      label: strings.t("row.dev")
      value: strings.t("dev.off")
    }

    // DNS records, folded out under the zone. A click copies the content.
    Column {
      visible: block.showingDns
      width: parent.width
      spacing: Style.space(4)
      topPadding: Style.space(2)

      Text {
        visible: !block.dns || block.dns.records.length === 0
        width: parent.width
        textFormat: Text.PlainText
        text: cf.loading["dns:" + block.zone.id] === true || !block.dns ? strings.t("loading") : strings.t("dns.empty")
        color: omaflare.dim
        font.family: omaflare.fontFamily
        font.pixelSize: Style.font.caption
      }

      Repeater {
        model: block.dns ? block.dns.records : []

        Item {
          id: record
          required property var modelData
          width: parent ? parent.width : 0
          implicitHeight: recordName.implicitHeight + Style.space(4)

          Rectangle {
            anchors.fill: parent
            radius: Style.cornerRadius
            color: recordMouse.containsMouse ? Util.alpha(omaflare.accent, 0.12) : "transparent"
          }

          Text {
            id: recordType
            anchors.left: parent.left
            anchors.leftMargin: Style.space(4)
            width: Style.space(48)
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: record.modelData.type
            color: omaflare.dim
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Text {
            id: recordName
            anchors.left: recordType.right
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width * 0.42
            textFormat: Text.PlainText
            text: record.modelData.name
            color: recordMouse.containsMouse ? omaflare.accent : omaflare.foreground
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideMiddle
          }

          Text {
            anchors.left: recordName.right
            anchors.leftMargin: Style.space(8)
            anchors.right: proxied.left
            anchors.rightMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            textFormat: Text.PlainText
            text: record.modelData.content
            color: omaflare.dim
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideMiddle
          }

          Text {
            id: proxied
            anchors.right: parent.right
            anchors.rightMargin: Style.space(4)
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: record.modelData.proxied ? "\u{F015F}" : "\u{F0163}"
            color: record.modelData.proxied ? omaflare.accent : omaflare.dim
            font.family: omaflare.fontFamily
            font.pixelSize: Style.font.caption
          }

          MouseArea {
            id: recordMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: cf.copy(record.modelData.content)
          }

          PanelToolTip {
            visible: recordMouse.containsMouse
            fontFamily: omaflare.fontFamily
            text: record.modelData.proxied ? strings.t("dns.proxied") : strings.t("dns.dnsOnly")
          }
        }
      }

      Text {
        visible: block.dns !== undefined && block.dns.truncated === true
        width: parent.width
        textFormat: Text.PlainText
        text: strings.t("dns.truncated")
        color: omaflare.dim
        font.family: omaflare.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }

  component ValueRow: Item {
    id: valueRow
    property string label: ""
    property string value: ""
    property bool alarming: false
    width: parent ? parent.width : 0
    implicitHeight: Math.max(rowLabel.implicitHeight, rowValue.implicitHeight)

    Text {
      id: rowLabel
      anchors.left: parent.left
      width: parent.width * omaflare.labelColumnRatio
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: valueRow.label
      color: omaflare.foreground
      font.family: omaflare.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }

    Text {
      id: rowValue
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: Math.min(implicitWidth, parent.width * (1 - omaflare.labelColumnRatio))
      horizontalAlignment: Text.AlignRight
      textFormat: Text.PlainText
      text: valueRow.value
      color: valueRow.alarming ? omaflare.urgent : omaflare.dim
      font.family: omaflare.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }
  }
}
