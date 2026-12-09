import QtQuick
import "ChordAcks.js" as ChordAcks
import "PasteChords.js" as Logic

Item {
    id: root

    // Thin QML timer adapter over `PasteChords.js`: owns only the 35 ms Wine
    // pace timer and the 12 s helper-silence guard, and executes the actions
    // returned by `PasteChords.js` after committing `pasteFlow`.

    // ---- IN from the keyboard ----
    property var chordAcks: null
    property var setChordAcks: null
    property var sendChoked: null
    property var applyEvent: null
    property bool inputReady: false
    property var modifierState: null
    property int chordGuardMs: 12000
    property var abandonLink: null

    // ---- OUT to the keyboard & panel ----
    property var pasteFlow: Logic.initial()
    readonly property bool pastePacing: Logic.isPacing(pasteFlow)

    function runActions(actions) {
        for (var i = 0; i < actions.length; i++) {
            var a = actions[i]
            if (a.op === "chordStart") {
                root.setChordAcks(ChordAcks.chordStart(root.chordAcks))
            } else if (a.op === "armPace") {
                pastePacedTick.restart()
            } else if (a.op === "stopPace") {
                pastePacedTick.stop()
            } else if (a.op === "sendPaceLine") {
                var wrote = root.sendChoked(a.line)
                step(Logic.paceLineResult(root.pasteFlow, wrote))
            } else if (a.op === "sendChoked") {
                root.sendChoked(a.line)
            } else if (a.op === "releaseAll") {
                root.applyEvent({ type: "releaseAll" })
            } else if (a.op === "armChord") {
                if (a.done)
                    root.setChordAcks(ChordAcks.chordArmed(root.chordAcks, a.done))
            } else if (a.op === "settleChord") {
                root.setChordAcks(ChordAcks.chordSettled(root.chordAcks))
            } else if (a.op === "armGuard") {
                chordAckGuard.restart()
            } else if (a.op === "stopGuard") {
                chordAckGuard.stop()
            } else if (a.op === "report") {
                if (a.done) a.done(a.success)
            }
        }
    }

    function step(outcome) {
        if (outcome.state !== undefined)
            root.pasteFlow = outcome.state
        runActions(outcome.actions || [])
        return outcome
    }

    Timer {
        id: pastePacedTick
        interval: 35
        repeat: false
        onTriggered: () => root.step(Logic.paceTick(
            root.pasteFlow, root.inputReady, root.modifierState))
    }

    Timer {
        id: chordAckGuard
        // Measures the helper's silence rather than chord age (restarted on
        // every reply ahead of the chord via `chordLaneAdvanced`), longer than
        // SHARE_BOUND + PUT_BACK_BOUND (11 s).
        interval: root.chordGuardMs
        repeat: false
        onTriggered: () => root.chordAckGuardExpired()
    }

    function settleChordThroughHelper(done) {
        step(Logic.armAwaiting(root.pasteFlow, done))
    }

    function chordAckCompleted(done, success) {
        step(Logic.ackCompleted(root.pasteFlow, done, success))
    }

    function chordLaneAdvanced() {
        runActions(Logic.laneAdvanced(!!(root.chordAcks && root.chordAcks.chordDone)).actions)
    }

    function chordAckGuardExpired() {
        if (!root.chordAcks || !root.chordAcks.chordDone) return
        if (root.abandonLink) root.abandonLink()
        if (root.chordAcks.chordDone) root.chordAckTimedOut()
    }

    function chordAckTimedOut() {
        var done = root.chordAcks.chordDone
        step(Logic.ackTimedOut(root.pasteFlow, done))
    }

    function abortPacedPaste() {
        step(Logic.abortPaced(root.pasteFlow))
    }

    function pasteCurrent(wmClass, completed) {
        var begun = step(Logic.begin(root.pasteFlow, wmClass, completed))
        if (begun.refused) return false
        console.log("[oskar] paste chord for",
            begun.cls === "" ? "(unknown class)" : begun.cls,
            "->", (begun.chord.ctrl ? "Ctrl+" : "")
            + (begun.chord.shift ? "Shift+" : "") + begun.chord.position)
        if (begun.wine) {
            var lines = []
            root.applyEvent(begun.event, function (line) { lines.push(line) })
            return step(Logic.commitPaced(
                root.pasteFlow, lines, root.modifierState, begun.done)).accepted
        }
        var sent = 0
        var wrote = true
        root.applyEvent(begun.event, function (line) {
            sent++
            if (!root.sendChoked(line)) wrote = false
        })
        return step(Logic.commitImmediate(
            root.pasteFlow, sent, wrote, begun.done)).accepted
    }
}
