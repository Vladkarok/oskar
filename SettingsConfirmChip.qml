import QtQuick
import qs.Commons

// Compact mouse-only confirm chip beside a hex field: a borderless accent
// check, the one control on a colour row that commits a draft.
Rectangle {
    id: chip

    property var tokens
    property SettingsSurfaces surfaces: null
    property string accessName: "Confirm colour"
    signal confirmed()

    width: tokens.space(24)
    height: tokens.space(24)
    radius: tokens.cornerRadius
    color: chipArea.pressed ? tokens.accent
        : chipArea.containsMouse ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
        : "transparent"
    opacity: enabled ? 1 : 0.55

    Text {
        anchors.centerIn: parent
        text: "\u2713"
        color: chipArea.pressed ? tokens.background : tokens.accent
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
