pragma Singleton
import QtQuick

// The palette the suite repaints for each row. The panel surface follows the
// background until a row says otherwise, as the shell's own popups do.
QtObject {
    id: root
    property color foreground: "#a9b1d6"
    property color background: "#1a1b26"
    property color accent: "#7aa2f7"
    property color urgent: "#f7768e"
    property color muted: "#444b6a"
    property QtObject popups: QtObject {
        property color background: root.background
    }
}
