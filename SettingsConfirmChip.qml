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
    signal confirmed()

    readonly property bool touchMode: !!(surfaces && surfaces.inputAfford
        && surfaces.inputAfford.minChromeTargetPx > 0)
    width: InputProfile.touchTarget(tokens.space(24),
        touchMode ? tokens.space(34) : 0)
    height: width
    radius: tokens.cornerRadius
    color: chipArea.pressed ? tokens.accent
        : chipArea.containsMouse ? Util.alpha(tokens.accent, 0.32)
        : Util.alpha(tokens.accent, 0.16)
    border.color: tokens.accent
    border.width: Math.max(1, tokens.normalBorderWidth)
    opacity: enabled ? 1 : 0.45

    Text {
        anchors.centerIn: parent
        text: "\u2713"
        color: chipArea.pressed ? tokens.lockedInk : tokens.accent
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
