import QtQuick
import Quickshell
import Quickshell.Io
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

  readonly property color fg: bar ? bar.foreground : Color.foreground
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color dim: Qt.darker(fg, 1.4)

  // LED-friendly presets: fully saturated, since muted colours come out white-ish on LEDs.
  readonly property var presets: [
    { hex: "ff0000", name: "Red" }, { hex: "ff3000", name: "Orange" }, { hex: "ffa000", name: "Amber" },
    { hex: "00ff00", name: "Green" }, { hex: "00ffc0", name: "Teal" }, { hex: "0040ff", name: "Blue" },
    { hex: "8000ff", name: "Purple" }, { hex: "ff00a0", name: "Pink" }, { hex: "ffffff", name: "White" }
  ]

  function isHex(s) { return /^[0-9a-f]{6}$/.test(String(s)) }
  function hexOf(c) {
    function two(v) { var h = Math.round(Math.max(0, Math.min(1, v)) * 255).toString(16); return h.length < 2 ? "0" + h : h }
    return two(c.r) + two(c.g) + two(c.b)
  }
  readonly property string accentHex: hexOf(Color.accent)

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
          meta: root.metaText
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

        // ---------- Ring ----------
        Column {
          visible: root.ready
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
          visible: root.ready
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
          visible: root.ready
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
