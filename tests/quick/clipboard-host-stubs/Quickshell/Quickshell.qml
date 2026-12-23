pragma Singleton
import QtQuick

QtObject {
    property var detached: []       // every execDetached command
    function execDetached(command) { detached = detached.concat([command.join(" ")]) }
}
