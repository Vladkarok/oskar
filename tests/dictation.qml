// Dictation availability detection and toggle state machine (decisions §123).
// Run with tools/run-tests.sh — no compositor, no display.
import QtQml
import "../Dictation.js" as Dictation
import "harness.js" as T

QtObject {
    Component.onCompleted: {
        T.test("parseBackend accepts Omarchy's backend grammar and rejects junk", function () {
            T.equal(Dictation.parseBackend("superwhisper\n"), "superwhisper")
            T.equal(Dictation.parseBackend("  voxtype  \r\nignored second line"), "voxtype")
            T.equal(Dictation.parseBackend("hex"), "hex")
            T.equal(Dictation.parseBackend("whisper-cpp2"), "whisper-cpp2")

            var bad = ["", "   \n", null, undefined, 42, "-leading", "Upper",
                "foo bar", "foo;rm -rf /", "../etc/passwd", "a/b", "super_whisper"]
            for (var i = 0; i < bad.length; i++) {
                T.equal(Dictation.parseBackend(bad[i]), "", "rejected: " + String(bad[i]))
            }
        })

        T.test("configPath follows XDG_CONFIG_HOME or HOME/.config and ignores relative XDG", function () {
            T.equal(Dictation.configPath("/tmp/xdg", "/home/u"),
                "/tmp/xdg/omarchy/defaults/dictation")
            T.equal(Dictation.configPath("/tmp/xdg/", "/home/u"),
                "/tmp/xdg/omarchy/defaults/dictation")
            T.equal(Dictation.configPath("", "/home/u"),
                "/home/u/.config/omarchy/defaults/dictation")
            T.equal(Dictation.configPath("relative/xdg", "/home/u/"),
                "/home/u/.config/omarchy/defaults/dictation")
            T.equal(Dictation.configPath("", ""), "")
            T.equal(Dictation.configPath("rel", "rel"), "")
        })

        T.test("probeCommand passes validated backend as positional $1, never interpolated", function () {
            var cmd = Dictation.probeCommand("voxtype\n")
            T.equal(cmd.length, 5)
            T.equal(cmd[0], "sh")
            T.equal(cmd[1], "-c")
            T.equal(cmd[3], "--")
            T.equal(cmd[4], "voxtype")
            T.equal(cmd[2].indexOf("voxtype"), -1)
            T.equal(Dictation.probeCommand("bad;cmd"), null)
            T.equal(Dictation.probeCommand(""), null)
        })

        T.test("no probe runs before the panel has painted (opened)", function () {
            var r = Dictation.step(Dictation.initial(), { type: "configLoaded", text: "superwhisper\n" })
            T.equal(r.state.backend, "superwhisper")
            T.equal(r.state.available, false)
            T.equal(r.state.probing, false)
            T.deepEqual(r.actions, [])

            r = Dictation.step(r.state, { type: "opened" })
            T.equal(r.state.ready, true)
            T.equal(r.state.probing, true)
            T.equal(r.actions.length, 1)
            T.equal(r.actions[0].op, "startProbe")
            T.equal(r.actions[0].command[4], "superwhisper")
        })

        T.test("probe success enables toggle; steady-state config re-read spawns nothing", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "voxtype" })
            var seq = r.actions[0].seq
            r = Dictation.step(r.state, { type: "probeExited", seq: seq, exitCode: 0 })
            T.equal(r.state.available, true)
            T.equal(r.state.probing, false)

            // Same backend re-read on next open: zero extra probes.
            var reread = Dictation.step(r.state, { type: "configLoaded", text: "voxtype\n" })
            T.deepEqual(reread.actions, [])
            T.equal(reread.state.available, true)
            var reopen = Dictation.step(reread.state, { type: "opened" })
            T.deepEqual(reopen.actions, [])
        })

        T.test("missing binary stays hidden and re-probes on subsequent open", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper" })
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, exitCode: 1 })
            T.equal(r.state.available, false)
            T.equal(r.state.probing, false)

            // Toggle while unavailable is a no-op.
            var nope = Dictation.step(r.state, { type: "toggle" })
            T.deepEqual(nope.actions, [])

            // Next open re-probes so installing the backend mid-session appears automatically.
            var nextOpen = Dictation.step(r.state, { type: "opened" })
            T.equal(nextOpen.actions.length, 1)
            T.equal(nextOpen.actions[0].op, "startProbe")

            // Reloading the same backend while its probe is already running must
            // not kill or restart the in-flight probe.
            var dupLoad = Dictation.step(nextOpen.state, { type: "configLoaded", text: "superwhisper\n" })
            T.deepEqual(dupLoad.actions, [])
            T.equal(dupLoad.state.probing, true)
            T.equal(dupLoad.state.probeSeq, nextOpen.state.probeSeq)
        })

        T.test("switching backend mid-probe stops the old probe and chains the new one on exit", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper" })
            var oldSeq = r.actions[0].seq
            T.equal(r.state.probing, true)

            r = Dictation.step(r.state, { type: "configLoaded", text: "voxtype" })
            T.equal(r.state.backend, "voxtype")
            T.equal(r.state.available, false)
            T.deepEqual(r.actions, [{ op: "stopProbe" }])

            // Stale exit of old probe frees the slot and immediately launches voxtype probe.
            r = Dictation.step(r.state, { type: "probeExited", seq: oldSeq, exitCode: 0 })
            T.equal(r.state.available, false)
            T.equal(r.state.probing, true)
            T.equal(r.actions.length, 1)
            T.equal(r.actions[0].op, "startProbe")
            T.equal(r.actions[0].command[4], "voxtype")

            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, exitCode: 0 })
            T.equal(r.state.available, true)
            T.equal(r.state.probing, false)
        })

        T.test("configMissing hides the button immediately and cancels any running probe", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "hex" })
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, exitCode: 0 })
            T.equal(r.state.available, true)

            r = Dictation.step(r.state, { type: "configMissing" })
            T.equal(r.state.backend, "")
            T.equal(r.state.available, false)
        })

        T.test("toggle prevents overlap, handles success, failure + re-probe, and timeout", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper" })
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, exitCode: 0 })

            r = Dictation.step(r.state, { type: "toggle" })
            T.equal(r.state.toggling, true)
            T.equal(r.actions.length, 1)
            T.equal(r.actions[0].op, "startToggle")
            T.deepEqual(r.actions[0].command, ["omarchy-dictation", "toggle"])
            var tseq = r.actions[0].seq

            // Second click while toggling is ignored.
            var dup = Dictation.step(r.state, { type: "toggle" })
            T.deepEqual(dup.actions, [])

            // Clean exit clears busy and spawns nothing else.
            r = Dictation.step(r.state, { type: "toggleExited", seq: tseq, exitCode: 0 })
            T.equal(r.state.toggling, false)
            T.deepEqual(r.actions, [])

            // Failed toggle notifies and re-probes availability (hiding if removed).
            r = Dictation.step(r.state, { type: "toggle" })
            tseq = r.actions[0].seq
            r = Dictation.step(r.state, { type: "toggleExited", seq: tseq, exitCode: 1 })
            T.equal(r.state.toggling, false)
            T.equal(r.actions.length, 2)
            T.equal(r.actions[0].op, "notifyFailed")
            T.equal(r.actions[1].op, "startProbe")
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[1].seq, exitCode: 1 })
            T.equal(r.state.available, false)

            // Timeout stops toggle, notifies once, keeps slot busy until exit,
            // and ignores stale/unrelated exit seqs without double-notifying.
            r = Dictation.step(r.state, { type: "opened" })
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, exitCode: 0 })
            r = Dictation.step(r.state, { type: "toggle" })
            tseq = r.actions[0].seq
            var bogus = Dictation.step(r.state, { type: "toggleExited", seq: tseq + 99, exitCode: 0 })
            T.equal(bogus.state.toggling, true)
            T.deepEqual(bogus.actions, [])

            r = Dictation.step(r.state, { type: "toggleTimedOut", seq: tseq })
            T.equal(r.state.toggling, true)
            T.deepEqual(r.actions, [{ op: "stopToggle" }, { op: "notifyFailed" }])
            var blocked = Dictation.step(r.state, { type: "toggle" })
            T.deepEqual(blocked.actions, [])

            r = Dictation.step(r.state, { type: "toggleExited", seq: tseq, exitCode: 1 })
            T.equal(r.state.toggling, false)
            T.deepEqual(r.actions, [])
        })

        T.test("destroyed stops in-flight probe and toggle processes", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper" })
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, exitCode: 0 })
            r = Dictation.step(r.state, { type: "toggle" })
            var tseq = r.actions[0].seq
            r = Dictation.step(r.state, { type: "destroyed" })
            T.equal(r.state.toggling, true)
            T.deepEqual(r.actions, [{ op: "stopToggle" }])
            r = Dictation.step(r.state, { type: "toggleExited", seq: tseq, exitCode: 1 })
            T.equal(r.state.toggling, false)
            T.deepEqual(r.actions, [])
        })

        Qt.exit(T.report("dictation"))
    }
}
