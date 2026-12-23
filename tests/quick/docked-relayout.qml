import QtQuick
import QtTest
import Quickshell.Io
import "../.."

// The docked relayout nudge under Qt Quick Test, offscreen, over fake
// hyprctl processes: the whole chain in order, one chain at a time with a
// change during it queued, and what is written and journalled when Hyprland
// refuses or answers something unknown. The values are tests/gaps-nudge.qml's.
// Run: qmltestrunner -import tests/quick/stubs \
//        -import tests/quick/docked-relayout-stubs -input tests/quick/docked-relayout.qml
Item {
    id: root

    property var said: []           // "level: text" of every journal line

    Component {
        id: factory
        DockedRelayout {
            journal: ({
                log: function (text) { root.said.push("log: " + text) },
                warn: function (text) { root.said.push("warn: " + text) },
                error: function (text) { root.said.push("error: " + text) }
            })
        }
    }

    TestCase {
        name: "DockedRelayout"

        readonly property string gaps: '{"option": "general:gaps_out", "css": "10 10 10 10"}'
        readonly property string bumped: '{"option": "general:gaps_out", "css": "11 10 10 10"}'
        property var relayout: null

        function init() {
            FakeProcesses.reset()
            root.said = []
            relayout = createTemporaryObject(factory, root)
        }

        function started() {
            return FakeProcesses.all.reduce(function (n, proc) { return n + proc.starts }, 0)
        }

        // The one hyprctl in flight, once it is.
        function flying(word) {
            tryVerify(function () { return current() !== null }, 1000, "no " + word)
            var proc = current()
            verify(proc.line().indexOf(word) >= 0, "in flight: " + proc.line())
            return proc
        }
        function current() {
            var live = FakeProcesses.all.filter(function (proc) { return proc.running })
            verify(live.length <= 1, "one hyprctl at a time")
            return live.length ? live[0] : null
        }

        function read(answer) { flying("getoption -j general:gaps_out").finish(0, answer) }
        function write(value, answer) {
            var proc = flying("hyprctl keyword general:gaps_out")
            compare(proc.line(), "hyprctl keyword general:gaps_out " + value)
            proc.finish(0, answer || "ok")
        }
        function chainOnce() {
            read(gaps)
            write("11 10 10 10")
            read(bumped)
            write("10 10 10 10")
            read(gaps)
        }

        function test_no_strip_nudges_nothing() {
            wait(250)
            compare(started(), 0)
        }

        function test_the_whole_chain_either_way_data() {
            return [{ tag: "the zone arrives", from: false }, { tag: "the zone leaves", from: true }]
        }
        function test_the_whole_chain_either_way(data) {
            if (data.from) {
                relayout.reserved = true
                chainOnce()
            }
            relayout.reserved = !data.from
            verify(relayout.busy)
            compare(current(), null)
            chainOnce()
            verify(!relayout.busy)
            compare(root.said, [])
            wait(250)
            compare(current(), null)
        }

        function test_the_restore_waits_its_beat() {
            relayout.reserved = true
            read(gaps)
            write("11 10 10 10")
            var bumpedAt = Date.now()
            read(bumped)
            compare(current(), null)
            // Coarse timers may fire a few percent early.
            verify(flying("hyprctl keyword").startedAt - bumpedAt >= 50)
            write("10 10 10 10")
            read(gaps)
        }

        function test_changes_during_a_chain_run_once_after_it() {
            relayout.reserved = true
            read(gaps)
            // The +1 window: a read started here would take 11 for the user's.
            relayout.reserved = false
            relayout.reserved = true
            relayout.reserved = false
            verify(relayout.pending)
            write("11 10 10 10")
            read(bumped)
            write("10 10 10 10")
            read(gaps)
            verify(relayout.busy)
            verify(!relayout.pending)
            chainOnce()
            verify(!relayout.busy)
            wait(250)
            compare(started(), 10)
        }

        function test_a_change_before_the_read_joins_the_queue() {
            relayout.reserved = true
            relayout.reserved = false
            chainOnce()
            chainOnce()
            verify(!relayout.busy)
        }

        function test_a_refused_keyword_restores_nothing() {
            // Under a Lua config `keyword` answers an error and changes nothing.
            relayout.reserved = true
            read(gaps)
            write("11 10 10 10", "keyword is not available with the lua parser")
            read(gaps)
            verify(!relayout.busy)
            wait(120)
            compare(started(), 3)
            compare(root.said.length, 1)
            verify(root.said[0].indexOf("log: ") === 0)
        }

        function test_an_unknown_form_writes_nothing_data() {
            return [
                { tag: "unknown form", answer: '{"option": "general:gaps_out", "vec2": [1, 2]}' },
                { tag: "not json", answer: "no such option" },
                { tag: "empty", answer: "" }
            ]
        }
        function test_an_unknown_form_writes_nothing(data) {
            relayout.reserved = true
            read(data.answer)
            verify(!relayout.busy)
            wait(120)
            compare(started(), 1)
            compare(root.said.length, 1)
            verify(root.said[0].indexOf("warn: ") === 0)
            // The next change still asks.
            relayout.reserved = false
            chainOnce()
        }

        function test_a_failed_restore_is_retried_then_named() {
            relayout.reserved = true
            read(gaps)
            write("11 10 10 10")
            read(bumped)
            write("10 10 10 10", "error")
            read(bumped)
            compare(root.said, [])
            write("10 10 10 10", "error")
            read(bumped)
            verify(!relayout.busy)
            compare(root.said.length, 1)
            verify(root.said[0].indexOf("error: ") === 0)
            verify(root.said[0].indexOf("the original was \"10 10 10 10\"") > 0)
            // A failed chain does not hold the next one back.
            relayout.reserved = false
            chainOnce()
            compare(root.said.length, 1)
        }

        function test_refused_restore_spawn_retries_and_unwedges() {
            relayout.reserved = true
            read(gaps)
            write("11 10 10 10")
            read(bumped)
            // First restore spawn is refused: the chain must not wedge busy;
            // it reads back the still-bumped gap, retries restore, and finishes.
            FakeProcesses.refuse = "hyprctl keyword"
            tryVerify(function () { return current() !== null && current().command.join(" ").indexOf("getoption") !== -1 }, 500)
            FakeProcesses.refuse = ""
            read(bumped)
            write("10 10 10 10")
            read(gaps)
            verify(!relayout.busy)
        }

        function test_hung_process_times_out_and_unwedges() {
            relayout.processTimeoutMs = 80
            relayout.killGraceMs = 60
            relayout.reserved = true
            // Read starts and never answers; timeout stops it and clears busy.
            flying("getoption")
            tryCompare(relayout, "busy", false, 500)
        }

        function test_sigterm_ignored_escalates_to_sigkill_and_unwedges() {
            relayout.processTimeoutMs = 60
            relayout.killGraceMs = 60
            relayout.reserved = true
            read(gaps)
            write("11 10 10 10")
            read(bumped)
            // Restore write ignores SIGTERM and delivers its SIGKILL exit
            // asynchronously: procTimeout -> SIGTERM -> killGraceMs -> SIGKILL
            // -> chain waits for exit so the retiring writer cannot collide
            // with the restore retry -> readback sees bumped -> retries -> done.
            var stuck = flying("hyprctl keyword")
            stuck.ignoreTerm = true
            stuck.deferKillExit = true
            tryVerify(function () { return stuck.signals.indexOf(9) !== -1 }, 600)
            wait(100)
            verify(stuck.running)
            verify(relayout.busy)
            compare(current(), stuck)
            stuck.finish(137, "", 1)
            read(bumped)
            write("10 10 10 10")
            read(gaps)
            verify(!relayout.busy)
        }
    }
}
