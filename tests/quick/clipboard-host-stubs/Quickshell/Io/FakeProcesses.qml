pragma Singleton
import QtQuick

// Every fake Process alive in the test, found by a word of its command.
QtObject {
    property var all: []
    property int lastPid: 0

    function reset() { all = [] }

    function named(word) {
        for (var i = 0; i < all.length; i++)
            if (all[i].line().indexOf(word) >= 0) return all[i]
        return null
    }

    // Several readers share one script: the one of them that is running.
    function live(command) {
        for (var i = 0; i < all.length; i++)
            if (all[i].running && all[i].line().indexOf(command) >= 0) return all[i]
        return null
    }
}
