// Dictation availability detection and toggle state machine (decisions §123).
// Run with tools/run-tests.sh — no compositor, no display.
import QtQml
import "../Dictation.js" as Dictation
import "harness.js" as T

QtObject {
    Component.onCompleted: {
        T.test("parseBackend strictly matches Omarchy's grammar and rejects CRLF/whitespace/junk", function () {
            T.equal(Dictation.parseBackend("superwhisper\n"), "superwhisper")
            T.equal(Dictation.parseBackend("voxtype\nignored second line"), "voxtype")
            T.equal(Dictation.parseBackend("hex"), "hex")
            T.equal(Dictation.parseBackend("whisper-cpp2"), "whisper-cpp2")

            var bad = [
                "", "   \n", null, undefined, 42, "-leading", "Upper",
                " superwhisper", "superwhisper ", "superwhisper\r\n", "voxtype\r",
                "foo bar", "foo;rm -rf /", "../etc/passwd", "a/b", "super_whisper"
            ]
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
            T.equal(Dictation.probeCommand("superwhisper\r\n"), null)
            T.equal(Dictation.probeCommand(""), null)
        })

        T.test("toggle runs under GNU timeout; host timers sit behind its deadline and kill-after", function () {
            var cmd = Dictation.TOGGLE_COMMAND
            T.equal(cmd[0], "timeout")
            // No --foreground: timeout must lead its own process group so its
            // SIGTERM reaches the backend adapter, not just the wrapper.
            T.equal(cmd.indexOf("--foreground"), -1)
            T.deepEqual(cmd.slice(-2), ["omarchy-dictation", "toggle"])
            T.equal(cmd[1], "-k")
            T.equal(Number(cmd[2]), Dictation.TOGGLE_KILL_AFTER_S)
            T.equal(Number(cmd[3]), Dictation.TOGGLE_LIMIT_S)
            // The watchdog fires only after timeout's own TERM + KILL.
            T.equal(Dictation.TOGGLE_WATCHDOG_MS
                > (Dictation.TOGGLE_LIMIT_S + Dictation.TOGGLE_KILL_AFTER_S) * 1000, true)
            // The host's SIGKILL of timeout waits out timeout's kill-after.
            T.equal(Dictation.TOGGLE_KILL_GRACE_MS > Dictation.TOGGLE_KILL_AFTER_S * 1000, true)
            // Teardown signals nothing beyond `timeout`: no external `kill` of
            // a process group, which could reach a backend's long-lived daemon.
            T.equal(typeof Dictation.groupSignalCommand, "undefined")
        })

        T.test("no probe runs before the panel has painted (opened)", function () {
            var r = Dictation.step(Dictation.initial(), { type: "configLoaded", text: "superwhisper\n" })
            T.equal(r.state.backend, "superwhisper")
            T.equal(r.state.available, false)
            T.equal(r.state.probed, false)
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
            r = Dictation.step(r.state, { type: "probeExited", seq: seq, ok: true })
            T.equal(r.state.available, true)
            T.equal(r.state.probed, true)
            T.equal(r.state.probing, false)

            // Same backend re-read or re-open: zero extra probes.
            var reread = Dictation.step(r.state, { type: "configLoaded", text: "voxtype\n" })
            T.deepEqual(reread.actions, [])
            T.equal(reread.state.available, true)
            var diskTouch = Dictation.step(r.state, { type: "configLoaded", text: "voxtype\n", changedOnDisk: true })
            T.deepEqual(diskTouch.actions, [])
            var reopen = Dictation.step(reread.state, { type: "opened" })
            T.deepEqual(reopen.actions, [])
        })

        T.test("unavailable backend stays zero-process on reopen, re-probes on disk rewrite", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper" })
            // Reloading the same backend while its probe is already running must
            // not kill or restart the in-flight probe.
            var dupLoad = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper\n" })
            T.deepEqual(dupLoad.actions, [])
            T.equal(dupLoad.state.probing, true)
            T.equal(dupLoad.state.probeSeq, r.state.probeSeq)

            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, ok: false })
            T.equal(r.state.available, false)
            T.equal(r.state.probed, true)
            T.equal(r.state.probing, false)

            // Toggle while unavailable is a no-op.
            T.deepEqual(Dictation.step(r.state, { type: "toggle" }).actions, [])

            // Stock Omarchy ships defaults/dictation=superwhisper without the binary:
            // subsequent re-opens must spawn ZERO probes.
            var nextOpen = Dictation.step(r.state, { type: "opened" })
            T.deepEqual(nextOpen.actions, [])
            var steadyRead = Dictation.step(nextOpen.state, { type: "configLoaded", text: "superwhisper\n" })
            T.deepEqual(steadyRead.actions, [])

            // Installing the backend rewrites defaults/dictation on disk -> re-probes live.
            var installed = Dictation.step(steadyRead.state, {
                type: "configLoaded", text: "superwhisper\n", changedOnDisk: true
            })
            T.equal(installed.actions.length, 1)
            T.equal(installed.actions[0].op, "startProbe")
            // A second on-disk rewrite arriving mid-probe marks probeDirty so a
            // pre-install failure immediately chains one fresh post-install probe.
            var midInstall = Dictation.step(installed.state, {
                type: "configLoaded", text: "superwhisper\n", changedOnDisk: true
            })
            T.deepEqual(midInstall.actions, [])
            T.equal(midInstall.state.probeDirty, true)
            var chained = Dictation.step(midInstall.state, {
                type: "probeExited", seq: installed.actions[0].seq, ok: false
            })
            T.equal(chained.actions.length, 1)
            T.equal(chained.actions[0].op, "startProbe")
            var settled = Dictation.step(chained.state, {
                type: "probeExited", seq: chained.actions[0].seq, ok: true
            })
            T.equal(settled.state.available, true)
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
            r = Dictation.step(r.state, { type: "probeExited", seq: oldSeq, ok: true })
            T.equal(r.state.available, false)
            T.equal(r.state.probing, true)
            T.equal(r.actions.length, 1)
            T.equal(r.actions[0].op, "startProbe")
            T.equal(r.actions[0].command[4], "voxtype")

            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, ok: true })
            T.equal(r.state.available, true)
            T.equal(r.state.probing, false)
        })

        T.test("configMissing and invalid config cancel an in-flight probe and ignore its stale exit", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "hex" })
            var seq = r.actions[0].seq
            T.equal(r.state.probing, true)

            r = Dictation.step(r.state, { type: "configMissing" })
            T.equal(r.state.backend, "")
            T.equal(r.state.available, false)
            T.deepEqual(r.actions, [{ op: "stopProbe" }])

            // Delayed ok exit from cancelled probe must NOT make dictation available.
            r = Dictation.step(r.state, { type: "probeExited", seq: seq, ok: true })
            T.equal(r.state.available, false)
            T.equal(r.state.probing, false)
            T.deepEqual(r.actions, [])

            // Same for invalid/empty configLoaded arriving mid-probe.
            r = Dictation.step(r.state, { type: "configLoaded", text: "voxtype" })
            seq = r.actions[0].seq
            r = Dictation.step(r.state, { type: "configLoaded", text: "bad;name" })
            T.equal(r.state.backend, "")
            T.equal(r.state.available, false)
            T.deepEqual(r.actions, [{ op: "stopProbe" }])
            r = Dictation.step(r.state, { type: "probeExited", seq: seq, ok: true })
            T.equal(r.state.available, false)
            T.equal(r.state.probing, false)
        })

        T.test("probeTimedOut stops probe, marks probed false, and ignores late ok exit", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper" })
            var seq = r.actions[0].seq

            // Bogus timeout seq is ignored.
            T.deepEqual(Dictation.step(r.state, { type: "probeTimedOut", seq: seq + 5 }).actions, [])

            r = Dictation.step(r.state, { type: "probeTimedOut", seq: seq })
            T.equal(r.state.available, false)
            T.equal(r.state.probed, true)
            T.equal(r.state.probing, true)
            T.deepEqual(r.actions, [{ op: "stopProbe" }])

            r = Dictation.step(r.state, { type: "probeExited", seq: seq, ok: true })
            T.equal(r.state.available, false)
            T.equal(r.state.probing, false)
            T.deepEqual(r.actions, [])
        })

        T.test("toggle prevents overlap, handles success, failure + re-probe, and timeout + re-probe", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper" })
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, ok: true })

            r = Dictation.step(r.state, { type: "toggle" })
            T.equal(r.state.toggling, true)
            T.equal(r.actions.length, 1)
            T.equal(r.actions[0].op, "startToggle")
            T.deepEqual(r.actions[0].command,
                ["timeout", "-k", "2", "60", "omarchy-dictation", "toggle"])
            var tseq = r.actions[0].seq

            // Second click while toggling is ignored.
            T.deepEqual(Dictation.step(r.state, { type: "toggle" }).actions, [])

            // Clean exit clears busy and spawns nothing else.
            r = Dictation.step(r.state, { type: "toggleExited", seq: tseq, ok: true })
            T.equal(r.state.toggling, false)
            T.deepEqual(r.actions, [])

            // Failed toggle notifies and re-probes availability (hiding if removed).
            r = Dictation.step(r.state, { type: "toggle" })
            tseq = r.actions[0].seq
            r = Dictation.step(r.state, { type: "toggleExited", seq: tseq, ok: false })
            T.equal(r.state.toggling, false)
            T.equal(r.actions.length, 2)
            T.equal(r.actions[0].op, "notifyFailed")
            T.equal(r.actions[1].op, "startProbe")
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[1].seq, ok: false })
            T.equal(r.state.available, false)

            // Timeout stops toggle, notifies once, schedules re-probe, keeps slot
            // busy until exit, and ignores stale/unrelated exit seqs.
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper", changedOnDisk: true })
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, ok: true })
            r = Dictation.step(r.state, { type: "toggle" })
            tseq = r.actions[0].seq
            var bogus = Dictation.step(r.state, { type: "toggleExited", seq: tseq + 99, ok: true })
            T.equal(bogus.state.toggling, true)
            T.deepEqual(bogus.actions, [])

            r = Dictation.step(r.state, { type: "toggleTimedOut", seq: tseq })
            T.equal(r.state.toggling, true)
            T.equal(r.actions.length, 3)
            T.equal(r.actions[0].op, "stopToggle")
            T.equal(r.actions[1].op, "notifyFailed")
            T.equal(r.actions[2].op, "startProbe")
            T.deepEqual(Dictation.step(r.state, { type: "toggle" }).actions, [])

            r = Dictation.step(r.state, { type: "toggleExited", seq: tseq, ok: false })
            T.equal(r.state.toggling, false)
            T.deepEqual(r.actions, [])
            r = Dictation.step(r.state, { type: "probeExited", seq: r.state.probeRunSeq, ok: true })
            T.equal(r.state.available, true)
        })

        T.test("destroyed stops in-flight probe and toggle processes", function () {
            var r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper" })
            var pseq = r.actions[0].seq
            r = Dictation.step(r.state, { type: "destroyed" })
            T.deepEqual(r.actions, [{ op: "stopProbe" }])
            r = Dictation.step(r.state, { type: "probeExited", seq: pseq, ok: false })
            T.equal(r.state.probing, false)

            r = Dictation.step(Dictation.initial(), { type: "opened" })
            r = Dictation.step(r.state, { type: "configLoaded", text: "superwhisper" })
            r = Dictation.step(r.state, { type: "probeExited", seq: r.actions[0].seq, ok: true })
            r = Dictation.step(r.state, { type: "toggle" })
            var tseq = r.actions[0].seq
            r = Dictation.step(r.state, { type: "destroyed" })
            T.equal(r.state.toggling, true)
            T.deepEqual(r.actions, [{ op: "stopToggle" }])
            r = Dictation.step(r.state, { type: "toggleExited", seq: tseq, ok: false })
            T.equal(r.state.toggling, false)
            T.deepEqual(r.actions, [])
        })

        Qt.exit(T.report("dictation"))
    }
}
