import QtQuick
import QtQuick.Controls
import qs.Commons
import "Config.js" as ConfigFile
import "InputProfile.js" as InputProfile
import "SettingsPlacement.js" as SettingsPlacement
import "UiStrings.js" as UiStrings

// WinUI-style custom colour editor: large hue×saturation square, thin
// value slider, hex + RGB/HSV fields, and the theme's own colours as
// suggestions. Preview only until confirm: a suggestion fills the draft,
// it does not write. No hex pad — the main OSK types into the focused
// field. Confirm/Cancel are mouse-only.
Rectangle {
    id: editor

    property var tokens
    property SettingsFacade settings: null
    property SettingsSurfaces surfaces: null
    property string fieldName: ""
    property string labelText: ""
    property color oldColor: "transparent"

    property real workHue: 0
    property real workSat: 0
    property real workVal: 1
    property real workAlpha: 1
    property bool invalid: false
    property bool draftDirty: false
    property string channelMode: "rgb"
    property bool modeChooserOpen: false
    property bool syncingFields: false

    readonly property color workColor: Qt.hsva(workHue, workSat, workVal, workAlpha)
    readonly property var workRgb: ConfigFile.hsvToRgb(workHue, workSat, workVal)

    readonly property color liveColor: {
        if (!surfaces || surfaces.customEditorField === ""
            || surfaces.customEditorField !== editor.fieldName)
            return editor.oldColor
        return settings.editorSeedColor(surfaces.customEditorField)
    }

    signal dismissed()
    // Custom Apply: the host persists the override and puts that hex in
    // the settings row (swatches already write the field; Custom must too).
    signal colourApplied(string fieldName, string hex)

    function syncFromColor(color) {
        workHue = color.hsvHue >= 0 ? color.hsvHue : 0
        workSat = color.hsvSaturation
        workVal = color.hsvValue
        workAlpha = typeof color.a === "number" && color.a >= 0 ? color.a : 1
    }

    function followLiveIfClean() {
        if (!visible || draftDirty) return
        if (!surfaces || surfaces.customEditorField === ""
            || surfaces.customEditorField !== editor.fieldName)
            return
        editor.syncFromColor(liveColor)
        invalid = false
        editor.pushFields()
    }

    function markDraftDirty() {
        editor.draftDirty = true
    }

    function pushFields(skipHex) {
        // Every field is about to show workColor, which is always valid: a
        // notice left from a rejected draft would block Apply on a draft
        // that no longer exists.
        editor.invalid = false
        editor.syncingFields = true
        if (!skipHex)
            hexInput.text = ConfigFile.toHex(editor.workColor).toLowerCase()
        if (editor.channelMode === "hsv") {
            c1Input.text = String(Math.round(editor.workHue * 360))
            c2Input.text = String(Math.round(editor.workSat * 100))
            c3Input.text = String(Math.round(editor.workVal * 100))
        } else {
            var rgb = editor.workRgb
            c1Input.text = String(Math.round(rgb.r * 255))
            c2Input.text = String(Math.round(rgb.g * 255))
            c3Input.text = String(Math.round(rgb.b * 255))
        }
        editor.syncingFields = false
    }

    function applyRgbChannels(r, g, b) {
        var hsv = ConfigFile.rgbToHsv(r, g, b)
        workHue = hsv.h
        workSat = hsv.s
        workVal = hsv.v
        editor.markDraftDirty()
        // Update only the hex field while a channel field is being edited:
        // rewriting c1/c2/c3 mid-edit breaks Qt's two-step selection replace
        // (typing "2" over the selected "1" of "100" would normalize "00" -> "0").
        editor.syncingFields = true
        hexInput.text = ConfigFile.toHex(editor.workColor).toLowerCase()
        editor.syncingFields = false
    }

    function applyChannelEdit() {
        if (editor.syncingFields) return
        var max1 = editor.channelMode === "hsv" ? 360 : 255
        var max2 = editor.channelMode === "hsv" ? 100 : 255
        var p1 = ConfigFile.parseChannel(c1Input.text, max1)
        var p2 = ConfigFile.parseChannel(c2Input.text, max2)
        var p3 = ConfigFile.parseChannel(c3Input.text, max2)
        if (!p1.ok || !p2.ok || !p3.ok) {
            editor.invalid = true
            editor.markDraftDirty()
            return
        }
        editor.invalid = false
        if (editor.channelMode === "hsv") {
            workHue = ConfigFile.channelUnit(p1.value, 360)
            workSat = ConfigFile.channelUnit(p2.value, 100)
            workVal = ConfigFile.channelUnit(p3.value, 100)
            editor.markDraftDirty()
            editor.syncingFields = true
            hexInput.text = ConfigFile.toHex(editor.workColor).toLowerCase()
            editor.syncingFields = false
            return
        }
        editor.applyRgbChannels(
            ConfigFile.channelUnit(p1.value, 255),
            ConfigFile.channelUnit(p2.value, 255),
            ConfigFile.channelUnit(p3.value, 255))
    }

    function focusedField() {
        if (hexInput.activeFocus) return hexInput
        if (c1Input.activeFocus) return c1Input
        if (c2Input.activeFocus) return c2Input
        if (c3Input.activeFocus) return c3Input
        return null
    }

    function insertHexText(text) {
        var field = editor.focusedField()
        if (!field) field = hexInput
        ConfigFile.fieldSelectAll(field)
        ConfigFile.fieldInsert(field, text)
    }

    // An invalid field never reached workColor, so applying now would write
    // the previous valid colour behind the notice: Apply waits for a valid draft.
    function applyDraft() {
        if (editor.invalid) return
        var hex = ConfigFile.toHex(editor.workColor).toLowerCase()
        if (!hex) hex = hexInput.text
        var result = ConfigFile.commitHexDraft(hex, settings.healthy)
        if (result.action === "reject") {
            invalid = true
            return
        }
        if (result.action === "hold") return
        invalid = false
        editor.colourApplied(editor.fieldName, result.value)
        editor.dismissed()
    }

    function beginField(name) {
        if (surfaces) surfaces.beginHexEdit(name)
    }

    function endField(name) {
        if (surfaces && surfaces.hexEditField === name) surfaces.endHexEdit()
    }

    function resetForOpen() {
        draftDirty = false
        invalid = false
        modeChooserOpen = false
        channelMode = "rgb"
        editor.syncFromColor(oldColor)
        editor.pushFields()
    }

    onLiveColorChanged: editor.followLiveIfClean()
    // When constructed lazily via Loader with visible already true,
    // onVisibleChanged does not fire; initialize the draft on completion too.
    Component.onCompleted: {
        if (visible) editor.resetForOpen()
    }
    onVisibleChanged: {
        if (visible) {
            editor.resetForOpen()
        } else if (surfaces) {
            surfaces.endHexEdit()
        }
    }

    property real hostWidth: 0
    property real hostHeight: 0
    property real fullOverlayHeight: 0
    readonly property bool touchMode: !!(surfaces && surfaces.inputAfford
        && surfaces.inputAfford.minChromeTargetPx > 0)

    implicitWidth: tokens.space(10) * 2 + editorRow.implicitWidth
    implicitHeight: tokens.space(10) * 2 + editorColumn.implicitHeight
    readonly property real maxEditorWidth: hostWidth > 0
        ? Math.max(0, hostWidth - tokens.space(6) * 2) : implicitWidth
    readonly property real maxEditorHeight: hostHeight > 0 || fullOverlayHeight > 0
        ? SettingsPlacement.overlayMaxHeight(hostHeight, fullOverlayHeight,
            tokens.space(180), tokens.space(6))
        : implicitHeight
    width: maxEditorWidth > 0 ? Math.min(implicitWidth, maxEditorWidth) : implicitWidth
    height: maxEditorHeight > 0 ? Math.min(implicitHeight, maxEditorHeight)
        : implicitHeight
    radius: tokens.panelRadius
    color: tokens.cardSurfaceColor
    border.color: tokens.cardBorderColor
    border.width: Math.max(1, tokens.normalBorderWidth)
    clip: true

    MouseArea {
        anchors.fill: parent
        hoverEnabled: false
        z: 0
    }

    Flickable {
        id: editorFlickable
        anchors.fill: parent
        anchors.margins: tokens.space(10)
        contentWidth: editorColumn.width
        contentHeight: editorColumn.implicitHeight
        interactive: contentHeight > height || contentWidth > width
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        z: 1
        ScrollBar.vertical: ScrollBar {
            policy: editorFlickable.contentHeight > editorFlickable.height
                ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
            implicitWidth: tokens.space(6)
            contentItem: Rectangle {
                implicitWidth: tokens.space(4)
                radius: width / 2
                color: parent.pressed ? tokens.accent
                    : Util.alpha(tokens.foreground, parent.hovered ? 0.45 : 0.28)
            }
            background: Item { implicitWidth: tokens.space(6) }
        }
        ScrollBar.horizontal: ScrollBar {
            policy: editorFlickable.contentWidth > editorFlickable.width
                ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
            implicitHeight: tokens.space(6)
            contentItem: Rectangle {
                implicitHeight: tokens.space(4)
                radius: height / 2
                color: parent.pressed ? tokens.accent
                    : Util.alpha(tokens.foreground, parent.hovered ? 0.45 : 0.28)
            }
            background: Item { implicitHeight: tokens.space(6) }
        }

        Column {
            id: editorColumn
            width: Math.max(editorFlickable.width, editorRow.implicitWidth)
            spacing: tokens.space(8)

        Text {
            text: UiStrings.tr("color.editor.title", editor.settings && editor.settings.uiLang)
            color: tokens.foreground
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontBody
            font.bold: true
        }

        Row {
            id: editorRow
            spacing: tokens.space(8)

            Rectangle {
                id: plane
                width: tokens.space(168)
                height: tokens.space(168)
                radius: tokens.space(4)
                clip: true
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: "#ff0000" }
                    GradientStop { position: 0.17; color: "#ffff00" }
                    GradientStop { position: 0.33; color: "#00ff00" }
                    GradientStop { position: 0.5; color: "#00ffff" }
                    GradientStop { position: 0.67; color: "#0000ff" }
                    GradientStop { position: 0.83; color: "#ff00ff" }
                    GradientStop { position: 1.0; color: "#ff0000" }
                }

                Rectangle {
                    anchors.fill: parent
                    gradient: Gradient {
                        GradientStop { position: 0; color: "#00ffffff" }
                        GradientStop { position: 1; color: "#ffffffff" }
                    }
                }

                Rectangle {
                    width: 14
                    height: 14
                    radius: 7
                    x: editor.workHue * (plane.width - width)
                    y: (1 - editor.workSat) * (plane.height - height)
                    color: "transparent"
                    border.color: "#000000"
                    border.width: 3
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 1
                        radius: 6
                        color: "transparent"
                        border.color: "#ffffff"
                        border.width: 1
                    }
                }

                MouseArea {
                    id: planeArea
                    anchors.fill: parent
                    preventStealing: true

                    function move(mouse) {
                        editor.workHue = plane.width > 0
                            ? Math.max(0, Math.min(1, mouse.x / plane.width)) : 0
                        editor.workSat = plane.height > 0
                            ? 1 - Math.max(0, Math.min(1, mouse.y / plane.height)) : 1
                        editor.invalid = false
                        editor.markDraftDirty()
                        editor.pushFields()
                    }
                    onPressed: function (mouse) { planeArea.move(mouse) }
                    onPositionChanged: function (mouse) {
                        if (pressed) planeArea.move(mouse)
                    }
                }
            }

            Rectangle {
                width: tokens.space(22)
                height: plane.height
                radius: tokens.space(4)
                color: editor.workColor
                border.color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                border.width: tokens.normalBorderWidth
            }

            Rectangle {
                id: valueBar
                width: InputProfile.touchTarget(tokens.space(14),
                    editor.touchMode ? tokens.space(28) : 0)
                height: plane.height
                radius: tokens.space(4)
                gradient: Gradient {
                    GradientStop {
                        position: 0.0
                        color: Qt.hsva(editor.workHue, editor.workSat, 1, 1)
                    }
                    GradientStop { position: 1.0; color: "#000000" }
                }

                Rectangle {
                    width: parent.width + 4
                    height: 10
                    radius: 5
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: (1 - editor.workVal) * (parent.height - height)
                    color: "#ffffff"
                    border.color: "#000000"
                    border.width: 1
                }

                MouseArea {
                    id: valueArea
                    anchors.fill: parent
                    preventStealing: true

                    function move(mouse) {
                        editor.workVal = valueBar.height > 0
                            ? 1 - Math.max(0, Math.min(1, mouse.y / valueBar.height)) : 1
                        editor.invalid = false
                        editor.markDraftDirty()
                        editor.pushFields()
                    }
                    onPressed: function (mouse) { valueArea.move(mouse) }
                    onPositionChanged: function (mouse) {
                        if (pressed) valueArea.move(mouse)
                    }
                }
            }

            Column {
                spacing: tokens.space(6)
                width: tokens.space(132)

                Rectangle {
                    id: hexFieldBox
                    width: parent.width
                    height: tokens.space(26)
                    radius: tokens.cornerRadius
                    color: Util.alpha(tokens.background, 0.6)
                    border.color: editor.invalid ? tokens.urgent
                        : hexInput.activeFocus ? tokens.accent
                        : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                    border.width: hexInput.activeFocus || editor.invalid
                        ? tokens.focusBorderWidth : tokens.normalBorderWidth

                    TextInput {
                        id: hexInput
                        readOnly: !(surfaces && surfaces.qtClipboardSafe)
                        enabled: !!(surfaces && surfaces.qtClipboardSafe)
                        anchors.fill: parent
                        anchors.margins: tokens.space(5)
                        verticalAlignment: TextInput.AlignVCenter
                        maximumLength: 9
                        color: editor.invalid ? tokens.urgent : tokens.foreground
                        selectionColor: tokens.accent
                        selectedTextColor: tokens.foreground
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                        clip: true
                        selectByMouse: true
                        persistentSelection: true
                        onTextEdited: {
                            if (editor.syncingFields) return
                            editor.markDraftDirty()
                            var c = ConfigFile.hexDraftChannels(hexInput.text)
                            if (!c) {
                                editor.invalid = true
                                return
                            }
                            editor.invalid = false
                            editor.syncFromColor(Qt.rgba(c.r, c.g, c.b, c.a))
                            editor.pushFields(true)
                        }
                        onActiveFocusChanged: {
                            if (activeFocus) {
                                editor.beginField(editor.fieldName + ":hex")
                                hexInput.selectAll()
                            } else editor.endField(editor.fieldName + ":hex")
                        }
                        Keys.onEscapePressed: hexInput.focus = false
                        // Qt's own paste (Ctrl+V, Shift+Insert) buffers the
                        // whole clipboard offer before maximumLength applies;
                        // route through the paste chip's bounded read, and
                        // swallow middle-click primary paste (decisions §119).
                        // The three channel fields below do the same.
                        Keys.onPressed: function (event) {
                            if (!event.matches(StandardKey.Paste)) return
                            event.accepted = true
                            surfaces.pasteCurrentContent()
                        }
                        MouseArea { anchors.fill: parent; acceptedButtons: Qt.MiddleButton }
                    }
                }

                Item {
                    width: parent.width
                    height: tokens.space(26)
                    z: editor.modeChooserOpen ? 10 : 0
                    clip: false

                    Rectangle {
                        id: modeChooser
                        width: parent.width
                        height: parent.height
                        radius: tokens.cornerRadius
                        color: modeChooserArea.pressed ? tokens.accent
                            : editor.modeChooserOpen ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                            : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                        border.color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                        border.width: tokens.normalBorderWidth

                        Text {
                            anchors {
                                left: parent.left
                                leftMargin: tokens.space(8)
                                verticalCenter: parent.verticalCenter
                            }
                            text: editor.channelMode === "hsv" ? "HSV" : "RGB"
                            color: modeChooserArea.pressed ? tokens.background : tokens.foreground
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                        }

                        Text {
                            anchors {
                                right: parent.right
                                rightMargin: tokens.space(6)
                                verticalCenter: parent.verticalCenter
                            }
                            text: editor.modeChooserOpen ? "\u25b4" : "\u25be"
                            color: modeChooserArea.pressed ? tokens.background : tokens.foreground
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                        }

                        MouseArea {
                            id: modeChooserArea
                            anchors.fill: parent
                            onClicked: editor.modeChooserOpen = !editor.modeChooserOpen
                        }
                    }

                    Rectangle {
                        visible: editor.modeChooserOpen
                        y: parent.height + tokens.space(2)
                        width: parent.width
                        height: menuColumn.implicitHeight + tokens.space(4)
                        radius: tokens.cornerRadius
                        color: tokens.panelBackground
                        border.color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                        border.width: tokens.normalBorderWidth
                        z: 2

                        Column {
                            id: menuColumn
                            anchors {
                                left: parent.left
                                right: parent.right
                                top: parent.top
                                margins: tokens.space(2)
                            }
                            spacing: tokens.space(2)

                            Repeater {
                                model: [
                                    { value: "rgb", label: "RGB" },
                                    { value: "hsv", label: "HSV" }
                                ]
                                Rectangle {
                                    width: parent.width
                                    height: tokens.space(24)
                                    radius: tokens.cornerRadius
                                    color: optArea.containsMouse
                                        ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                                        : "transparent"
                                    border.color: modelData.value === editor.channelMode
                                        ? tokens.accent
                                        : "transparent"
                                    border.width: tokens.normalBorderWidth

                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: tokens.foreground
                                        font.family: tokens.fontFamily
                                        font.pixelSize: tokens.fontBodySmall
                                    }

                                    MouseArea {
                                        id: optArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onClicked: {
                                            editor.channelMode = modelData.value
                                            editor.modeChooserOpen = false
                                            editor.pushFields()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Row {
                    spacing: tokens.space(6)
                    Rectangle {
                        width: tokens.space(64)
                        height: tokens.space(26)
                        radius: tokens.cornerRadius
                        color: Util.alpha(tokens.background, 0.6)
                        border.color: c1Input.activeFocus ? tokens.accent
                            : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                        border.width: c1Input.activeFocus
                            ? tokens.focusBorderWidth : tokens.normalBorderWidth
                        TextInput {
                            id: c1Input
                            readOnly: !(surfaces && surfaces.qtClipboardSafe)
                            enabled: !!(surfaces && surfaces.qtClipboardSafe)
                            anchors.fill: parent
                            anchors.margins: tokens.space(5)
                            verticalAlignment: TextInput.AlignVCenter
                            maximumLength: 3
                            color: tokens.foreground
                            selectionColor: tokens.accent
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                            inputMethodHints: Qt.ImhDigitsOnly
                            selectByMouse: true
                            onTextEdited: editor.applyChannelEdit()
                            onActiveFocusChanged: {
                                if (activeFocus) editor.beginField(editor.fieldName + ":c1")
                                else editor.endField(editor.fieldName + ":c1")
                            }
                            Keys.onEscapePressed: c1Input.focus = false
                            Keys.onPressed: function (event) {
                                if (!event.matches(StandardKey.Paste)) return
                                event.accepted = true
                                surfaces.pasteCurrentContent()
                            }
                            MouseArea { anchors.fill: parent; acceptedButtons: Qt.MiddleButton }
                        }
                    }
                    Text {
                        height: tokens.space(26)
                        verticalAlignment: Text.AlignVCenter
                        text: UiStrings.tr(editor.channelMode === "hsv"
                            ? "color.slider.hue" : "color.slider.red",
                            editor.settings && editor.settings.uiLang)
                        color: tokens.muted
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                    }
                }

                Row {
                    spacing: tokens.space(6)
                    Rectangle {
                        width: tokens.space(64)
                        height: tokens.space(26)
                        radius: tokens.cornerRadius
                        color: Util.alpha(tokens.background, 0.6)
                        border.color: c2Input.activeFocus ? tokens.accent
                            : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                        border.width: c2Input.activeFocus
                            ? tokens.focusBorderWidth : tokens.normalBorderWidth
                        TextInput {
                            id: c2Input
                            readOnly: !(surfaces && surfaces.qtClipboardSafe)
                            enabled: !!(surfaces && surfaces.qtClipboardSafe)
                            anchors.fill: parent
                            anchors.margins: tokens.space(5)
                            verticalAlignment: TextInput.AlignVCenter
                            maximumLength: 3
                            color: tokens.foreground
                            selectionColor: tokens.accent
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                            inputMethodHints: Qt.ImhDigitsOnly
                            selectByMouse: true
                            onTextEdited: editor.applyChannelEdit()
                            onActiveFocusChanged: {
                                if (activeFocus) editor.beginField(editor.fieldName + ":c2")
                                else editor.endField(editor.fieldName + ":c2")
                            }
                            Keys.onEscapePressed: c2Input.focus = false
                            Keys.onPressed: function (event) {
                                if (!event.matches(StandardKey.Paste)) return
                                event.accepted = true
                                surfaces.pasteCurrentContent()
                            }
                            MouseArea { anchors.fill: parent; acceptedButtons: Qt.MiddleButton }
                        }
                    }
                    Text {
                        height: tokens.space(26)
                        verticalAlignment: Text.AlignVCenter
                        text: UiStrings.tr(editor.channelMode === "hsv"
                            ? "color.slider.sat" : "color.slider.green",
                            editor.settings && editor.settings.uiLang)
                        color: tokens.muted
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                    }
                }

                Row {
                    spacing: tokens.space(6)
                    Rectangle {
                        width: tokens.space(64)
                        height: tokens.space(26)
                        radius: tokens.cornerRadius
                        color: Util.alpha(tokens.background, 0.6)
                        border.color: c3Input.activeFocus ? tokens.accent
                            : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                        border.width: c3Input.activeFocus
                            ? tokens.focusBorderWidth : tokens.normalBorderWidth
                        TextInput {
                            id: c3Input
                            readOnly: !(surfaces && surfaces.qtClipboardSafe)
                            enabled: !!(surfaces && surfaces.qtClipboardSafe)
                            anchors.fill: parent
                            anchors.margins: tokens.space(5)
                            verticalAlignment: TextInput.AlignVCenter
                            maximumLength: 3
                            color: tokens.foreground
                            selectionColor: tokens.accent
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                            inputMethodHints: Qt.ImhDigitsOnly
                            selectByMouse: true
                            onTextEdited: editor.applyChannelEdit()
                            onActiveFocusChanged: {
                                if (activeFocus) editor.beginField(editor.fieldName + ":c3")
                                else editor.endField(editor.fieldName + ":c3")
                            }
                            Keys.onEscapePressed: c3Input.focus = false
                            Keys.onPressed: function (event) {
                                if (!event.matches(StandardKey.Paste)) return
                                event.accepted = true
                                surfaces.pasteCurrentContent()
                            }
                            MouseArea { anchors.fill: parent; acceptedButtons: Qt.MiddleButton }
                        }
                    }
                    Text {
                        height: tokens.space(26)
                        verticalAlignment: Text.AlignVCenter
                        text: UiStrings.tr(editor.channelMode === "hsv"
                            ? "color.slider.val" : "color.slider.blue",
                            editor.settings && editor.settings.uiLang)
                        color: tokens.muted
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                    }
                }
            }
        }

        // The theme's colours (Panel.colorSwatches, up to four): a click
        // takes one into the draft, exactly as dragging to it would.
        Row {
            spacing: tokens.space(6)

            Text {
                height: InputProfile.touchTarget(tokens.space(18),
                    editor.touchMode ? tokens.space(30) : 0)
                verticalAlignment: Text.AlignVCenter
                text: UiStrings.tr("color.editor.suggestions",
                    editor.settings && editor.settings.uiLang)
                color: tokens.muted
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBodySmall
            }

            Repeater {
                model: editor.surfaces ? editor.surfaces.colorSwatches : []

                Rectangle {
                    property string hex: modelData
                    width: InputProfile.touchTarget(tokens.space(18),
                        editor.touchMode ? tokens.space(30) : 0)
                    height: width
                    radius: tokens.space(4)
                    color: hex
                    border.color: suggestionArea.containsMouse ? tokens.accent
                        : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                    border.width: suggestionArea.containsMouse
                        ? tokens.focusBorderWidth : tokens.normalBorderWidth

                    MouseArea {
                        id: suggestionArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        Accessible.role: Accessible.Button
                        Accessible.name: UiStrings.tr("color.editor.suggestion",
                            editor.settings && editor.settings.uiLang, [parent.hex])
                        onClicked: {
                            editor.syncFromColor(Qt.color(parent.hex))
                            editor.invalid = false
                            editor.markDraftDirty()
                            editor.pushFields()
                        }
                    }
                    HoverTooltip {
                        text: UiStrings.tr("color.editor.suggestion",
                            editor.settings && editor.settings.uiLang, [parent.hex])
                        hovered: surfaces && surfaces.inputAfford
                            ? suggestionArea.containsMouse
                                && surfaces.inputAfford.tooltipHoverShows
                            : suggestionArea.containsMouse
                    }
                }
            }
        }

        Row {
            spacing: tokens.space(8)
            readonly property real actionHeight: InputProfile.touchTarget(
                tokens.space(28), editor.touchMode ? tokens.space(34) : 0)

            Rectangle {
                id: applyButton
                readonly property bool canApply: !!(editor.settings
                    && editor.settings.healthy && !editor.invalid)
                width: applyLabel.implicitWidth + tokens.space(18)
                height: parent.actionHeight
                radius: tokens.cornerRadius
                color: !canApply
                    ? Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    : applyArea.pressed ? Util.alpha(tokens.accent, 0.85)
                    : applyArea.containsMouse ? Util.alpha(tokens.accent, 0.92)
                    : tokens.accent
                border.color: canApply ? tokens.accent
                    : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                border.width: Math.max(1, tokens.normalBorderWidth)
                opacity: canApply ? 1 : 0.45

                Text {
                    id: applyLabel
                    anchors.centerIn: parent
                    text: "\u2713 " + UiStrings.tr("color.editor.apply",
                        editor.settings && editor.settings.uiLang)
                    color: applyButton.canApply ? tokens.lockedInk : tokens.muted
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBodySmall
                    font.bold: true
                }

                MouseArea {
                    id: applyArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    enabled: applyButton.canApply
                    preventStealing: true
                    Accessible.role: Accessible.Button
                    Accessible.name: UiStrings.tr("color.editor.confirm",
                        editor.settings && editor.settings.uiLang, [editor.labelText])
                    onClicked: editor.applyDraft()
                }
                HoverTooltip {
                    text: UiStrings.tr("color.editor.confirm",
                        editor.settings && editor.settings.uiLang, [editor.labelText])
                    hovered: surfaces && surfaces.inputAfford
                        ? applyArea.containsMouse
                            && surfaces.inputAfford.tooltipHoverShows
                        : applyArea.containsMouse
                }
            }

            Rectangle {
                id: cancelButton
                width: cancelLabel.implicitWidth + tokens.space(18)
                height: parent.actionHeight
                radius: tokens.cornerRadius
                color: cancelArea.pressed ? tokens.accent
                    : cancelArea.containsMouse
                        ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                    : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                border.color: cancelArea.containsMouse
                    ? tokens.foreground
                    : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                border.width: Math.max(1, tokens.normalBorderWidth)

                Text {
                    id: cancelLabel
                    anchors.centerIn: parent
                    text: UiStrings.tr("color.editor.cancel",
                        editor.settings && editor.settings.uiLang)
                    color: cancelArea.pressed ? tokens.lockedInk : tokens.foreground
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBodySmall
                    font.bold: true
                }

                MouseArea {
                    id: cancelArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    Accessible.role: Accessible.Button
                    Accessible.name: UiStrings.tr("color.editor.cancelDraft", editor.settings && editor.settings.uiLang)
                    onClicked: {
                        editor.surfaces.endHexEdit()
                        editor.dismissed()
                    }
                }
                HoverTooltip {
                    text: UiStrings.tr("color.editor.cancelEdit", editor.settings && editor.settings.uiLang)
                    hovered: surfaces && surfaces.inputAfford
                        ? cancelArea.containsMouse
                            && surfaces.inputAfford.tooltipHoverShows
                        : cancelArea.containsMouse
                }
            }

            Text {
                visible: editor.invalid
                height: parent.actionHeight
                verticalAlignment: Text.AlignVCenter
                text: UiStrings.tr("color.editor.invalid", editor.settings && editor.settings.uiLang)
                color: tokens.urgent
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBodySmall
            }
        }
    }
    }
}
