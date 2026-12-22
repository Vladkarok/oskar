pragma Singleton
import QtQuick

QtObject {
    property color foreground: "white"
    property color background: "black"
    property color accent: "blue"
    property color urgent: "red"
    property color muted: "gray"
    property QtObject popups: QtObject {
        property color background: "black"
    }
}
