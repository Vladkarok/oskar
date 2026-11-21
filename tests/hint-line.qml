// The hint line's state table: which one line the header says, whether it
// draws in the accent colour, and which chip it carries. The transient
// click answers overlay the helper lifecycle and the save-failure notice
// and carry the standing chip through; the starting notice waits out its
// hold. Every refusal is visible (decisions §107). Run with
// tools/run-tests.sh — no compositor, no display.
import QtQml
import "../HintLine.js" as HintLine
import "../UiStrings.js" as UiStrings
import "harness.js" as T

QtObject {
    // A quiet panel: the helper is ready and nothing is standing.
    function facts(over) {
        var f = {
            kind: "ready",
            saveFailed: false,
            startingElapsedMs: 0,
            pickRefused: false,
            refusedText: "",
            clipboardGone: false
        }
        for (var k in over) f[k] = over[k]
        return f
    }

    function line(over) {
        return HintLine.state(facts(over))
    }

    Component.onCompleted: {
        T.test("a ready helper with nothing standing says nothing", function () {
            T.deepEqual(line({}), { id: "", text: "", accent: false })
            T.equal(line({}).action, undefined)
        })

        T.test("each lifecycle kind names itself with its chip", function () {
            T.deepEqual(line({ kind: "incompatible" }),
                { id: "hint.needsUpdate", text: "", accent: true, action: "update" })
            T.deepEqual(line({ kind: "missing" }),
                { id: "hint.notInstalled", text: "", accent: true, action: "install" })
            T.deepEqual(line({ kind: "stopped" }),
                { id: "hint.notRunning", text: "", accent: true, action: "retry" })
            T.deepEqual(line({ kind: "unavailable" }),
                { id: "hint.keymapUnavailable", text: "", accent: true })
            T.equal(line({ kind: "unavailable" }).action, undefined)
        })

        T.test("a failed save stands under the lifecycle kinds that block typing", function () {
            var kinds = ["incompatible", "missing", "stopped", "unavailable"]
            for (var i = 0; i < kinds.length; i++)
                T.equal(line({ kind: kinds[i], saveFailed: true }).id,
                    line({ kind: kinds[i] }).id, kinds[i])
            T.deepEqual(line({ saveFailed: true }),
                { id: "hint.saveFailed", text: "", accent: true })
            T.equal(line({ saveFailed: true }).action, undefined)
        })

        T.test("a failed save outranks the starting notice", function () {
            T.equal(line({ kind: "starting", startingElapsedMs: 400,
                saveFailed: true }).id, "hint.saveFailed")
        })

        T.test("the starting notice waits out its hold, then draws muted", function () {
            T.equal(HintLine.STARTING_HOLD_MS, 400)
            T.deepEqual(line({ kind: "starting" }), { id: "", text: "", accent: false })
            T.deepEqual(line({ kind: "starting", startingElapsedMs: 399 }),
                { id: "", text: "", accent: false })
            T.deepEqual(line({ kind: "starting", startingElapsedMs: 400 }),
                { id: "hint.starting", text: "", accent: false })
            T.equal(line({ kind: "starting", startingElapsedMs: 400 }).action, undefined)
        })

        T.test("the starting hold belongs to the starting kind only", function () {
            T.equal(HintLine.startingNoticeDue("starting", 0), false)
            T.equal(HintLine.startingNoticeDue("starting", 400), true)
            T.equal(HintLine.startingNoticeDue("ready", 400), false)
            T.equal(HintLine.startingNoticeDue("stopped", 400), false)
            // A held time left over from a starting state names nothing once
            // the kind has moved on.
            T.deepEqual(line({ kind: "ready", startingElapsedMs: 400 }),
                { id: "", text: "", accent: false })
        })

        T.test("the transients rank pick refusal, then a flash, then the clipboard", function () {
            T.deepEqual(line({ pickRefused: true, refusedText: "busy", clipboardGone: true }),
                { id: "hint.pickRefused", text: "", accent: true })
            T.deepEqual(line({ refusedText: "busy", clipboardGone: true }),
                { id: "", text: "busy", accent: true })
            T.deepEqual(line({ clipboardGone: true }),
                { id: "hint.clipboardGone", text: "", accent: true })
        })

        T.test("every transient overlays every base and carries its chip", function () {
            var bases = [
                { kind: "incompatible" }, { kind: "missing" }, { kind: "stopped" },
                { kind: "unavailable" }, { saveFailed: true },
                { kind: "starting", startingElapsedMs: 400 }, { kind: "starting" }, {}
            ]
            var transients = [
                [{ pickRefused: true }, "hint.pickRefused", ""],
                [{ refusedText: "busy" }, "", "busy"],
                [{ clipboardGone: true }, "hint.clipboardGone", ""]
            ]
            for (var b = 0; b < bases.length; b++) {
                var base = HintLine.state(facts(bases[b]))
                for (var t = 0; t < transients.length; t++) {
                    var over = facts(bases[b])
                    for (var k in transients[t][0]) over[k] = transients[t][0][k]
                    var got = HintLine.state(over)
                    var where = JSON.stringify(bases[b]) + " + " + JSON.stringify(transients[t][0])
                    T.equal(got.id, transients[t][1], where + " id")
                    T.equal(got.text, transients[t][2], where + " text")
                    T.equal(got.accent, true, where + " accent")
                    T.equal(got.action, base.action, where + " action")
                }
            }
        })

        T.test("every id the table can name resolves in every language", function () {
            var kinds = ["incompatible", "missing", "stopped", "unavailable",
                "starting", "ready"]
            var named = {}
            for (var i = 0; i < kinds.length; i++) {
                var flags = [false, true]
                for (var a = 0; a < 2; a++) for (var b = 0; b < 2; b++)
                for (var c = 0; c < 2; c++) for (var d = 0; d < 2; d++) {
                    var got = line({ kind: kinds[i], saveFailed: flags[a],
                        pickRefused: flags[b], clipboardGone: flags[c],
                        startingElapsedMs: flags[d] ? 400 : 0 })
                    if (got.id !== "") named[got.id] = true
                }
            }
            var ids = Object.keys(named).sort()
            T.deepEqual(ids, HintLine.IDS.slice().sort())
            for (var n = 0; n < ids.length; n++)
                for (var l = 0; l < UiStrings.LANGUAGES.length; l++) {
                    var text = UiStrings.tr(ids[n], UiStrings.LANGUAGES[l])
                    if (typeof text !== "string" || text === "")
                        T.fail(ids[n] + "/" + UiStrings.LANGUAGES[l] + " is empty")
                }
        })

        Qt.exit(T.report("hint line"))
    }
}
