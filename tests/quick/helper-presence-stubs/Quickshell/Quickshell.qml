pragma Singleton
import QtQuick

QtObject {
    property var detached: []       // every execDetached command
    function env(name) { return name === "HOME" ? "/home/o'k" : "" }
    function execDetached(command) { detached = detached.concat([command.join(" ")]) }
}
