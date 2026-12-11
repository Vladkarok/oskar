import QtQuick
import qs.Commons
import "InputProfile.js" as InputProfile

// Compact mouse-only confirm chip beside a hex field: a borderless accent
// check, the one control on a colour row that commits a draft.
Rectangle {
    id: chip

    property var tokens
    property SettingsSurfaces surfaces: null
    property string accessName: "Confirm colour"
    // Optional button label (e.g. "Apply" in SettingsColorEditor). Empty keeps
    // the compact square check used beside hex fields in SettingsColorRow.
    property string labelText: ""
    signal confirmed()

    readonly property bool touchMode: !!(surfaces && surfaces.inputAfford
        && surfaces.inputAfford.minChromeTargetPx > 0)
    readonly property real baseHeight: labelText !== ""
        ? tokens.space(28) : tokens.space(24)
    width: labelText !== ""
        ? chipLabel.implicitWidth + tokens.space(18)
        : InputProfile.touchTarget(baseHeight, touchMode ? tokens.space(34) : 0)
    height: InputProfile.touchTarget(baseHeight,
        touchMode ? tokens.space(34) : 0)
    radius: tokens.cornerRadius
    color: labelText !== ""
        ? (!enabled ? Util.alpha(tokens.foreground, tokens.normalFillAlpha)
            : chipArea.pressed ? Util.alpha(tokens.accent, 0.85)
            : chipArea.containsMouse ? Util.alpha(tokens.accent, 0.92)
            : tokens.accent)
        : (chipArea.pressed ? tokens.accent
            : chipArea.containsMouse ? Util.alpha(tokens.accent, 0.32)
            : Util.alpha(tokens.accent, 0.16))
    border.color: labelText !== "" && !enabled
        ? Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
        : tokens.accent
    border.width: Math.max(1, tokens.normalBorderWidth)
    opacity: enabled ? 1 : 0.45

    Text {
        id: chipLabel
        anchors.centerIn: parent
        text: chip.labelText !== "" ? "\u2713 " + chip.labelText : "\u2713"
        color: chip.labelText !== ""
            ? (chip.enabled ? tokens.lockedInk : tokens.muted)
            : (chipArea.pressed ? tokens.lockedInk : tokens.accent)
        font.family: tokens.fontFamily
        font.pixelSize: tokens.fontBodySmall
        font.bold: true
    }

    MouseArea {
        id: chipArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        enabled: chip.enabled
        preventStealing: true
        Accessible.role: Accessible.Button
        Accessible.name: chip.accessName
        onClicked: chip.confirmed()
    }
    HoverTooltip {
        text: chip.accessName
        hovered: surfaces && surfaces.inputAfford
            ? chipArea.containsMouse && surfaces.inputAfford.tooltipHoverShows
            : chipArea.containsMouse
    }
}
