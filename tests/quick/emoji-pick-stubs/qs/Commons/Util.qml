pragma Singleton
import QtQuick

// The one shell helper the emoji page draws with, outside the shell.
QtObject {
    function alpha(c, a) {
        var q = Qt.color(c)
        return Qt.rgba(q.r, q.g, q.b, a)
    }
}
