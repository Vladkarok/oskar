pragma Singleton
import QtQuick

// Fixed numbers for the shell's metrics; no test judges the drawing.
QtObject {
    property color selectedAccentFill: "#330000ff"
    property int cornerRadius: 4
    property int normalBorderWidth: 1
    property int focusBorderWidth: 2
    property real normalFillAlpha: 0.1
    property real hoverFillAlpha: 0.2
    property real pressedFillAlpha: 0.3
    property QtObject font: QtObject {
        property string family: "sans"
        property int body: 14
        property int bodySmall: 11
    }
    property QtObject spacing: QtObject {
        property int sm: 4
        property int md: 6
        property int lg: 10
        property int popupPadding: 8
        property real scale: 1
    }
    function space(px) { return px }
}
