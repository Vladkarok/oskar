pragma Singleton
import QtQuick
import qs.Commons as Commons

// The shell's shipped fill weights (Omarchy's Style.qml defaults): the
// contrast of every mixed key fill depends on them.
QtObject {
    property real normalFillAlpha: 0.04
    property real hoverFillAlpha: 0.08
    property real pressedFillAlpha: 0.22
    property color selectedAccentFill: Commons.Util.alpha(Commons.Color.accent, 0.18)
    property int cornerRadius: 4
    property int normalBorderWidth: 1
    property int focusBorderWidth: 1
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
