// PasteChords.js (lifecycle, Wine pacer, lock-drift assumptions, compensating
// releases, immediate dispatch) + PasteChords.qml silence guard. Run with
// tools/run-tests.sh — offscreen, no compositor, no socket.
import QtQml
import "../ChordAcks.js" as ChordAcks
import "../ModifierReducer.js" as Modifiers
import "../PasteChords.js" as PasteChords
import "harness.js" as T

QtObject {
    id: suite

    property var chords: null
    property var verdicts: []
    property int abandoned: 0
    property var steps: []

    function makeChords(guardMs, withAbandon) {
        var component = Qt.createComponent("../PasteChords.qml")
        if (component.status !== Component.Ready) {
            T.fail("PasteChords did not load: " + component.errorString())
            return null
        }
        var made = component.createObject(null, { chordGuardMs: guardMs })
        if (!made) {
            T.fail("PasteChords did not instantiate")
            return null
        }
        made.chordAcks = ChordAcks.initial()
        made.setChordAcks = function (state) { made.chordAcks = state }
        made.sendChoked = function (line) {
            made.chordAcks = ChordAcks.sent(made.chordAcks, line)
            return true
        }
        if (withAbandon)
            made.abandonLink = function () {
                suite.abandoned += 1
                if (made.chordAcks.chordDone) made.chordAckTimedOut()
                made.chordAcks = ChordAcks.connectionLost(made.chordAcks)
            }
        return made
    }

    function armBehindShare(made) {
        made.sendChoked("share\t/run/user/1000/oskar/keymap.xkb")
        made.setChordAcks(ChordAcks.chordStart(made.chordAcks))
        made.sendChoked("down LCTL")
        made.sendChoked("down AB04")
        made.sendChoked("up AB04")
        made.sendChoked("up LCTL")
        made.settleChordThroughHelper(function (ok) { suite.verdicts.push(ok) })
    }

    function runPureTests() {
        T.test("one paste at a time: busy gate refuses without disturbing active phase", function () {
            var s = PasteChords.initial()
            T.equal(s.phase, "idle")
            T.equal(PasteChords.isPacing(s), false)

            var b1 = PasteChords.begin(s, "kitty", function () {})
            T.equal(b1.refused, false)
            T.equal(b1.state.phase, "dispatching")
            T.equal(b1.wine, false)
            T.deepEqual(b1.actions, [{ op: "chordStart" }])

            var refusedCalls = []
            var b2 = PasteChords.begin(b1.state, "kitty", function (ok) { refusedCalls.push(ok) })
            T.equal(b2.refused, true)
            T.equal(b2.state.phase, "dispatching")
            T.equal(b2.actions.length, 1)
            T.equal(b2.actions[0].op, "report")
            T.equal(b2.actions[0].success, false)
        })

        T.test("immediate dispatch: commits to awaiting or fails cleanly on empty/write-err", function () {
            var done = function () {}
            var b = PasteChords.begin(PasteChords.initial(), "kitty", done)
            var empty = PasteChords.commitImmediate(b.state, 0, true, done)
            T.equal(empty.accepted, false)
            T.equal(empty.state.phase, "idle")
            T.equal(empty.actions[0].success, false)

            var badWrite = PasteChords.commitImmediate(b.state, 2, false, done)
            T.equal(badWrite.accepted, false)
            T.equal(badWrite.state.phase, "idle")

            var ok = PasteChords.commitImmediate(b.state, 4, true, done)
            T.equal(ok.accepted, true)
            T.equal(ok.state.phase, "awaiting")
            T.deepEqual(ok.actions.map(function (a) { return a.op }), ["armChord", "armGuard"])

            var settled = PasteChords.ackCompleted(ok.state, done, true)
            T.equal(settled.state.phase, "idle")
            T.deepEqual(settled.actions.map(function (a) { return a.op }), ["stopGuard", "report"])
            T.equal(settled.actions[1].success, true)
        })

        T.test("Wine pacer: steps through every line then transitions to awaiting", function () {
            var mods = Modifiers.initialState()
            var done = function () {}
            var b = PasteChords.begin(PasteChords.initial(), "steam_app_12345", done)
            T.equal(b.wine, true)
            var lines = ["down LCTL", "down AB04", "up AB04", "up LCTL"]
            var s = PasteChords.commitPaced(b.state, lines, mods, done)
            T.equal(s.accepted, true)
            T.equal(s.state.phase, "paced")
            T.equal(PasteChords.isPacing(s.state), true)
            T.deepEqual(s.actions, [{ op: "armPace" }])

            var cur = s.state
            for (var i = 0; i < lines.length; i++) {
                var tick = PasteChords.paceTick(cur, true, mods)
                T.deepEqual(tick.actions, [{ op: "sendPaceLine", line: lines[i] }])
                var res = PasteChords.paceLineResult(tick.state, true)
                cur = res.state
                if (i < lines.length - 1) {
                    T.equal(cur.phase, "paced")
                    T.equal(cur.sent, i + 1)
                    T.deepEqual(res.actions, [{ op: "armPace" }])
                } else {
                    T.equal(cur.phase, "awaiting")
                    T.deepEqual(res.actions.map(function (a) { return a.op }), ["armChord", "armGuard"])
                }
            }
        })

        T.test("Wine pacer: lock drift, pending key, or inputReady loss aborts with compensations", function () {
            var mods = Modifiers.initialState()
            var done = function () {}
            var lines = ["down LCTL", "down AB04", "up AB04", "up LCTL"]
            var b = PasteChords.begin(PasteChords.initial(), "wine", done)
            var cur = PasteChords.commitPaced(b.state, lines, mods, done).state
            // Send first two lines (LCTL down, AB04 down).
            cur = PasteChords.paceLineResult(PasteChords.paceTick(cur, true, mods).state, true).state
            cur = PasteChords.paceLineResult(PasteChords.paceTick(cur, true, mods).state, true).state
            T.equal(cur.sent, 2)

            // Input readiness drops: aborts and compensates in reverse order.
            var dropped = PasteChords.paceTick(cur, false, mods)
            T.equal(dropped.state.phase, "idle")
            T.deepEqual(
                dropped.actions.filter(function (a) { return a.op === "sendChoked" })
                    .map(function (a) { return a.line }),
                ["up AB04", "up LCTL"]
            )
            T.equal(dropped.actions.some(function (a) { return a.op === "releaseAll" }), true)
            T.equal(dropped.actions[dropped.actions.length - 1].success, false)

            // Lock drift: Shift became locked mid-pace.
            var driftedMods = Modifiers.initialState()
            driftedMods.shift = "locked"
            var drifted = PasteChords.paceTick(cur, true, driftedMods)
            T.equal(drifted.state.phase, "idle")
            T.deepEqual(
                drifted.actions.filter(function (a) { return a.op === "sendChoked" })
                    .map(function (a) { return a.line }),
                ["up AB04", "up LCTL"]
            )

            // Pending key press interleaved mid-pace.
            var pendingMods = Modifiers.initialState()
            pendingMods.pending = { key: "AD01" }
            var pendingAbort = PasteChords.paceTick(cur, true, pendingMods)
            T.equal(pendingAbort.state.phase, "idle")
            T.equal(pendingAbort.actions.some(function (a) { return a.op === "releaseAll" }), true)
        })

        T.test("Wine pacer: failed socket write compensates ONLY previously sent prefix", function () {
            var mods = Modifiers.initialState()
            var done = function () {}
            var lines = ["down LCTL", "down AB04", "up AB04", "up LCTL"]
            var b = PasteChords.begin(PasteChords.initial(), "wine", done)
            var cur = PasteChords.commitPaced(b.state, lines, mods, done).state
            // Line 0 ("down LCTL") wrote; line 1 ("down AB04") fails to write.
            cur = PasteChords.paceLineResult(PasteChords.paceTick(cur, true, mods).state, true).state
            var failed = PasteChords.paceLineResult(PasteChords.paceTick(cur, true, mods).state, false)
            T.equal(failed.state.phase, "idle")
            T.deepEqual(
                failed.actions.filter(function (a) { return a.op === "sendChoked" })
                    .map(function (a) { return a.line }),
                ["up LCTL"]
            )
        })

        T.test("compensations: nothing owed when everything or nothing was sent", function () {
            var wine = ["down LCTL", "down AB04", "up AB04", "up LCTL"]
            T.deepEqual(PasteChords.compensatingReleases(wine, wine.length), [])
            T.deepEqual(PasteChords.compensatingReleases(wine, 0), [])
            T.deepEqual(PasteChords.compensatingReleases(wine, 3), ["up LCTL"])
        })

        T.test("compensations lift an interrupted chord in reverse press order", function () {
            var wine = ["down LCTL", "down AB04", "up AB04", "up LCTL"]
            T.deepEqual(PasteChords.compensatingReleases(wine, 2), ["up AB04", "up LCTL"])
            T.deepEqual(PasteChords.compensatingReleases(wine, 1), ["up LCTL"])
        })

        T.test("compensations never re-press a lock lift the abort will converge", function () {
            var lifted = ["up LFSH", "down LCTL", "down AB04", "up AB04", "up LCTL", "down LFSH"]
            T.deepEqual(PasteChords.compensatingReleases(lifted, 2), ["up LCTL"])
            T.deepEqual(PasteChords.compensatingReleases(lifted, 1), [])
            T.deepEqual(PasteChords.compensatingReleases(lifted, 0), [])
            T.deepEqual(PasteChords.compensatingReleases(lifted, lifted.length), [])
        })
    }

    property int stepIndex: 0
    property double startedAt: 0
    property Timer ticker: Timer {
        interval: 20
        repeat: true
        onTriggered: suite.tick()
    }

    function tick() {
        var now = Date.now() - startedAt
        while (stepIndex < steps.length && steps[stepIndex].at <= now) {
            var step = steps[stepIndex]
            stepIndex += 1
            T.test(step.name, step.run)
        }
        if (stepIndex >= steps.length) {
            ticker.stop()
            Qt.exit(T.report("paste chords"))
        }
    }

    Component.onCompleted: {
        runPureTests()
        try {
            chords = makeChords(400, true)
            if (chords) armBehindShare(chords)
        } catch (error) {
            T.fail("the guard's wiring is missing: " + error)
            chords = null
        }
        if (!chords) {
            Qt.exit(T.report("paste chords"))
            return
        }
        steps = [
            { at: 250, name: "a reply ahead of the chord is progress", run: function () {
                var popped = ChordAcks.replyReceived(chords.chordAcks, "ok")
                chords.chordAcks = popped.state
                T.equal(popped.progress, true, "a pop ahead of the final line is progress")
                chords.chordLaneAdvanced()
            } },
            { at: 550, name: "the guard measures silence, not the chord's age", run: function () {
                T.deepEqual(suite.verdicts, [])
                T.equal(suite.abandoned, 0, "the link stands while the helper progresses")
            } },
            { at: 1000, name: "a silent lane tears the link down before reporting", run: function () {
                T.equal(suite.abandoned, 1, "the expiry abandons the link")
                T.deepEqual(suite.verdicts, [false], "and the chord reports cancelled once")
                T.equal(chords.chordAcks.chordDone, null)
                T.equal(chords.pasteFlow.phase, "idle")
            } }
        ]
        startedAt = Date.now()
        ticker.start()
    }
}
