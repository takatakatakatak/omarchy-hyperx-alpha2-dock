import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// HyperX Cloud Alpha 2 Wireless base station lighting, in the bar.
// ONLY for that base station (USB 03f0:08be); the widget stays hidden without it.
//
// This is a front end. The work is done by bin/hyperx-ring and its user service
// (installed by ./setup): the dock reverts to its onboard rainbow ~1-2 s after
// frames stop, so a background loop keeps resending the ring colour. The button
// colours are stored on the dock and are sent once.
//
// Reads `hyperx-ring status --json`; writes with `hyperx-ring set|off|rainbow|
// buttons|brightness|button-brightness`, always as a fixed argv with validated values.
Panel {
  id: root
  moduleName: "io.github.takatakatakatak.hyperx-dock"
  manageIpc: false

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string tool: Qt.resolvedUrl("bin/hyperx-ring").toString().replace(/^file:\/\//, "")
  readonly property string setupPath: Qt.resolvedUrl("setup").toString().replace(/^file:\/\//, "")

  // ---- State, as last read from hyperx-ring ----------------------------------
  property bool loaded: false
  property bool toolMissing: false
  property string colour: ""        // rrggbb | off | rainbow
  property string buttons: ""       // rrggbb | off | keep
  property int brightness: 255      // ring, 0-255
  property int buttonBrightness: 100 // buttons, 0-100 %
  property bool dock: false
  property bool access: false
  property string service: ""
  readonly property bool ready: loaded && !toolMissing && dock && access && service === "active"
  readonly property bool needsSetup: loaded && !toolMissing && dock && !ready

  // Hidden unless a Cloud Alpha 2 Wireless base station is plugged in.
  visible: dock
  readonly property string lastColour: isHex(setting("lastColour", "")) ? setting("lastColour", "") : "ff0000"

  readonly property color fg: bar && bar.foreground ? bar.foreground : (Commons.Color.foreground || "#e0e0e0")
  readonly property string fontFamily: bar && bar.fontFamily ? bar.fontFamily : Style.font.family
  readonly property color dim: Qt.darker(fg, 1.4)

  // LED-friendly presets: fully saturated, since muted colours come out white-ish on LEDs.
  readonly property var presets: [
    { hex: "ff0000", name: "Red" }, { hex: "ff3000", name: "Orange" }, { hex: "ffa000", name: "Amber" },
    { hex: "00ff00", name: "Green" }, { hex: "00ffc0", name: "Teal" }, { hex: "0040ff", name: "Blue" },
    { hex: "8000ff", name: "Purple" }, { hex: "ff00a0", name: "Pink" }, { hex: "ffffff", name: "White" }
  ]

  function isHex(s) { return /^[0-9a-f]{6}$/.test(String(s)) }
  function hexOf(c) {
    if (!c) return "ffffff"
    function two(v) { var h = Math.round(Math.max(0, Math.min(1, v)) * 255).toString(16); return h.length < 2 ? "0" + h : h }
    return two(c.r) + two(c.g) + two(c.b)
  }
  readonly property string accentHex: hexOf(Commons.Color.accent)

  // ---- Dock tab: headset/audio state, as last read from `hyperx-ring audio --json` ----
  // Every level is 0-20 on the dock (measured on its own knob); chat is -5 (all game) .. 5 (all chat).
  property string tab: "dock"           // dock | lighting
  property string selectedKey: ""       // "", mic, chat, monitor, eq: which control shows under the drawing
  property bool audioLoaded: false
  property bool connected: false
  property int battery: -1
  property bool charging: false
  property bool micMute: false
  property int micVolume: 0
  property bool monitorOn: false
  property int monitorLevel: 0
  property int chat: 0
  property bool headphoneMute: false
  property int volume: 0
  property int eqPreset: 0

  function clampInt(v, lo, hi, dflt) {
    var n = parseInt(v, 10)
    return isNaN(n) ? dflt : Math.max(lo, Math.min(hi, n))
  }

  function parseAudio(text) {
    var o = null
    try { o = JSON.parse(String(text || "").split("\n")[0]) } catch (e) { o = null }
    if (!o || typeof o !== "object" || o.error !== undefined || o.mic_volume === undefined) { audioLoaded = false; return }
    audioLoaded = true
    connected = o.connected === true
    battery = (typeof o.battery === "number") ? clampInt(o.battery, 0, 100, -1) : -1
    charging = o.charging === true
    micMute = clampInt(o.mic_mute, 0, 1, 0) === 1
    micVolume = clampInt(o.mic_volume, 0, 20, 0)
    monitorOn = clampInt(o.sidetone, 0, 1, 0) === 1
    monitorLevel = clampInt(o.sidetone_level, 0, 20, 0)
    chat = clampInt(o.chat, -5, 5, 0)
    headphoneMute = clampInt(o.headphone_mute, 0, 1, 0) === 1
    volume = clampInt(o.volume, 0, 20, 0)
    eqPreset = clampInt(o.eq, 1, 3, 0)
    audioSeen = true
  }

  function refreshAudio() { if (!audioReader.running && root.ready) audioReader.running = true }

  Process {
    id: audioReader
    command: ["python3", root.tool, "audio", "--json"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.parseAudio(text) }
  }

  // While the Dock tab is open, follow the real dock (its knob and buttons change these too).
  Timer {
    interval: 2000
    running: root.opened && root.tab === "dock" && root.ready
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshAudio()
  }
  // Audio changes go to the dock one at a time, and the panel shows only what the dock confirms: hyperx-ring takes
  // a lock (so no two changes can interleave), reads the block, changes the value, writes it back and re-reads,
  // and its JSON output is the dock's confirmed state. A toggle shows as pending until then, never as done early.
  // Values are bounded here and again by the tool before anything reaches the dock.
  property var audioQueue: []           // [{ key, value }], newest value per key
  property string audioPending: ""      // the key being written now
  function audioBusy(key) {
    if (audioPending === key) return true
    for (var i = 0; i < audioQueue.length; i++) if (audioQueue[i].key === key) return true
    return false
  }

  function setAudio(key, value) {
    var limits = { mic_mute: [0, 1], mic_volume: [0, 20], sidetone: [0, 1], sidetone_level: [0, 20],
                   chat: [-5, 5], headphone_mute: [0, 1], volume: [0, 20] }
    if (!limits[key]) return
    var v = Math.round(Number(value))
    if (isNaN(v) || v < limits[key][0] || v > limits[key][1]) return
    var q = audioQueue.filter(function (e) { return e.key !== key })
    q.push({ key: key, value: v })
    audioQueue = q
    pumpAudio()
  }

  function pumpAudio() {
    if (audioWriter.running || audioQueue.length === 0) return
    var next = audioQueue[0]
    audioQueue = audioQueue.slice(1)
    audioPending = next.key
    audioWriter.command = ["python3", root.tool, "audio-set", next.key + "=" + next.value]
    audioWriter.running = true
  }

  Process {
    id: audioWriter
    // audio-set prints the dock's state as re-read after the write; nothing on stdout means nothing changed.
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text || "").trim() !== "") root.parseAudio(text)
    }
    onExited: function(code) {
      root.audioPending = ""
      if (code !== 0) root.refreshAudio()     // refused or not confirmed: show what the dock really has
      Qt.callLater(root.pumpAudio)
    }
  }

  // Toggles flip the dock's confirmed value, and wait for the dock before they can be pressed again. While the
  // last read failed (audioLoaded false) the state is unknown: nothing shows as muted or unmuted, and toggles wait.
  function canToggle(key) { return audioLoaded && !audioBusy(key) }
  function toggleMicMute() { if (canToggle("mic_mute")) setAudio("mic_mute", micMute ? 0 : 1) }
  function toggleHeadphoneMute() { if (canToggle("headphone_mute")) setAudio("headphone_mute", headphoneMute ? 0 : 1) }
  function toggleMonitor() { if (canToggle("sidetone")) setAudio("sidetone", monitorOn ? 0 : 1) }

  // Play/pause: straight to the desktop's media player over MPRIS (what the dock's green key does via the PC).
  function mediaPlayer() {
    var ps = Mpris.players ? Mpris.players.values : []
    for (var i = 0; i < ps.length; i++) if (ps[i] && ps[i].isPlaying) return ps[i]
    return ps.length ? ps[0] : null
  }
  function playPause() {
    var p = mediaPlayer()
    if (!p) return
    if (p.isPlaying && p.canPause) p.pause()
    else if (!p.isPlaying && p.canPlay) p.play()
    else if (p.canTogglePlaying) p.togglePlaying()
  }

  // The six keys, laid out as on the dock (top row, then bottom row), with what each does on the real hardware.
  readonly property var dockKeys: [
    { id: "mic", icon: "󰍬", colour: "#8a2be2" }, { id: "chat", icon: "󰮂", colour: "#1e50ff" },
    { id: "monitor", icon: "󰋎", colour: "#18d8f0" }, { id: "mute", icon: "󰖁", colour: "#ff3010" },
    { id: "eq", icon: "󰙪", colour: "#f0d000" }, { id: "play", icon: "󰐎", colour: "#3cdc14" }
  ]
  // What the drawing shows for each key: the colour the dock really has (see the Lighting tab).
  function keyColour(i) {
    if (buttons === "default" || buttons === "keep" || buttons === "") return dockKeys[i].colour
    if (buttons === "off") return "#2a2a2c"
    return isHex(buttons) ? "#" + buttons : dockKeys[i].colour
  }
  function ringDotColour(i) {
    if (colour === "off") return "#2a2a2c"
    if (colour === "rainbow") return Qt.hsla(i / 21, 1, 0.55, 1)
    return isHex(colour) ? "#" + colour : "#2a2a2c"
  }
  // Level meter on the drawn ring, like the real knob: while a level changes (a slider here, or the dock's own
  // knob), the 21 dots fill clockwise from 6 o'clock to the level and the centre shows the percentage.
  property bool meterShown: false
  property real meterFraction: 0
  property string meterText: ""
  Timer { id: meterHide; interval: 2000; onTriggered: root.meterShown = false }
  function showMeter(fraction, text) {
    meterFraction = Math.max(0, Math.min(1, fraction))
    meterText = text
    meterShown = true
    meterHide.restart()
  }
  function showLevel(level) { showMeter(level / 20, pct(level)) }
  function showChat(v) {   // game side shows the controller icon, chat side the chat icon, like the dock's key
    var n = Commons.I18n.formatNumber(Math.abs(v), 0)
    showMeter((v + 5) / 10, v === 0 ? "0" : (v < 0 ? "󰮂 " + n : n + " 󰭹"))
  }
  readonly property color meterColour: isHex(colour) ? "#" + colour : (accentHex ? "#" + accentHex : "#ffffff")

  // Changes made on the dock itself (seen by the 2 s poll) show on the drawing too; the first read doesn't.
  property bool audioSeen: false
  onVolumeChanged: if (audioSeen) showLevel(volume)
  onMicVolumeChanged: if (audioSeen && selectedKey === "mic") showLevel(micVolume)
  onMonitorLevelChanged: if (audioSeen && selectedKey === "monitor") showLevel(monitorLevel)
  onChatChanged: if (audioSeen && selectedKey === "chat") showChat(chat)

  function pct(level) { return Commons.I18n.formatNumber(Math.round(level * 5), 0) + "%" }
  function chatText(v) {
    if (v === 0) return strings.t("chat.centre")
    return v < 0 ? strings.t("chat.game").arg(Commons.I18n.formatNumber(-v, 0)) : strings.t("chat.chat").arg(Commons.I18n.formatNumber(v, 0))
  }
  function keyPressed(id) {
    if (id === "mute") toggleHeadphoneMute()
    else if (id === "play") playPause()
    else selectedKey = (selectedKey === id) ? "" : id
  }
  readonly property string dockMeta: {
    if (!audioLoaded) return strings.t("meta.loading")
    if (!connected) return strings.t("dock.headsetOff")
    return battery >= 0 ? strings.t(charging ? "dock.batteryCharging" : "dock.battery").arg(Commons.I18n.formatNumber(battery, 0))
                        : strings.t("dock.connected")
  }

  function describe(v) {
    if (v === "off") return strings.t("state.off")
    if (v === "rainbow") return strings.t("state.rainbow")
    if (v === "default") return strings.t("state.default")
    return isHex(v) ? "#" + v.toUpperCase() : "—"
  }

  readonly property string metaText: {
    if (!loaded) return strings.t("meta.loading")
    if (toolMissing) return strings.t("meta.noTool")
    if (!dock) return strings.t("meta.noDock")
    if (!access || service !== "active") return strings.t("meta.setup")
    return strings.t("meta.ok").arg(describe(colour)).arg(describe(buttons))
  }

  // ---- Reading ---------------------------------------------------------------
  function refresh() { if (!reader.running) reader.running = true }

  function parse(text) {
    var o = null
    try { o = JSON.parse(String(text || "").split("\n")[0]) } catch (e) { o = null }
    loaded = true
    if (!o || typeof o !== "object") { toolMissing = true; return }
    toolMissing = false
    var c = String(o.colour || "").toLowerCase()
    colour = (isHex(c) || c === "off" || c === "rainbow") ? c : ""
    var b = String(o.buttons || "").toLowerCase()
    buttons = (isHex(b) || b === "off" || b === "default" || b === "keep") ? b : ""
    var br = parseInt(o.brightness, 10)
    brightness = isNaN(br) ? 255 : Math.max(0, Math.min(255, br))
    var bb = parseInt(o.button_brightness, 10)
    buttonBrightness = isNaN(bb) ? 100 : Math.max(0, Math.min(100, bb))
    dock = o.dock === true
    access = o.access === true
    service = String(o.service || "").substring(0, 20)
  }

  Process {
    id: reader
    command: ["python3", root.tool, "status", "--json"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.parse(text)
    }
    onExited: function(code) { if (code !== 0) { root.loaded = true; root.toolMissing = true } }
  }

  Timer {
    interval: root.opened ? 3000 : 30000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer { id: refreshSoon; interval: 400; onTriggered: root.refresh() }

  onOpenedChanged: if (opened) refresh()

  // ---- Writing ---------------------------------------------------------------
  function run(args) {
    Quickshell.execDetached(["python3", root.tool].concat(args))
    refreshSoon.restart()
  }

  function setRing(v) {
    v = String(v).toLowerCase()
    if (v === "off" || v === "rainbow") { colour = v; run([v]); return }
    if (!isHex(v)) return
    colour = v
    if (v !== lastColour) persistSettings({ lastColour: v })
    run(["set", v])
  }

  function setButtons(v) {
    v = String(v).toLowerCase()
    if (v !== "off" && v !== "default" && !isHex(v)) return
    buttons = v
    run(["buttons", v])
  }

  function setBrightnessPercent(p) {
    var v = Math.max(0, Math.min(255, Math.round(p * 2.55)))
    brightness = v
    run(["brightness", String(v)])
  }

  function setButtonBrightness(p) {
    var v = Math.max(0, Math.min(100, Math.round(p)))
    buttonBrightness = v
    run(["button-brightness", String(v)])
  }

  // The udev rule needs sudo, so setup runs in a floating terminal where the user
  // sees every command and types their own password. The widget holds no rights.
  function runSetup() {
    if (bar && typeof bar.run === "function")
      bar.run("omarchy-launch-floating-terminal-with-presentation \"bash '" + root.setupPath + "'\"")
  }

  function persistSettings(values) {
    var entry = { id: root.moduleName }
    for (var k in root.settings) if (k !== "id") entry[k] = root.settings[k]
    for (var key in values) entry[key] = values[key]
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function hexFromField(t) {
    var v = String(t || "").trim().replace(/^#/, "").toLowerCase()
    return isHex(v) ? v : ""
  }

  // ---- Bar button: a ring in the current ring colour -------------------------
  // The bar lays widgets out by their implicit size; without these the widget is
  // 0x0 and its button floats over its neighbours.
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    tooltipText: strings.t("tooltip").arg(root.metaText) + "\n" + strings.t("clickHint")
    iconComponent: Component {
      Item {
        Rectangle {
          anchors.centerIn: parent
          width: Math.round(parent.width * 0.78)
          height: width
          radius: width / 2
          color: "transparent"
          border.width: Math.max(2, Math.round(width * 0.24))
          border.color: root.ready && root.isHex(root.colour)
            ? "#" + root.colour
            : Qt.rgba(button.foreground.r, button.foreground.g, button.foreground.b, root.ready && root.colour === "rainbow" ? 0.85 : 0.35)
          Behavior on border.color { ColorAnimation { duration: Style.duration(160) } }
        }
      }
    }
    onPressed: function(b) {
      if (b === Qt.MiddleButton) root.setRing(root.colour === "off" ? root.lastColour : "off")
      else root.toggle()
    }
  }

  // ---- Popup -------------------------------------------------------------------
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(12)

        PanelHero {
          title: strings.t("title")
          meta: root.ready && root.tab === "dock" ? root.dockMeta : root.metaText
          foreground: root.fg
          fontFamily: root.fontFamily
          iconComponent: Component {
            Item {
              implicitWidth: Style.font.display
              implicitHeight: Style.font.display
              Rectangle {
                anchors.centerIn: parent
                width: Math.round(parent.width * 0.86)
                height: width
                radius: width / 2
                color: "transparent"
                border.width: Math.max(2, Math.round(width * 0.22))
                border.color: root.isHex(root.colour) ? "#" + root.colour : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.4)
                Behavior on border.color { ColorAnimation { duration: Style.duration(160) } }
              }
            }
          }
          trailingControl: Component {
            ToggleSwitch {
              id: lightsSwitch
              visible: root.ready
              checked: root.colour !== "off"
              foreground: root.fg
              onToggled: root.setRing(root.colour === "off" ? root.lastColour : "off")
              PanelToolTip {
                visible: lightsSwitch.containsMouse
                text: root.colour === "off" ? strings.t("lights.on").arg(root.describe(root.lastColour)) : strings.t("lights.off")
                fontFamily: root.fontFamily
              }
            }
          }
        }

        PanelSeparator { foreground: root.fg }

        // ---------- Not ready ----------
        Text {
          visible: root.needsSetup
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: strings.t("setup.body")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        Button {
          visible: root.needsSetup
          text: strings.t("setup.button")
          iconText: "󰒓"
          bordered: true
          foreground: root.fg
          fontFamily: root.fontFamily
          tooltipText: strings.t("setup.tooltip")
          onClicked: root.runSetup()
        }

        // ---------- Tabs ----------
        ButtonGroup {
          visible: root.ready
          options: [
            { value: "dock", label: strings.t("tab.dock") },
            { value: "lighting", label: strings.t("tab.lighting") }
          ]
          value: root.tab
          foreground: root.fg
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          onChanged: function(v) { root.tab = v; if (v === "dock") root.refreshAudio() }
        }

        // ---------- Dock: a drawing of the base station, labelled, with working keys ----------
        Column {
          visible: root.ready && root.tab === "dock"
          width: parent.width
          spacing: Style.space(10)

          Text {
            visible: root.audioLoaded && !root.connected
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: strings.t("dock.offNote")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          DockDrawing { anchors.horizontalCenter: parent.horizontalCenter }

          // Volume (the knob) is always here; the selected key's control appears under it.
          LevelSlider {
            label: strings.t("ctl.volume")
            value: root.volume
            onMoving: function(v) { root.showLevel(v) }
            onReleased: function(v) { root.showLevel(v); root.volume = v; root.setAudio("volume", v) }
          }

          Column {
            visible: root.selectedKey === "mic"
            width: parent.width
            spacing: Style.space(6)
            PanelSectionHeader { text: strings.t("key.mic"); foreground: root.fg; fontFamily: root.fontFamily }
            LevelSlider {
              label: strings.t("ctl.micVolume")
              value: root.micVolume
              onMoving: function(v) { root.showLevel(v) }
              onReleased: function(v) { root.showLevel(v); root.micVolume = v; root.setAudio("mic_volume", v) }
            }
          }

          Column {
            visible: root.selectedKey === "chat"
            width: parent.width
            spacing: Style.space(6)
            PanelSectionHeader { text: strings.t("key.chat"); foreground: root.fg; fontFamily: root.fontFamily }
            ChatSlider {
              value: root.chat
              onMoving: function(v) { root.showChat(v) }
              onReleased: function(v) { root.showChat(v); root.chat = v; root.setAudio("chat", v) }
            }
            Button {
              text: strings.t("chat.centreButton")
              bordered: true
              foreground: root.fg
              fontFamily: root.fontFamily
              enabled: root.chat !== 0
              onClicked: { root.showChat(0); root.chat = 0; root.setAudio("chat", 0) }
            }
          }

          Column {
            visible: root.selectedKey === "monitor"
            width: parent.width
            spacing: Style.space(6)
            Item {
              width: parent.width
              implicitHeight: Math.max(monHeader.implicitHeight, monSwitch.implicitHeight)
              PanelSectionHeader {
                id: monHeader
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: strings.t("key.monitor"); foreground: root.fg; fontFamily: root.fontFamily
              }
              ToggleSwitch {
                id: monSwitch
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                checked: root.audioLoaded && root.monitorOn
                busy: !root.canToggle("sidetone")
                foreground: root.fg
                onToggled: root.toggleMonitor()
              }
            }
            LevelSlider {
              label: strings.t("ctl.monitorLevel")
              value: root.monitorLevel
              enabled: root.audioLoaded && root.monitorOn
              opacity: enabled ? 1 : 0.45
              onMoving: function(v) { root.showLevel(v) }
              onReleased: function(v) { root.showLevel(v); root.monitorLevel = v; root.setAudio("sidetone_level", v) }
            }
          }

          Column {
            visible: root.selectedKey === "eq"
            width: parent.width
            spacing: Style.space(6)
            PanelSectionHeader { text: strings.t("key.eq"); foreground: root.fg; fontFamily: root.fontFamily }
            Text {
              width: parent.width
              wrapMode: Text.WordWrap
              textFormat: Text.PlainText
              text: strings.t("eq.note").arg(Commons.I18n.formatNumber(root.eqPreset, 0))
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }
          }
        }

        // ---------- Ring ----------
        Column {
          visible: root.ready && root.tab === "lighting"
          width: parent.width
          spacing: Style.space(8)

          PanelSectionHeader { text: strings.t("section.ring"); foreground: root.fg; fontFamily: root.fontFamily }

          ButtonGroup {
            options: [
              { value: "colour", label: strings.t("mode.colour") },
              { value: "off", label: strings.t("mode.off") },
              { value: "rainbow", label: strings.t("mode.rainbow"), tooltip: strings.t("mode.rainbowTip") }
            ]
            value: root.isHex(root.colour) ? "colour" : root.colour
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.bodySmall
            onChanged: function(v) { root.setRing(v === "colour" ? root.lastColour : v) }
          }

          SwatchRow {
            current: root.colour
            onPicked: function(hex) { root.setRing(hex) }
          }
        }

        // ---------- Buttons ----------
        Column {
          visible: root.ready && root.tab === "lighting"
          width: parent.width
          spacing: Style.space(8)

          PanelSectionHeader { text: strings.t("section.buttons"); foreground: root.fg; fontFamily: root.fontFamily }

          SwatchRow {
            current: root.buttons
            showOff: true
            onPicked: function(hex) { root.setButtons(hex) }
          }

          PercentSlider {
            label: strings.t("slider.brightness")
            value: root.buttonBrightness
            enabled: root.buttons !== "off"
            opacity: enabled ? 1 : 0.45
            onReleased: function(v) { root.setButtonBrightness(v) }
          }
        }

        // ---------- Ring brightness ----------
        Column {
          visible: root.ready && root.tab === "lighting"
          width: parent.width
          spacing: Style.space(6)

          PanelSectionHeader { text: strings.t("section.brightness"); foreground: root.fg; fontFamily: root.fontFamily }

          PercentSlider {
            label: strings.t("slider.ring")
            value: Math.round(root.brightness / 2.55)
            onReleased: function(v) { root.setBrightnessPercent(v) }
          }
        }
      }
    }
  }

  // ---- Components ----------------------------------------------------------------

  // The base station, drawn: dark body, the knob with its 21-LED ring in the live ring colour, the mic-mute
  // centre (clickable), and the six keys in their live colours. Layout follows the real dock.
  component DockDrawing: Rectangle {
    id: body
    width: Style.space(232)
    height: knob.height + keysGrid.height + Style.space(48)
    radius: Style.space(22)
    color: "#1d1d20"
    border.width: 1
    border.color: Qt.rgba(1, 1, 1, 0.08)

    Item {
      id: knob
      width: Style.space(150)
      height: width
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      anchors.topMargin: Style.space(16)

      Rectangle {
        anchors.fill: parent
        radius: width / 2
        color: "#131315"
        border.width: Style.space(2)
        border.color: "#2b2b2f"
      }

      // LED 0 sits at 6 o'clock and the numbering runs clockwise, as on the hardware.
      Repeater {
        model: 21
        Rectangle {
          required property int index
          readonly property real angle: Math.PI / 2 + index * 2 * Math.PI / 21
          readonly property real orbit: knob.width / 2 - Style.space(14)
          width: Style.space(10)
          height: width
          radius: width / 2
          x: knob.width / 2 + orbit * Math.cos(angle) - width / 2
          y: knob.height / 2 + orbit * Math.sin(angle) - height / 2
          readonly property bool meterLit: index < Math.round(root.meterFraction * 21)
          color: root.meterShown ? (meterLit ? root.meterColour : "#2e2e33") : root.ringDotColour(index)
          opacity: root.meterShown || root.colour === "off" ? 1 : Math.max(0.35, root.brightness / 255)
          Behavior on color { ColorAnimation { duration: Style.duration(160) } }
        }
      }

      Rectangle {
        id: knobCentre
        width: knob.width * 0.58
        height: width
        radius: width / 2
        anchors.centerIn: parent
        color: centreMouse.containsMouse ? "#27272b" : "#19191c"
        border.width: 1
        border.color: Qt.rgba(1, 1, 1, 0.1)

        Text {
          visible: root.meterShown
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: root.meterText
          color: "#e8e8e8"
          font.family: root.fontFamily
          font.pixelSize: Style.font.display
          font.bold: true
        }

        Text {
          visible: !root.meterShown
          anchors.centerIn: parent
          textFormat: Text.PlainText
          // Unknown (last read failed): a plain grey mic, neither muted nor live. Pending: dimmed.
          text: root.audioLoaded && root.micMute ? "󰍭" : "󰍬"
          color: !root.audioLoaded ? "#8a8a8a" : root.micMute ? "#ff3b30" : "#d6d6d6"
          opacity: !root.canToggle("mic_mute") ? 0.4 : 1
          font.family: root.fontFamily
          font.pixelSize: Style.font.display
        }

        MouseArea {
          id: centreMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.toggleMicMute()
        }

        PanelToolTip {
          visible: centreMouse.containsMouse
          text: !root.audioLoaded ? strings.t("meta.loading") : strings.t(root.micMute ? "knob.tipMuted" : "knob.tip")
          fontFamily: root.fontFamily
        }
      }
    }

    Grid {
      id: keysGrid
      columns: 3
      columnSpacing: Style.space(8)
      rowSpacing: Style.space(8)
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: knob.bottom
      anchors.topMargin: Style.space(16)

      Repeater {
        model: root.dockKeys
        DockKey {
          required property var modelData
          required property int index
          keyId: modelData.id
          icon: modelData.icon
          tint: root.keyColour(index)
        }
      }
    }
  }

  // One key: coloured cap with the dock's icon in the corner, a label under it, a tooltip saying what the
  // real key does. Clicking does the same job from here.
  component DockKey: Item {
    id: key
    property string keyId: ""
    property string icon: ""
    property color tint: "#888888"
    readonly property bool selected: root.selectedKey === keyId
    readonly property bool lit: keyId === "mute" && root.audioLoaded && root.headphoneMute

    width: Style.space(66)
    height: keyCap.height + Style.space(4) + keyLabel.height

    Rectangle {
      id: keyCap
      width: parent.width
      height: Style.space(42)
      radius: Style.space(6)
      color: key.tint
      opacity: key.keyId === "mute" && !root.canToggle("headphone_mute") ? 0.5
               : keyMouse.containsMouse || key.selected || key.lit ? 1 : 0.82
      border.width: key.selected || key.lit ? Style.space(2) : 0
      border.color: key.lit ? "#ff3b30" : "#ffffff"
      Behavior on color { ColorAnimation { duration: Style.duration(160) } }

      Text {
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Style.space(5)
        textFormat: Text.PlainText
        text: key.icon
        color: Qt.rgba(0, 0, 0, 0.62)
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
      }
    }

    Text {
      id: keyLabel
      anchors.top: keyCap.bottom
      anchors.topMargin: Style.space(4)
      width: parent.width
      horizontalAlignment: Text.AlignHCenter
      wrapMode: Text.WordWrap
      maximumLineCount: 2
      textFormat: Text.PlainText
      text: key.lit ? strings.t("key.muted") : strings.t("key." + key.keyId)
      color: key.lit ? "#ff6b60" : "#c9c9c9"
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }

    MouseArea {
      id: keyMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.keyPressed(key.keyId)
    }

    PanelToolTip {
      visible: keyMouse.containsMouse
      text: strings.t("tip." + key.keyId)
      fontFamily: root.fontFamily
    }
  }

  // A dock level (0-20), shown as a percentage like NGENUITY. Sends on release, so a drag is one write.
  component LevelSlider: Item {
    id: ls
    property string label: ""
    property int value: 0
    signal released(int value)
    signal moving(int value)

    width: parent ? parent.width : implicitWidth
    implicitHeight: Math.max(lsSlider.implicitHeight, lsLabel.implicitHeight)

    Text {
      id: lsLabel
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(96)
      textFormat: Text.PlainText
      text: ls.label
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }

    PanelSlider {
      id: lsSlider
      anchors.left: lsLabel.right
      anchors.leftMargin: Style.space(8)
      anchors.right: lsPct.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      bar: root.bar
      integer: true
      minimum: 0
      maximum: 20
      step: 1
      value: ls.value
      onMoved: function(v) { ls.moving(Math.round(v)) }
      onReleased: function(v) { ls.released(Math.round(v)) }
    }

    Text {
      id: lsPct
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(40)
      horizontalAlignment: Text.AlignRight
      textFormat: Text.PlainText
      text: root.pct(Math.round(lsSlider.liveValue))
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  // Game/chat balance: -5 (all game) .. 0 (centre) .. 5 (all chat), one step per knob click on the dock.
  component ChatSlider: Column {
    id: cs
    property int value: 0
    signal released(int value)
    signal moving(int value)

    width: parent ? parent.width : implicitWidth
    spacing: Style.space(4)

    Item {
      width: parent.width
      implicitHeight: Math.max(csSlider.implicitHeight, csGame.implicitHeight)

      Text {
        id: csGame
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: "󰮂  " + strings.t("chat.gameLabel")
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }

      PanelSlider {
        id: csSlider
        anchors.left: csGame.right
        anchors.leftMargin: Style.space(10)
        anchors.right: csChat.left
        anchors.rightMargin: Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        bar: root.bar
        integer: true
        minimum: -5
        maximum: 5
        step: 1
        tickCount: 11
        value: cs.value
        onMoved: function(v) { cs.moving(Math.round(v)) }
        onReleased: function(v) { cs.released(Math.round(v)) }
      }

      Text {
        id: csChat
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: strings.t("chat.chatLabel") + "  󰭹"
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }

    Text {
      width: parent.width
      horizontalAlignment: Text.AlignHCenter
      textFormat: Text.PlainText
      text: root.chatText(Math.round(csSlider.liveValue))
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // Label, 0-100 slider, live percentage. Sends on release only, so a drag is one write.
  component PercentSlider: Item {
    id: ps
    property string label: ""
    property real value: 0
    signal released(real value)

    width: parent ? parent.width : implicitWidth
    implicitHeight: Math.max(psSlider.implicitHeight, psLabel.implicitHeight)

    Text {
      id: psLabel
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(76)
      textFormat: Text.PlainText
      text: ps.label
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }

    PanelSlider {
      id: psSlider
      anchors.left: psLabel.right
      anchors.leftMargin: Style.space(8)
      anchors.right: psPct.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      bar: root.bar
      integer: true
      minimum: 0
      maximum: 100
      step: 1
      value: ps.value
      onReleased: function(v) { ps.released(v) }
    }

    Text {
      id: psPct
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(40)
      horizontalAlignment: Text.AlignRight
      textFormat: Text.PlainText
      text: Commons.I18n.formatNumber(Math.round(psSlider.liveValue), 0) + "%"
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  // Presets + theme accent + (optionally) an Off chip + a hex field.
  component SwatchRow: Column {
    id: swatchRow
    property string current: ""
    property bool showOff: false
    signal picked(string hex)

    width: parent ? parent.width : implicitWidth
    spacing: Style.space(8)

    Flow {
      width: parent.width
      spacing: Style.space(4)

      Swatch {
        visible: swatchRow.showOff
        hex: "000000"
        name: strings.t("buttons.off")
        isOff: true
        selected: swatchRow.current === "off"
        onClicked: swatchRow.picked("off")
      }

      Swatch {
        visible: swatchRow.showOff
        hex: "000000"
        name: strings.t("buttons.default")
        isDefault: true
        selected: swatchRow.current === "default"
        onClicked: swatchRow.picked("default")
      }

      Repeater {
        model: root.presets
        Swatch {
          required property var modelData
          hex: modelData.hex
          name: modelData.name
          selected: swatchRow.current === modelData.hex
          onClicked: swatchRow.picked(modelData.hex)
        }
      }

      Swatch {
        hex: root.accentHex
        name: strings.t("swatch.accent")
        accent: true
        selected: swatchRow.current === root.accentHex
        onClicked: swatchRow.picked(root.accentHex)
      }
    }

    TextField {
      width: Style.space(120)
      placeholderText: strings.t("hex.placeholder")
      text: root.isHex(swatchRow.current) ? swatchRow.current.toUpperCase() : ""
      foreground: root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      maximumLength: 7
      validator: RegularExpressionValidator { regularExpression: /#?[0-9A-Fa-f]{0,6}/ }
      onAccepted: {
        var v = root.hexFromField(text)
        if (v !== "") swatchRow.picked(v)
      }
    }
  }

  component Swatch: Item {
    id: swatch
    property string hex: "000000"
    property string name: ""
    property bool accent: false
    property bool isOff: false
    property bool isDefault: false
    property bool selected: false
    signal clicked()

    width: Style.space(28)
    height: width

    Rectangle {
      anchors.centerIn: parent
      width: parent.width - Style.space(4)
      height: width
      radius: width / 2
      color: swatch.isOff ? "transparent" : "#" + swatch.hex
      // Default: the dock's own six button colours.
      gradient: swatch.isDefault ? defaultGradient : null
      Gradient {
        id: defaultGradient
        GradientStop { position: 0.0; color: "#8a2be2" }
        GradientStop { position: 0.2; color: "#1e50ff" }
        GradientStop { position: 0.4; color: "#18fff0" }
        GradientStop { position: 0.6; color: "#3cdc14" }
        GradientStop { position: 0.8; color: "#f7ad00" }
        GradientStop { position: 1.0; color: "#ff2000" }
      }
      border.width: swatch.selected || swatchMouse.containsMouse ? Math.max(1, Style.space(2)) : 1
      border.color: swatch.selected || swatchMouse.containsMouse ? root.fg : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.35)
      scale: swatchMouse.containsMouse ? 1.1 : 1.0
      Behavior on scale { NumberAnimation { duration: Style.duration(100); easing.type: Easing.OutCubic } }

      // Off: a diagonal slash through an empty circle.
      Rectangle {
        visible: swatch.isOff
        anchors.centerIn: parent
        width: Math.max(1, Style.space(2))
        height: parent.height * 0.8
        rotation: 45
        color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.7)
      }

      // Accent: a small centre dot so it stands apart from the presets.
      Rectangle {
        visible: swatch.accent
        width: Math.max(4, Math.round(parent.width * 0.3))
        height: width
        x: Math.round((parent.width - width) / 2)
        y: Math.round((parent.height - height) / 2)
        radius: width / 2
        color: "#ffffff"
        opacity: 0.8
      }
    }

    MouseArea {
      id: swatchMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: swatch.clicked()
    }

    PanelToolTip {
      visible: swatchMouse.containsMouse && swatch.name !== ""
      text: swatch.name
      fontFamily: root.fontFamily
    }
  }
}
