import QtQuick

// A socket that is connected from the start, with FakeHelper at its far end.
QtObject {
    id: socket
    property string path
    property bool connected
    property QtObject parser
    signal connectionStateChanged()
    signal error(var error)
    onConnectedChanged: connectionStateChanged()
    function write(text) { FakeHelper.write(text) }
    function flush() {}
    Component.onCompleted: {
        FakeHelper.socket = socket
        connectionStateChanged()
    }
}
