import QtQuick

// Never runs anything.
QtObject {
    property var command
    property bool running
    signal exited(int code, int status)
}
