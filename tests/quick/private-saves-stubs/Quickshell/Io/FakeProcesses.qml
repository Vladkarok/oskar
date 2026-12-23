pragma Singleton
import QtQuick

// Every fake Process alive in the test, found by a word of its command.
QtObject {
    property var all: []
    property int lastPid: 0
    // A word of the command whose next starts are refused on the spot.
    property string refuse: ""
    // A word of the command whose starts never report started.
    property string stillborn: ""

    function reset() {
        all = []
        refuse = ""
        stillborn = ""
    }

    function named(word) {
        for (var i = 0; i < all.length; i++)
            if (all[i].line().indexOf(word) >= 0) return all[i]
        return null
    }
}
