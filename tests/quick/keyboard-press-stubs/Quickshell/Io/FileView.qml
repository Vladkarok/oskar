import QtQuick

// Reads and writes nothing: neither `loaded` nor `loadFailed` ever arrives.
QtObject {
    property string path
    property bool preload
    property bool blockLoading
    property bool watchChanges
    property bool printErrors
    signal loaded()
    signal loadFailed(var error)
    function text() { return "" }
}
