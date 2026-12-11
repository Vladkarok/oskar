import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Ui
import "Config.js" as ConfigFile
import "Dwell.js" as Dwell
import "InputProfile.js" as InputProfile
import "SettingsPlacement.js" as SettingsPlacement
import "UiStrings.js" as UiStrings

// The settings popover. Lives on its own overlay window,
// not on the key grid: leftover-centre placement is the panel's, exclusive
// zone stays the keyboard band. Four sections — General, Emoji page, Dwell,
// Appearance — each under one separator and one header, drawn with the
// shell's own panel parts. The panel is the one persistence authority —
// this surface only reads effective values and issues changes through the
// settings interface. Scrolling
// changes height only.
Rectangle {
    id: popoverRoot

    // Hidden until the gear opens it. Leftover dismiss and this window
    // both key off this flag.
    visible: false

    // The settings interface (effective values and writes), the surfaces'
    // UI state, the chrome this card draws with (the live Omarchy theme,
    // whatever the keyboard's look), and the keyboard's own Theme facade,
    // read only for the values the rows show (radii, border on/off). The
    // panel is the one home of config state and writes; this file is
    // presentation.
    property SettingsFacade settings: null
    property SettingsSurfaces surfaces: null
    property var tokens
    property var keyTokens

    // Overlay size the popover may occupy. Placement (leftover centre) is
    // applied by the panel as x/y; this only clamps to the output.
    property real hostWidth: 0
    property real hostHeight: 0
    property real fullOverlayHeight: 0
    readonly property bool touchMode: !!(surfaces && surfaces.inputAfford
        && surfaces.inputAfford.minChromeTargetPx > 0)
    readonly property bool dwellPossible: !surfaces || !surfaces.inputAfford
        || surfaces.inputAfford.dwellPossible !== false
    readonly property bool dwellActive: !!(surfaces && surfaces.dwellActive)
    readonly property int dwellDelayMs: surfaces ? surfaces.dwellDelayMs : 800
    readonly property real chipSize: InputProfile.touchTarget(tokens.space(24),
        touchMode ? tokens.space(34) : 0)
    readonly property real rowHeight: InputProfile.touchTarget(tokens.space(28),
        touchMode ? tokens.space(36) : 0)

    // Reset-all's confirmation state, inline in the footer, reset when
    // the popover closes.
    property bool resetAllArmed: false

    // The language this card is drawn in: settings.uiLang, but taken only
    // while the card stands or as it opens. "Auto" follows the active
    // layout, so every us/ua switch flips uiLang — and a hidden card that
    // tracked it rebuilt every row's button group (hundreds of buttons) on
    // each switch nobody saw. Bound only until the first open writes it
    // (the card is built on that open), so it is born in the right
    // language and never builds its rows twice; imperative from then on.
    property string lang: settings ? settings.uiLang : "en"
    Connections {
        target: popoverRoot.settings
        function onUiLangChanged() {
            if (popoverRoot.visible) popoverRoot.lang = popoverRoot.settings.uiLang
        }
    }

    signal customColourRequested(string fieldName, string labelText)

    function handleOpened() {
        if (settings) popoverRoot.lang = settings.uiLang
        forceActiveFocus()
        resetRowDrafts()
        popoverRoot.resetAllArmed = false
        if (settings && (settings.configurationError !== "" || settings.stateError !== ""))
            contentFlickable.contentY = 0
    }

    // Because `popoverLoader` creates this item lazily when `popoverOpen` is
    // already `true`, Qt does not emit `visibleChanged` on the first open.
    Component.onCompleted: {
        if (visible) handleOpened()
    }

    onVisibleChanged: {
        if (visible) {
            handleOpened()
        } else {
            popoverRoot.resetAllArmed = false
            if (surfaces && surfaces.customEditorField === "")
                surfaces.endHexEdit()
        }
    }

    // A fresh open never shows a stale hex draft — the focus exception
    // and the confirmation state die with the surface.
    function resetRowDrafts() {
        var rows = colourRows()
        for (var i = 0; i < rows.length; i++) rows[i].resetDraft()
    }

    function colourRows() {
        return [keyBackgroundRow, controlKeyBackgroundRow, panelBackgroundRow,
            textColorRow, accentColorRow, borderColorRow]
    }

    // Every row not being typed into takes the colour now in force. Called
    // on a follow flip and on any override change (reset-all, an external
    // edit), after the change settles. The rows write their hex fields
    // imperatively, so this does not rely on their effective-colour binding
    // notifying (SettingsColorRow.showCommitted).
    function syncColourRows() {
        Qt.callLater(popoverRoot.syncColourRowsNow)
    }
    function syncColourRowsNow() {
        var rows = colourRows()
        for (var i = 0; i < rows.length; i++) {
            // A draft the user typed and has not applied is theirs.
            if (rows[i].editingThis || rows[i].draftDirty) continue
            rows[i].showCommitted()
        }
    }

    function adoptAppliedColour(fieldName, hex) {
        var rows = colourRows()
        for (var i = 0; i < rows.length; i++) {
            if (rows[i].fieldName === fieldName) {
                rows[i].adoptHex(hex)
                return
            }
        }
    }

    // Current-content paste into the active hex draft: insert locally
    // into the focused row field; never ask the helper to type.
    function insertHexText(text) {
        var rows = colourRows()
        for (var i = 0; i < rows.length; i++) {
            var row = rows[i]
            if (surfaces.hexEditing && surfaces.hexEditField === row.fieldName) {
                var field = row.padTarget()
                ConfigFile.fieldSelectAll(field)
                ConfigFile.fieldInsert(field, text)
                return
            }
        }
    }

    // Escape closes the popover — but read the constraint before trusting
    // it: the layer surface takes no keyboard focus for its whole life
    // EXCEPT while a hex field is active — the one exception — so this
    // handler can normally never fire: the compositor delivers the surface
    // no keys, and outside click is the dismissal that works. While a hex
    // field holds the surface's OnDemand focus, keys DO arrive — and Escape
    // reaches the focused TextInput's own handler first (it reverts the
    // draft and hands the focus policy back); only when the field's focus
    // has moved does this popover-level handler see anything.
    Keys.onEscapePressed: popoverRoot.surfaces.closePopover()

    // Column geometry: rows are left-packed — every label stands in a
    // column sized to the WIDEST label, measured against the live theme
    // font (hidden real Texts, not a FontMetrics snapshot — that can
    // measure the default font before the theme's mono face applies and
    // never re-run), and every control begins at the same x.
    Column {
        id: labelProbe
        visible: false
        Repeater {
            model: popoverRoot.settingsRowLabels
            Text {
                text: modelData
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
            }
        }
    }
    // The row labels in the UI's language, one per row that exists: this
    // array feeds the width probe, so the column sizes itself to the WIDEST
    // TRANSLATION while the language stands — a Cyrillic label must not
    // clip against a column measured in English.
    readonly property var settingsRowLabels:
        [UiStrings.tr("settings.row.mode", popoverRoot.lang),
         UiStrings.tr("settings.row.size", popoverRoot.lang),
         UiStrings.tr("settings.row.language", popoverRoot.lang),
         UiStrings.tr("settings.row.inputProfile", popoverRoot.lang),
         UiStrings.tr("settings.row.superMark", popoverRoot.lang),
         UiStrings.tr("settings.row.sound", popoverRoot.lang),
         UiStrings.tr("settings.row.emojiPicking", popoverRoot.lang),
         UiStrings.tr("settings.row.emojiPageSize", popoverRoot.lang),
         UiStrings.tr("settings.row.emojiDrag", popoverRoot.lang),
         UiStrings.tr("settings.row.dwellTyping", popoverRoot.lang),
         UiStrings.tr("settings.row.dwellDelay", popoverRoot.lang),
         UiStrings.tr("settings.row.look", popoverRoot.lang),
         UiStrings.tr("settings.row.keyRadius", popoverRoot.lang),
         UiStrings.tr("settings.row.panelRadius", popoverRoot.lang),
         UiStrings.tr("settings.row.keyBackground", popoverRoot.lang),
         UiStrings.tr("settings.row.controlKeyBackground", popoverRoot.lang),
         UiStrings.tr("settings.row.panelBackground", popoverRoot.lang),
         UiStrings.tr("settings.row.textColor", popoverRoot.lang),
         UiStrings.tr("settings.row.accentColor", popoverRoot.lang),
         UiStrings.tr("settings.row.panelBorder", popoverRoot.lang)]
    readonly property real labelColumnWidth: {
        var widest = 0
        for (var i = 0; i < labelProbe.children.length; i++) {
            var w = labelProbe.children[i].implicitWidth
            if (w > widest) widest = w
        }
        return Math.ceil(widest)
    }
    // Where every row's control begins: past the label column, one fixed
    // breath of space between words and values.
    readonly property real controlColumnX: labelColumnWidth + tokens.space(14)

    // The widest non-choice control line: the border row — its switch, the
    // switch's reset, then the colour group (square, hex, check slot,
    // reset). The other colour rows are that line without the switch.
    Row {
        id: controlProbe
        visible: false
        spacing: tokens.space(6)

        Rectangle { width: probeSwitch.trackWidth; height: 1 }
        ToggleSwitch { id: probeSwitch; visible: false }
        Rectangle { width: popoverRoot.chipSize; height: 1 }
        Rectangle { width: popoverRoot.chipSize; height: 1 }
        Rectangle { width: tokens.space(76); height: 1 }
        Rectangle { width: popoverRoot.chipSize; height: 1 }
        Rectangle { width: popoverRoot.chipSize; height: 1 }
    }
    // The widest choice row plus its reset chip must fit the zone too, or
    // the chip is cut off at the popover's edge. The shell's chips size to
    // their labels (in the theme's mono face a bold selected label is the
    // same width as a plain one, so choosing never reflows the row).
    readonly property real widestChoice: Math.max(modeControl.implicitWidth,
        sizeControl.implicitWidth, languageControl.implicitWidth,
        inputProfileControl.implicitWidth, superMarkControl.implicitWidth,
        emojiPickingControl.implicitWidth, emojiPageSizeControl.implicitWidth,
        emojiDragControl.implicitWidth, lookControl.implicitWidth)
    readonly property real controlZoneWidth: Math.max(controlProbe.implicitWidth,
        widestChoice + tokens.space(6) + popoverRoot.chipSize)

    // Fixed compact width — fixed by CONTENT: the control column x plus the
    // widest control block any row lays down, plus the popover's own
    // margins. Scaled by the theme's spacing scale, the same ui scale the
    // fonts and paddings inside derive from, rather than tracked to the
    // keyboard's size preset, which scales keys, not text. Clamped to the
    // card so a long label or large theme font cannot overflow the keyboard.
    readonly property real naturalWidth: tokens.space(10) * 2 + controlColumnX
        + Math.max(controlZoneWidth, tokens.space(180))
    readonly property real maxPopoverWidth: hostWidth > 0
        ? Math.max(0, hostWidth - tokens.space(6) * 2) : naturalWidth
    width: maxPopoverWidth > 0 ? Math.min(naturalWidth, maxPopoverWidth)
        : naturalWidth
    readonly property real maxPopoverHeight: hostHeight > 0 || fullOverlayHeight > 0
        ? SettingsPlacement.overlayMaxHeight(hostHeight, fullOverlayHeight,
            tokens.space(180), tokens.space(6))
        : tokens.space(120)
    height: Math.min(Math.max(stickyHeader.height + contentColumn.implicitHeight + tokens.space(10) * 2 + tokens.space(6),
        tokens.space(120)), maxPopoverHeight)
    radius: tokens.panelRadius
    // One step distinct from the card beneath, contrast-bounded on every theme.
    color: tokens.cardSurfaceColor
    border.color: tokens.cardBorderColor
    border.width: Math.max(1, tokens.normalBorderWidth)
    clip: true
    z: 4

    // The popover's own background accepts clicks: rows, labels and row
    // gaps are INSIDE the popover, so a press on them is never an outside
    // click — the dismiss area under this surface only sees presses that
    // actually left the popover, consistently whether or not the rows
    // overflow into a scroll. Declared ahead of the Flickable (which claims
    // no taps while not interactive) so every unclaimed press inside lands
    // here and stops.
    MouseArea {
        anchors.fill: parent
        hoverEnabled: false
    }

    // ---- shared row parts ----

    // A section's head: the shell's separator and section header, the pair
    // every Omarchy panel opens a section with.
    component SettingsSection: Column {
        property string title: ""
        width: parent ? parent.width : 0
        spacing: tokens.space(6)
        topPadding: tokens.space(3)

        PanelSeparator {
            foreground: tokens.foreground
        }
        PanelSectionHeader {
            text: parent.title
            foreground: tokens.foreground
            fontFamily: tokens.fontFamily
        }
    }

    component SettingsRowLabel: Text {
        anchors {
            left: parent.left
            verticalCenter: parent.verticalCenter
        }
        color: tokens.foreground
        font.family: tokens.fontFamily
        font.pixelSize: tokens.fontBody
    }

    // The shell's switch, track aligned with every other row's control
    // column (its hover ring pads outside the track, so the switch sits
    // one pad left of the column). Refuses clicks while a malformed file
    // stands.
    component SettingsSwitch: ToggleSwitch {
        id: sw
        property bool allowDwell: true
        x: popoverRoot.controlColumnX - cursorPad
        foreground: tokens.foreground
        accent: tokens.accent
        interactive: settings.healthy
        // The ring's pad is part of the geometry above; it stays while the
        // switch refuses clicks.
        cursorRing: true
        // Latch on any toggle (physical click or dwell) so the switch never
        // double-toggles while the pointer stays parked over it.
        Component.onCompleted: sw.toggled.connect(swDwell.latch)
        DwellTrigger {
            id: swDwell
            active: popoverRoot.dwellActive && sw.allowDwell
            hovered: sw.containsMouse
            canTrigger: sw.interactive && !sw.busy
            delayMs: popoverRoot.dwellDelayMs
            accentColor: tokens.accent
            onTriggered: sw.toggled()
        }
    }

    // The shell's pick-one chips. Never a Tab stop: this surface takes no
    // keyboard focus. The group emits on every click; the rows write only
    // a change. Rows handle `picked`, relayed from the group's `changed`:
    // qmllint cannot match an `onChanged` handler to a declared signal,
    // and the static check gates on exactly that message.
    component SettingsChoice: ButtonGroup {
        id: choice
        // Values excluded from dwell (e.g. "touch" on inputProfileControl so a
        // pure-dwell user cannot accidentally disable hover-based dwell).
        property var dwellSkipValues: []
        property int dwellHoverIndex: -1
        property int dwellLatchedIndex: -1
        signal picked(string value)
        function clearDwell() {
            choiceDwellTimer.stop()
            choice.dwellHoverIndex = -1
            choice.dwellLatchedIndex = -1
            choice.cursorIndex = -1
        }
        function armDwell() {
            choiceDwellTimer.stop()
            choice.cursorIndex = -1
            if (!popoverRoot.visible || !popoverRoot.dwellActive || !choice.enabled) return
            if (choice.dwellHoverIndex < 0 || choice.dwellHoverIndex >= choice.options.length) return
            if (choice.dwellHoverIndex === choice.dwellLatchedIndex) return
            var v = choice.optionValue(choice.options[choice.dwellHoverIndex])
            if (v === choice.value) return
            if (choice.dwellSkipValues && choice.dwellSkipValues.indexOf(v) >= 0) return
            choice.cursorIndex = choice.dwellHoverIndex
            choiceDwellTimer.interval = Math.max(1, Dwell.chromeDelayFor(popoverRoot.dwellDelayMs))
            choiceDwellTimer.restart()
        }
        Component.onCompleted: {
            choice.changed.connect(function (v) {
                choiceDwellTimer.stop()
                choice.cursorIndex = -1
                if (choice.dwellHoverIndex >= 0) choice.dwellLatchedIndex = choice.dwellHoverIndex
                choice.picked(v)
            })
            choice.hovered.connect(function (idx, isHovered) {
                if (isHovered) {
                    if (choice.dwellLatchedIndex !== idx) choice.dwellLatchedIndex = -1
                    choice.dwellHoverIndex = idx
                    choice.armDwell()
                } else if (choice.dwellHoverIndex === idx) {
                    choice.clearDwell()
                } else if (choice.dwellLatchedIndex === idx) {
                    choice.dwellLatchedIndex = -1
                }
            })
        }
        Connections {
            target: popoverRoot
            function onVisibleChanged() { if (!popoverRoot.visible) choice.clearDwell() }
            function onDwellActiveChanged() { if (!popoverRoot.dwellActive) choice.clearDwell() }
        }
        x: popoverRoot.controlColumnX
        focusable: false
        spacing: tokens.space(4)
        foreground: tokens.foreground
        accent: tokens.accent
        fontFamily: tokens.fontFamily
        fontSize: tokens.fontBody
        enabled: settings.healthy
        Timer {
            id: choiceDwellTimer
            repeat: false
            onTriggered: {
                choice.cursorIndex = -1
                if (!popoverRoot.visible || !popoverRoot.dwellActive || !choice.enabled) return
                if (choice.dwellHoverIndex < 0 || choice.dwellHoverIndex >= choice.options.length) return
                var v = choice.optionValue(choice.options[choice.dwellHoverIndex])
                if (choice.dwellSkipValues && choice.dwellSkipValues.indexOf(v) >= 0) return
                choice.dwellLatchedIndex = choice.dwellHoverIndex
                if (v !== choice.value) choice.picked(v)
            }
        }
    }

    // One step button of the stepper: bordered chip, dimmed at the end it
    // cannot pass. Touch-gated hold-to-repeat lets wide ranges (dwell delay)
    // step without 16 taps while leaving mouse clicks byte-identical.
    component StepButton: Rectangle {
        id: stepButton
        property string text: ""
        property bool canStep: true
        property string accessName: ""
        property string tipText: ""
        property bool heldRepeated: false
        signal stepRequested()
        width: popoverRoot.chipSize
        height: popoverRoot.chipSize
        radius: tokens.cornerRadius
        color: stepArea.pressed && stepButton.canStep && stepButton.enabled
            ? tokens.accent
            : stepArea.containsMouse && stepButton.canStep && stepButton.enabled
                ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
        border.color: stepArea.containsMouse && stepButton.canStep && stepButton.enabled
            ? tokens.accent : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
        border.width: tokens.normalBorderWidth
        opacity: canStep && enabled ? 1 : 0.4

        function stopRepeat() {
            repeatDelay.stop()
            repeatTick.stop()
        }

        onCanStepChanged: if (!canStep) stopRepeat()
        onEnabledChanged: if (!enabled) stopRepeat()
        onVisibleChanged: if (!visible) stopRepeat()

        Text {
            anchors.centerIn: parent
            text: stepButton.text
            color: stepArea.pressed && stepButton.canStep && stepButton.enabled
                ? tokens.background : tokens.foreground
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontBodySmall
            font.bold: true
        }

        MouseArea {
            id: stepArea
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton
            cursorShape: stepButton.canStep && stepButton.enabled
                ? Qt.PointingHandCursor : Qt.ArrowCursor
            enabled: stepButton.enabled && stepButton.canStep
            Accessible.role: Accessible.Button
            Accessible.name: stepButton.accessName
            onPressed: {
                stepDwell.latch()
                stepButton.heldRepeated = false
                if (popoverRoot.touchMode && stepButton.canStep && stepButton.enabled)
                    repeatDelay.restart()
            }
            onPositionChanged: {
                if (pressed && !containsMouse) stepButton.stopRepeat()
            }
            onReleased: stepButton.stopRepeat()
            onCanceled: {
                stepButton.stopRepeat()
                stepButton.heldRepeated = false
            }
            onClicked: {
                if (stepButton.heldRepeated) {
                    stepButton.heldRepeated = false
                    return
                }
                stepButton.stepRequested()
            }
        }
        DwellTrigger {
            id: stepDwell
            active: popoverRoot.dwellActive
            hovered: stepArea.containsMouse
            canTrigger: stepButton.enabled && stepButton.canStep && !stepArea.pressed
            delayMs: popoverRoot.dwellDelayMs
            accentColor: tokens.accent
            onTriggered: stepButton.stepRequested()
        }
        Timer {
            id: repeatDelay
            interval: 380
            repeat: false
            onTriggered: {
                if (!popoverRoot.touchMode || !stepArea.pressed || !stepArea.containsMouse
                        || !stepButton.canStep || !stepButton.enabled)
                    return
                stepButton.heldRepeated = true
                stepButton.stepRequested()
                repeatTick.restart()
            }
        }
        Timer {
            id: repeatTick
            interval: 110
            repeat: true
            onTriggered: {
                if (!popoverRoot.touchMode || !stepArea.pressed || !stepArea.containsMouse
                        || !stepButton.canStep || !stepButton.enabled) {
                    stop()
                    return
                }
                stepButton.stepRequested()
            }
        }
        HoverTooltip {
            text: stepButton.tipText
            hovered: popoverRoot.surfaces && popoverRoot.surfaces.inputAfford
                && popoverRoot.surfaces.inputAfford.tooltipHoverShows
                ? stepArea.containsMouse : false
        }
    }

    // Radius and delay rows: a compact integer stepper. One click, one
    // override, one atomic write. `step` is the increment (radii step by
    // one; the dwell delay steps by 100 ms). A click moves toward the
    // range and clamps at its ends (Config.stepTarget), so a hand-edited
    // value outside the range or off the grid still steps; a button
    // dims exactly when it has no move. `writable` false keeps the value
    // shown and takes no clicks.
    component SettingsStepper: Item {
        id: stepper
        property int value: 0
        property int minimum: 0
        property int maximum: 24
        property int step: 1
        property bool writable: true
        signal stepped(int value)
        width: stepRow.width
        height: popoverRoot.chipSize

        function target(direction) {
            return ConfigFile.stepTarget(stepper.value, direction, stepper.step,
                stepper.minimum, stepper.maximum)
        }

        function bump(direction) {
            var next = stepper.target(direction)
            if (next === null) return
            stepper.stepped(next)
        }

        Row {
            id: stepRow
            anchors.verticalCenter: parent.verticalCenter
            spacing: tokens.space(6)

            StepButton {
                text: "−"
                canStep: stepper.target(-1) !== null
                enabled: settings.healthy && stepper.writable
                accessName: UiStrings.tr("access.decreaseValue", popoverRoot.lang)
                tipText: UiStrings.tr("settings.decrease", popoverRoot.lang)
                onStepRequested: stepper.bump(-1)
            }

            Item {
                // Wide enough for the biggest value any row shows — the
                // dwell delay reaches four digits, and a clipped number
                // in a stepper is a wrong number.
                width: Math.max(tokens.space(28), valueText.implicitWidth)
                height: popoverRoot.chipSize

                Text {
                    id: valueText
                    anchors.centerIn: parent
                    text: stepper.value
                    color: tokens.foreground
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBodySmall
                    font.bold: true
                }
            }

            StepButton {
                text: "+"
                canStep: stepper.target(1) !== null
                enabled: settings.healthy && stepper.writable
                accessName: UiStrings.tr("access.increaseValue", popoverRoot.lang)
                tipText: UiStrings.tr("settings.increase", popoverRoot.lang)
                onStepRequested: stepper.bump(1)
            }
        }
    }

    component SettingsHint: Text {
        width: parent ? parent.width : 0
        color: tokens.cardHintColor
        font.family: tokens.fontFamily
        font.pixelSize: tokens.fontBodySmall
        wrapMode: Text.Wrap
    }

    // ---- sticky header: title + close button + quick section jumps ----

    function jumpToSection(sectionItem) {
        if (!sectionItem) return
        var maxScroll = Math.max(0, contentFlickable.contentHeight - contentFlickable.height)
        contentFlickable.contentY = Math.min(maxScroll, Math.max(0, sectionItem.y))
    }

    Column {
        id: stickyHeader
        anchors {
            top: parent.top
            left: parent.left
            right: parent.right
            topMargin: tokens.space(10)
            leftMargin: tokens.space(10)
            rightMargin: tokens.space(10)
        }
        spacing: tokens.space(6)
        z: 2

        Item {
            width: parent.width
            height: InputProfile.touchTarget(tokens.space(26),
                popoverRoot.touchMode ? tokens.space(36) : 0)

            Text {
                anchors {
                    left: parent.left
                    verticalCenter: parent.verticalCenter
                }
                text: UiStrings.tr("settings.title", popoverRoot.lang)
                color: tokens.foreground
                font.family: tokens.fontFamily
                font.pixelSize: tokens.fontBody
                font.bold: true
            }

            Rectangle {
                id: settingsCloseBtn
                anchors {
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                }
                width: InputProfile.touchTarget(tokens.space(26),
                    popoverRoot.touchMode ? tokens.space(36) : 0)
                height: width
                radius: tokens.cornerRadius
                color: settingsCloseHit.pressed ? tokens.urgent
                    : settingsCloseHit.containsMouse
                        ? Util.alpha(tokens.urgent, tokens.hoverFillAlpha)
                        : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                border.color: settingsCloseHit.containsMouse
                    ? Util.alpha(tokens.urgent, tokens.pressedFillAlpha)
                    : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                border.width: tokens.normalBorderWidth

                Text {
                    anchors.centerIn: parent
                    text: "\u00d7"
                    color: settingsCloseHit.pressed ? tokens.background
                        : settingsCloseHit.containsMouse ? tokens.urgent : tokens.foreground
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBody
                }

                MouseArea {
                    id: settingsCloseHit
                    anchors.fill: parent
                    hoverEnabled: true
                    Accessible.role: Accessible.Button
                    Accessible.name: UiStrings.tr("action.close", popoverRoot.lang)
                    onPressed: closeDwell.latch()
                    onClicked: {
                        if (!popoverRoot.surfaces) return
                        if (popoverRoot.surfaces.customEditorField !== "")
                            popoverRoot.surfaces.closeCustomEditor()
                        popoverRoot.surfaces.closePopover()
                    }
                }
                DwellTrigger {
                    id: closeDwell
                    active: popoverRoot.dwellActive
                    hovered: settingsCloseHit.containsMouse
                    canTrigger: !settingsCloseHit.pressed
                    delayMs: popoverRoot.dwellDelayMs
                    accentColor: tokens.urgent
                    onTriggered: {
                        if (!popoverRoot.surfaces) return
                        if (popoverRoot.surfaces.customEditorField !== "")
                            popoverRoot.surfaces.closeCustomEditor()
                        popoverRoot.surfaces.closePopover()
                    }
                }
            }
        }

        // Quick jump bar so Appearance and Dwell are always 1 click away.
        // Hidden on ultra-cramped viewports so the scroll area always keeps
        // room to reach Size and other controls.
        Flow {
            visible: popoverRoot.height >= tokens.space(220)
            width: parent.width
            spacing: tokens.space(4)

            Repeater {
                model: [
                    { key: "settings.section.general", target: generalSection },
                    { key: "settings.section.emoji", target: emojiSection },
                    { key: "settings.section.dwell", target: dwellSection },
                    { key: "settings.section.appearance", target: appearanceSection }
                ]

                Rectangle {
                    property var jumpItem: modelData
                    width: jumpLabel.implicitWidth + tokens.space(12)
                    height: popoverRoot.chipSize
                    radius: tokens.cornerRadius
                    color: jumpHit.pressed ? tokens.accent
                        : jumpHit.containsMouse
                            ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                            : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    border.color: jumpHit.containsMouse
                        ? tokens.accent
                        : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                    border.width: tokens.normalBorderWidth

                    Text {
                        id: jumpLabel
                        anchors.centerIn: parent
                        text: UiStrings.tr(jumpItem.key, popoverRoot.lang)
                        color: jumpHit.pressed ? tokens.background : tokens.foreground
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                    }

                    MouseArea {
                        id: jumpHit
                        anchors.fill: parent
                        hoverEnabled: true
                        Accessible.role: Accessible.Button
                        Accessible.name: jumpLabel.text
                        onPressed: jumpDwell.latch()
                        onClicked: popoverRoot.jumpToSection(jumpItem.target)
                    }
                    DwellTrigger {
                        id: jumpDwell
                        active: popoverRoot.dwellActive
                        hovered: jumpHit.containsMouse
                        canTrigger: !jumpHit.pressed
                        delayMs: popoverRoot.dwellDelayMs
                        accentColor: tokens.accent
                        onTriggered: popoverRoot.jumpToSection(jumpItem.target)
                    }
                }
            }
        }
    }

    // ---- content ----

    Flickable {
        id: contentFlickable
        anchors {
            top: stickyHeader.bottom
            topMargin: tokens.space(6)
            left: parent.left
            right: parent.right
            bottom: parent.bottom
            leftMargin: tokens.space(10)
            rightMargin: tokens.space(10)
            bottomMargin: tokens.space(10)
        }
        contentWidth: contentColumn.width
        contentHeight: contentColumn.implicitHeight
        interactive: contentHeight > height || contentWidth > width
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: ScrollBar {
            policy: contentFlickable.contentHeight > contentFlickable.height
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
            policy: contentFlickable.contentWidth > contentFlickable.width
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
            id: contentColumn
            width: Math.max(contentFlickable.width,
                popoverRoot.naturalWidth - tokens.space(10) * 2)
            spacing: tokens.space(7)

            // The malformed-file notice sits ABOVE every section so an
            // unreadable config.json or state.json is visible immediately on
            // open instead of buried below the scroll fold.
            Rectangle {
                width: parent.width
                visible: settings.configurationError !== ""
                    || settings.stateError !== ""
                implicitHeight: malformedText.implicitHeight + tokens.space(12)
                radius: tokens.cornerRadius
                color: Util.alpha(tokens.urgent, 0.12)
                border.color: Util.alpha(tokens.urgent, 0.55)
                border.width: Math.max(1, tokens.normalBorderWidth)

                Text {
                    id: malformedText
                    anchors {
                        left: parent.left
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                        leftMargin: tokens.space(8)
                        rightMargin: tokens.space(8)
                    }
                    text: (settings.configurationError
                        ? UiStrings.tr("settings.hint.configError", popoverRoot.lang,
                            [settings.configurationError])
                        : "")
                        + (settings.configurationError && settings.stateError ? "\n" : "")
                        + (settings.stateError
                        ? UiStrings.tr("settings.hint.stateError", popoverRoot.lang,
                            [settings.stateError])
                        : "")
                    color: tokens.urgent
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBodySmall
                    wrapMode: Text.Wrap
                }
            }

            // ---- GENERAL ----

            SettingsSection {
                id: generalSection
                title: UiStrings.tr("settings.section.general", popoverRoot.lang)
            }

            // Mode. The chips name the STATE, unlike the bar's button which
            // names the action.
            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy ? 1 : 0.55

                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.mode", popoverRoot.lang)
                }

                SettingsChoice {
                    id: modeControl
                    anchors.verticalCenter: parent.verticalCenter
                    options: [
                        { value: ConfigFile.MODE_DOCKED,
                          label: UiStrings.tr("settings.mode.docked", popoverRoot.lang) },
                        { value: ConfigFile.MODE_FLOATING,
                          label: UiStrings.tr("settings.mode.floating", popoverRoot.lang) }
                    ]
                    value: settings.mode
                    onPicked: function (picked) {
                        if (picked !== modeControl.value) settings.setMode(picked)
                    }
                }

                SettingsResetChip {
                    anchors {
                        left: modeControl.right
                        leftMargin: tokens.space(6)
                        verticalCenter: parent.verticalCenter
                    }
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "mode"
                }
            }

            // Size: the direct chooser. Choosing the active preset is a
            // no-op; a different one re-derives the floating anchor exactly
            // once, through chooseSizePreset.
            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy ? 1 : 0.55

                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.size", popoverRoot.lang)
                }

                SettingsChoice {
                    id: sizeControl
                    anchors.verticalCenter: parent.verticalCenter
                    options: settings.sizePresetOrder.map(function (preset) {
                        return { value: preset, label: settings.sizePresetLabels[preset] }
                    })
                    value: settings.sizePreset
                    onPicked: function (picked) { settings.chooseSizePreset(picked) }
                }

                SettingsResetChip {
                    anchors {
                        left: sizeControl.right
                        leftMargin: tokens.space(6)
                        verticalCenter: parent.verticalCenter
                    }
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "sizePreset"
                }
            }

            // Interface language: the override every word on this card
            // hangs off. "auto" follows the active layout (ua -> Ukrainian,
            // ru -> Russian, anything else English — the shipped
            // searchPlaceholder mapping), en/ru/uk pin the UI regardless of
            // the layout. The pinned choices are endonyms — a chooser's
            // entries name themselves in their own language, whatever the
            // rest of the card is speaking — so only "Auto" translates.
            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy ? 1 : 0.55

                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.language", popoverRoot.lang)
                }

                SettingsChoice {
                    id: languageControl
                    anchors.verticalCenter: parent.verticalCenter
                    readonly property var languageLabels: ({
                        auto: UiStrings.tr("settings.lang.auto", popoverRoot.lang),
                        en: "English", ru: "Русский", uk: "Українська"
                    })
                    // The offered languages mirror the seat's layouts:
                    // Auto and English always, plus each translation
                    // whose layout is installed — a us,ua seat never
                    // sees a Русский segment it cannot type.
                    options: UiStrings.languageChoices(settings.layoutCodes)
                        .map(function (code) {
                            return { value: code,
                                label: languageControl.languageLabels[code] }
                        })
                    value: settings.uiLanguageDisplay
                    onPicked: function (picked) {
                        if (picked !== languageControl.value)
                            settings.setOverride("uiLanguage", picked)
                    }
                }

                SettingsResetChip {
                    anchors {
                        left: languageControl.right
                        leftMargin: tokens.space(6)
                        verticalCenter: parent.verticalCenter
                    }
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "uiLanguage"
                }
            }

            // Pointer profile: which pointer world the panel answers as.
            // auto (the default) activates the touch affordances when the
            // panel observes touch events — a 2-in-1 flipping modes never
            // visits Settings — and mouse/touch pin the world over the
            // observation. The effective behaviour (release-typing, no
            // dwell, grown chrome targets) is InputProfile.js's table;
            // this row only writes the setting.
            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy ? 1 : 0.55

                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.inputProfile", popoverRoot.lang)
                }

                SettingsChoice {
                    id: inputProfileControl
                    anchors.verticalCenter: parent.verticalCenter
                    // Refuse dwelling "touch" so a click-free user cannot
                    // accidentally disable hover-based dwell (decisions §128).
                    dwellSkipValues: ["touch"]
                    readonly property var profileLabels: ({
                        auto: UiStrings.tr("settings.profile.auto", popoverRoot.lang),
                        mouse: UiStrings.tr("settings.profile.mouse", popoverRoot.lang),
                        touch: UiStrings.tr("settings.profile.touch", popoverRoot.lang)
                    })
                    options: ConfigFile.INPUT_PROFILES.map(function (value) {
                        var label = inputProfileControl.profileLabels[value]
                        // The flip made visible: when the OBSERVATION
                        // flipped auto to touch, the AUTO chip says so —
                        // typing semantics changed and the user deserves
                        // the one-word notice where the escape lives. The
                        // fact is the OBSERVATION (a synthesized press
                        // arrived), not the effective profile: a
                        // hand-pinned Touch has no news to announce.
                        // The dwell guard hides the notice too: with
                        // dwell enabled the observation never flips
                        // anything, and a lit notice over unchanged mouse
                        // semantics would be a lying notice.
                        if (value === "auto"
                                && surfaces.touchObserved
                                && settings.inputProfile === "auto"
                                && !settings.dwellEnabled)
                            label = UiStrings.tr("settings.profile.autoTouch",
                                popoverRoot.lang)
                        return { value: value, label: label }
                    })
                    value: settings.inputProfile
                    onPicked: function (picked) {
                        if (picked !== inputProfileControl.value)
                            settings.setOverride("inputProfile", picked)
                    }
                }

                SettingsResetChip {
                    anchors {
                        left: inputProfileControl.right
                        leftMargin: tokens.space(6)
                        verticalCenter: parent.verticalCenter
                    }
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "inputProfile"
                }
            }

            // Super mark: what the Super cap draws — the word by default, a
            // mark by choice. Choosing the standing mark is a no-op — no
            // movement, no config write — like choosing the active preset.
            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy ? 1 : 0.55

                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.superMark", popoverRoot.lang)
                }

                SettingsChoice {
                    id: superMarkControl
                    anchors.verticalCenter: parent.verticalCenter
                    // Omarchy, Windows and macOS are names and stay; the
                    // word and the penguin translate.
                    readonly property var superMarkLabels:
                        ({ word: UiStrings.tr("settings.superMark.word", popoverRoot.lang),
                           omarchy: "Omarchy", windows: "Windows",
                           macos: "macOS",
                           penguin: UiStrings.tr("settings.superMark.penguin", popoverRoot.lang) })
                    options: ConfigFile.SUPER_MARKS.map(function (mark) {
                        return { value: mark, label: superMarkControl.superMarkLabels[mark] }
                    })
                    value: settings.superMark
                    onPicked: function (picked) { settings.setSuperMark(picked) }
                }

                SettingsResetChip {
                    anchors {
                        left: superMarkControl.right
                        leftMargin: tokens.space(6)
                        verticalCenter: parent.verticalCenter
                    }
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "superMark"
                }
            }

            // Sound: the same immediate setOverride path every other control
            // uses.
            Item {
                width: parent.width
                // The unavailable note takes a line of its own: the row
                // grows only while it shows, so the word is never clipped
                // against the switch.
                height: settings.sound && settings.soundUnavailable
                    ? tokens.space(44) : tokens.space(28)
                opacity: settings.healthy ? 1 : 0.55

                SettingsRowLabel {
                    id: soundRowLabel
                    anchors.verticalCenterOffset:
                        settings.sound && settings.soundUnavailable
                            ? -tokens.space(7) : 0
                    text: UiStrings.tr("settings.row.sound", popoverRoot.lang)
                }

                Text {
                    anchors {
                        left: parent.left
                        top: soundRowLabel.bottom
                        topMargin: 1
                    }
                    visible: settings.sound && settings.soundUnavailable
                    text: settings.soundUnavailableReason === "ffmpeg"
                        ? UiStrings.tr("settings.sound.missingFfmpeg", popoverRoot.lang)
                        : settings.soundUnavailableReason === "multimedia"
                            ? UiStrings.tr("settings.sound.missingMultimedia", popoverRoot.lang)
                            : UiStrings.tr("settings.sound.unavailable", popoverRoot.lang)
                    color: tokens.urgent
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBodySmall
                }

                SettingsSwitch {
                    id: soundSwitch
                    anchors.verticalCenter: parent.verticalCenter
                    checked: settings.sound
                    Accessible.role: Accessible.CheckBox
                    Accessible.name: soundRowLabel.text
                    Accessible.checked: settings.sound
                    onToggled: settings.setOverride("sound", !settings.sound)
                }

                SettingsResetChip {
                    anchors {
                        left: soundSwitch.right
                        verticalCenter: parent.verticalCenter
                    }
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "sound"
                }
            }

            // ---- EMOJI PAGE ----

            SettingsSection {
                id: emojiSection
                title: UiStrings.tr("settings.section.emoji", popoverRoot.lang)
            }

            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy ? 1 : 0.55
                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.emojiPicking", popoverRoot.lang)
                }
                SettingsChoice {
                    id: emojiPickingControl
                    anchors.verticalCenter: parent.verticalCenter
                    options: [
                        { value: "false",
                          label: UiStrings.tr("settings.emoji.keepOpen", popoverRoot.lang) },
                        { value: "true",
                          label: UiStrings.tr("settings.emoji.close", popoverRoot.lang) }
                    ]
                    value: String(settings.emojiCloseAfterPick)
                    onPicked: function (picked) {
                        // The chips carry strings; this row is a boolean,
                        // and writing "true"/"false" to config.json
                        // resurrects exactly the legacy string form the
                        // loader's heal exists to cure — every other
                        // boolean saves as a real boolean.
                        if (picked !== emojiPickingControl.value)
                            settings.setOverride("emojiCloseAfterPick",
                                picked === "true")
                    }
                }
                SettingsResetChip {
                    anchors.left: emojiPickingControl.right
                    anchors.leftMargin: tokens.space(6)
                    anchors.verticalCenter: parent.verticalCenter
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "emojiCloseAfterPick"
                }
            }

            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy ? 1 : 0.55
                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.emojiPageSize", popoverRoot.lang)
                }
                SettingsChoice {
                    id: emojiPageSizeControl
                    anchors.verticalCenter: parent.verticalCenter
                    options: [
                        { value: "medium", label: "M" },
                        { value: "large", label: "L" },
                        { value: "x-large", label: "XL" }
                    ]
                    value: settings.emojiPageSize
                    onPicked: function (picked) {
                        if (picked !== emojiPageSizeControl.value)
                            settings.setOverride("emojiPageSize", picked)
                    }
                }
                SettingsResetChip {
                    anchors.left: emojiPageSizeControl.right
                    anchors.leftMargin: tokens.space(6)
                    anchors.verticalCenter: parent.verticalCenter
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "emojiPageSize"
                }
            }

            // Whether the emoji page grows its drag strip. The picking
            // row's own shape and the same string-carrying rule (the value
            // arrives as "true"/"false" and must be written a real boolean).
            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy ? 1 : 0.55
                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.emojiDrag", popoverRoot.lang)
                }
                SettingsChoice {
                    id: emojiDragControl
                    anchors.verticalCenter: parent.verticalCenter
                    options: [
                        { value: "false",
                          label: UiStrings.tr("settings.emojiDrag.inPlace", popoverRoot.lang) },
                        { value: "true",
                          label: UiStrings.tr("settings.emojiDrag.movable", popoverRoot.lang) }
                    ]
                    value: String(settings.emojiDrag)
                    onPicked: function (picked) {
                        if (picked !== emojiDragControl.value)
                            settings.setOverride("emojiDrag", picked === "true")
                    }
                }
                SettingsResetChip {
                    anchors.left: emojiDragControl.right
                    anchors.leftMargin: tokens.space(6)
                    anchors.verticalCenter: parent.verticalCenter
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "emojiDrag"
                }
            }

            // ---- DWELL ----
            //
            // The accessibility pair: rest-to-type, off until it is
            // turned on, and how long a rest must hold before the cap
            // types. The bounds are Dwell.js's own window — the module
            // clamps the timer into exactly this range, and the file
            // validates to it, so the stepper cannot offer a value the
            // keyboard would refuse.

            SettingsSection {
                id: dwellSection
                title: UiStrings.tr("settings.section.dwell", popoverRoot.lang)
            }

            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy
                    && settings.inputProfile !== "touch" ? 1 : 0.55

                SettingsRowLabel {
                    id: dwellRowLabel
                    text: UiStrings.tr("settings.row.dwellTyping", popoverRoot.lang)
                }

                // Always clickable when healthy so a user in `auto` mode who
                // tapped the gear can still enable dwell, and a user with a
                // saved override can clear it. Dwell-to-toggle is disabled on
                // this switch itself so a click-free user cannot lock out dwell.
                SettingsSwitch {
                    id: dwellSwitch
                    anchors.verticalCenter: parent.verticalCenter
                    allowDwell: false
                    checked: settings.dwellEnabled
                    Accessible.role: Accessible.CheckBox
                    Accessible.name: dwellRowLabel.text
                    Accessible.checked: settings.dwellEnabled
                    onToggled: settings.setOverride("dwellEnabled",
                        !settings.dwellEnabled)
                }

                SettingsResetChip {
                    anchors {
                        left: dwellSwitch.right
                        verticalCenter: parent.verticalCenter
                    }
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "dwellEnabled"
                    allowDwell: false
                }
            }

            SettingsHint {
                visible: settings.inputProfile === "touch"
                text: UiStrings.tr("settings.hint.dwellTouchDisabled", popoverRoot.lang)
            }

            // The delay means nothing while dwell typing is off (or paused by
            // touch): the row dims and takes no writes.
            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy && settings.dwellEnabled
                    && popoverRoot.dwellPossible ? 1 : 0.55

                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.dwellDelay", popoverRoot.lang)
                }

                SettingsStepper {
                    id: dwellDelayStepper
                    x: popoverRoot.controlColumnX
                    anchors.verticalCenter: parent.verticalCenter
                    value: settings.dwellDelayMs
                    minimum: Dwell.DELAY_MIN_MS
                    maximum: Dwell.DELAY_MAX_MS
                    step: 100
                    writable: settings.dwellEnabled && popoverRoot.dwellPossible
                    onStepped: function (value) {
                        settings.setOverride("dwellDelayMs", value)
                    }
                }

                SettingsResetChip {
                    anchors {
                        left: dwellDelayStepper.right
                        leftMargin: tokens.space(6)
                        verticalCenter: parent.verticalCenter
                    }
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    overrideName: "dwellDelayMs"
                    active: settings.dwellEnabled && popoverRoot.dwellPossible
                }
            }

            SettingsHint {
                text: UiStrings.tr("settings.hint.dwellDelay", popoverRoot.lang)
            }

            // ---- APPEARANCE ----
            //
            // The Look choice heads the fields it governs (decisions §116):
            // "Omarchy theme" hands all eight to the theme and hides the
            // rows; "Custom" shows them. Every control applies through
            // setOverride — immediate, atomic, sparse — except the hex
            // fields' drafts, which wait for their check or Return.

            SettingsSection {
                id: appearanceSection
                title: UiStrings.tr("settings.section.appearance", popoverRoot.lang)
            }

            // The choice writes followTheme exactly as a switch would, and
            // carries no reset: each segment is itself the way back.
            Item {
                width: parent.width
                height: popoverRoot.rowHeight
                opacity: settings.healthy ? 1 : 0.55

                SettingsRowLabel {
                    text: UiStrings.tr("settings.row.look", popoverRoot.lang)
                }

                SettingsChoice {
                    id: lookControl
                    anchors.verticalCenter: parent.verticalCenter
                    options: [
                        { value: "theme",
                          label: UiStrings.tr("settings.look.theme", popoverRoot.lang) },
                        { value: "custom",
                          label: UiStrings.tr("settings.look.custom", popoverRoot.lang) }
                    ]
                    value: settings.followTheme ? "theme" : "custom"
                    onPicked: function (picked) {
                        var follow = picked === "theme"
                        if (follow === settings.followTheme) return
                        // An editor left open would apply a custom colour
                        // onto a look that has just been handed back.
                        if (follow) surfaces.closeCustomEditor()
                        settings.setOverride("followTheme", follow)
                    }
                }
            }

            SettingsHint {
                visible: settings.followTheme
                text: UiStrings.tr("settings.hint.lookTheme", popoverRoot.lang)
            }

            // The user's own look. Hidden while the theme answers: a stored
            // override is dormant then (Config.overrideApplies), and the
            // rows would only show the theme's values back.
            Column {
                id: customRows
                width: parent.width
                spacing: parent.spacing
                visible: !settings.followTheme

                Item {
                    width: parent.width
                    height: popoverRoot.rowHeight
                    opacity: settings.healthy ? 1 : 0.55

                    SettingsRowLabel {
                        text: UiStrings.tr("settings.row.keyRadius", popoverRoot.lang)
                    }

                    SettingsStepper {
                        id: keyRadiusStepper
                        x: popoverRoot.controlColumnX
                        anchors.verticalCenter: parent.verticalCenter
                        value: keyTokens.capCorner
                        minimum: 0
                        maximum: 24
                        onStepped: function (value) {
                            settings.setOverride("capCorner", value)
                        }
                    }

                    SettingsResetChip {
                        anchors {
                            left: keyRadiusStepper.right
                            leftMargin: tokens.space(6)
                            verticalCenter: parent.verticalCenter
                        }
                        tokens: popoverRoot.tokens
                        settings: popoverRoot.settings
                        surfaces: popoverRoot.surfaces
                        overrideName: "capCorner"
                    }
                }

                SettingsHint {
                    text: UiStrings.tr("settings.hint.keyRadius", popoverRoot.lang)
                }

                // The docked card is always square, so the panel radius
                // means nothing while docked: the row dims and takes no
                // writes, like the border colour with the border off.
                Item {
                    width: parent.width
                    height: popoverRoot.rowHeight
                    readonly property bool applies:
                        settings.mode !== ConfigFile.MODE_DOCKED
                    opacity: settings.healthy && applies ? 1 : 0.55

                    SettingsRowLabel {
                        text: UiStrings.tr("settings.row.panelRadius", popoverRoot.lang)
                    }

                    SettingsStepper {
                        id: panelRadiusStepper
                        x: popoverRoot.controlColumnX
                        anchors.verticalCenter: parent.verticalCenter
                        value: keyTokens.panelRadius
                        minimum: 0
                        maximum: 32
                        writable: parent.applies
                        onStepped: function (value) {
                            settings.setOverride("panelRadius", value)
                        }
                    }

                    SettingsResetChip {
                        anchors {
                            left: panelRadiusStepper.right
                            leftMargin: tokens.space(6)
                            verticalCenter: parent.verticalCenter
                        }
                        tokens: popoverRoot.tokens
                        settings: popoverRoot.settings
                        surfaces: popoverRoot.surfaces
                        overrideName: "panelRadius"
                        active: parent.applies
                    }
                }

                // The colour rows: square (opens the custom editor), hex,
                // check while a draft is dirty, reset — each feeding the
                // same panel API.
                SettingsColorRow {
                    id: keyBackgroundRow
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    controlX: popoverRoot.controlColumnX
                    fieldName: "keyBackground"
                    labelText: UiStrings.tr("settings.row.keyBackground", popoverRoot.lang)
                    effectiveColor: settings.effectiveColor("keyBackground")
                    onCustomRequested: popoverRoot.customColourRequested(
                        keyBackgroundRow.fieldName, keyBackgroundRow.labelText)
                }

                SettingsColorRow {
                    id: controlKeyBackgroundRow
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    controlX: popoverRoot.controlColumnX
                    fieldName: "controlKeyBackground"
                    labelText: UiStrings.tr("settings.row.controlKeyBackground", popoverRoot.lang)
                    effectiveColor: settings.effectiveColor("controlKeyBackground")
                    onCustomRequested: popoverRoot.customColourRequested(
                        controlKeyBackgroundRow.fieldName, controlKeyBackgroundRow.labelText)
                }

                SettingsColorRow {
                    id: panelBackgroundRow
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    controlX: popoverRoot.controlColumnX
                    fieldName: "panelBackground"
                    labelText: UiStrings.tr("settings.row.panelBackground", popoverRoot.lang)
                    effectiveColor: settings.effectiveColor("panelBackground")
                    onCustomRequested: popoverRoot.customColourRequested(
                        panelBackgroundRow.fieldName, panelBackgroundRow.labelText)
                }

                SettingsColorRow {
                    id: textColorRow
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    controlX: popoverRoot.controlColumnX
                    fieldName: "textColor"
                    labelText: UiStrings.tr("settings.row.textColor", popoverRoot.lang)
                    effectiveColor: settings.effectiveColor("textColor")
                    onCustomRequested: popoverRoot.customColourRequested(
                        textColorRow.fieldName, textColorRow.labelText)
                }

                SettingsColorRow {
                    id: accentColorRow
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    controlX: popoverRoot.controlColumnX
                    fieldName: "accentColor"
                    labelText: UiStrings.tr("settings.row.accentColor", popoverRoot.lang)
                    effectiveColor: settings.effectiveColor("accentColor")
                    onCustomRequested: popoverRoot.customColourRequested(
                        accentColorRow.fieldName, accentColorRow.labelText)
                }

                // The border: its switch, and only while the border is
                // drawn, its colour beside it.
                SettingsColorRow {
                    id: borderColorRow
                    tokens: popoverRoot.tokens
                    settings: popoverRoot.settings
                    surfaces: popoverRoot.surfaces
                    controlX: popoverRoot.controlColumnX
                    fieldName: "borderColor"
                    labelText: UiStrings.tr("settings.row.borderColor", popoverRoot.lang)
                    effectiveColor: settings.effectiveColor("borderColor")
                    active: keyTokens.borderShown
                    hasSwitch: true
                    switchLabel: UiStrings.tr("settings.row.panelBorder", popoverRoot.lang)
                    switchChecked: keyTokens.borderShown
                    switchOverrideName: "panelBorder"
                    onSwitchToggled: settings.setOverride("panelBorder", !keyTokens.borderShown)
                    onCustomRequested: popoverRoot.customColourRequested(
                        borderColorRow.fieldName, borderColorRow.labelText)
                }

                SettingsHint {
                    text: (surfaces && surfaces.qtClipboardSafe)
                        ? UiStrings.tr("settings.hint.hex", popoverRoot.lang)
                        : UiStrings.tr("settings.hint.hexOldQt", popoverRoot.lang)
                }
            }

            PanelSeparator {
                visible: resetAllRow.visible
                foreground: tokens.foreground
            }

            // Reset-all, the card's footer row: a bordered ghost button
            // — the quietest voice on the card, because it is
            // the one destructive action — with its confirmation inline:
            // first click arms the row, and only the urgent Reset commits.
            // Hidden entirely while the sparse file carries no overrides.
            Item {
                id: resetAllRow
                width: parent.width
                height: popoverRoot.rowHeight
                visible: Object.keys(settings.overrides).length > 0

                Button {
                    anchors {
                        left: parent.left
                        verticalCenter: parent.verticalCenter
                    }
                    visible: !popoverRoot.resetAllArmed
                    enabled: settings.healthy
                    height: popoverRoot.chipSize
                    verticalPadding: 0
                    bordered: true
                    text: UiStrings.tr("settings.resetAll", popoverRoot.lang)
                    foreground: tokens.foreground
                    accent: tokens.accent
                    fontFamily: tokens.fontFamily
                    fontSize: tokens.fontBodySmall
                    Accessible.role: Accessible.Button
                    Accessible.name: text
                    onClicked: popoverRoot.resetAllArmed = true
                }

                Row {
                    anchors {
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                    }
                    spacing: tokens.space(6)
                    visible: popoverRoot.resetAllArmed

                    // No anchors on the Row's children — a positioner owns
                    // their positions — so every child is a uniform 24-high
                    // slot like the ghost button, with the text centred
                    // inside its own.
                    Item {
                        width: confirmPrompt.implicitWidth
                        height: popoverRoot.chipSize

                        Text {
                            id: confirmPrompt
                            anchors.centerIn: parent
                            text: UiStrings.tr("settings.resetAllConfirm", popoverRoot.lang)
                            color: tokens.foreground
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                        }
                    }

                    // The shell's Button has no urgent state; the card's
                    // one destructive action reads as the urgent colour,
                    // the close button's own.
                    Rectangle {
                        width: confirmResetLabel.implicitWidth + tokens.space(8) * 2
                        height: popoverRoot.chipSize
                        radius: tokens.cornerRadius
                        color: tokens.urgent

                        Text {
                            id: confirmResetLabel
                            anchors.centerIn: parent
                            text: UiStrings.tr("settings.reset", popoverRoot.lang)
                            color: tokens.background
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                            font.bold: true
                        }

                        MouseArea {
                            id: confirmResetArea
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            Accessible.role: Accessible.Button
                            Accessible.name: confirmResetLabel.text
                            onClicked: {
                                popoverRoot.resetAllArmed = false
                                settings.clearAll()
                            }
                        }
                    }

                    Button {
                        height: popoverRoot.chipSize
                        verticalPadding: 0
                        bordered: true
                        text: UiStrings.tr("settings.keep", popoverRoot.lang)
                        foreground: tokens.foreground
                        accent: tokens.accent
                        fontFamily: tokens.fontFamily
                        fontSize: tokens.fontBodySmall
                        Accessible.role: Accessible.Button
                        Accessible.name: text
                        onClicked: popoverRoot.resetAllArmed = false
                    }
                }
            }
        }
    }
}
