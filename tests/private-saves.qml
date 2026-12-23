import QtQml
import "../Config.js" as Config
import "../PrivateSaves.js" as Saves
import "harness.js" as T

QtObject {
    // ---- the save and echo coordination, driven as Panel.qml drives it ----

    readonly property string cfg: "/cfg/config.json"
    readonly property string sta: "/st/state.json"

    function ops(step) {
        return step.actions.map(function (a) { return a.op })
    }

    // A state whose file has been read once, holding `text` (null: missing).
    function opened(path, text) {
        var st = Saves.create()
        return (text === null ? Saves.missing(st, path)
                              : Saves.loaded(st, path, text, "")).state
    }

    function request(st, path) {
        return Saves.saveRequested(st, {
            kind: path === cfg ? "config" : "state",
            dir: path === cfg ? "/cfg" : "/st", path: path
        })
    }

    function dirDone(st, path, payload, extra) {
        return Saves.dirExited(st, Object.assign({
            kind: path === cfg ? "config" : "state",
            dir: path === cfg ? "/cfg" : "/st", path: path,
            error: "", exitCode: 0, exitStatus: 0, payload: payload
        }, extra || {}))
    }

    // One whole save, dir maker and writer, landing `payload`.
    function saved(st, path, payload) {
        st = dirDone(request(st, path).state, path, payload).state
        return Saves.finished(st, true, "exit 0", [])
    }

    Component.onCompleted: {
        T.test("the private writer is told the payload's exact byte count", function () {
            T.deepEqual(Saves.privateWriteArgs("/h/.config/oskar/config.json", "{}\n"),
                ["/h/.config/oskar/config.json", "3"])
            // Bytes, not characters: é is two, € three, 😀 four.
            T.deepEqual(Saves.privateWriteArgs("/p", "é€😀"), ["/p", "9"])
            T.deepEqual(Saves.privateWriteArgs("/p", ""), ["/p", "0"])
            var state = Config.serializeState(Config.stateDefaults())
            T.equal(Saves.privateWriteArgs("/p", state)[1], String(state.length),
                "an ASCII state file: bytes equal characters")
        })

        T.test("the writer's temp name and its sweep pattern are one fixed, OSKar-only shape", function () {
            T.equal(Saves.PRIVATE_TEMP_TEMPLATE, ".oskar-save.XXXXXXXXXX")
            T.equal(Saves.PRIVATE_TEMP_PATTERN, ".oskar-save.??????????")
            T.equal(Saves.PRIVATE_TEMP_PATTERN.replace(/\?/g, "X"), Saves.PRIVATE_TEMP_TEMPLATE)
            var script = Saves.PRIVATE_WRITE_SCRIPT
            T.equal(script.indexOf("-name '" + Saves.PRIVATE_TEMP_PATTERN + "'") >= 0, true,
                "the pattern is single-quoted: no shell expansion")
            T.equal(script.indexOf("mktemp \"$dir/" + Saves.PRIVATE_TEMP_TEMPLATE + "\"") >= 0,
                true)
            T.equal(script.indexOf("basename") < 0, true,
                "no user-controlled name reaches the temp name or the pattern")
            T.equal(script.indexOf("-type f") >= 0 && script.indexOf("-maxdepth 1") >= 0, true)
        })

        T.test("a queued or retried write to a path that stands off is dropped", function () {
            var queue = [
                { path: "/c", payload: "{}\n", retried: true },
                { path: "/s", payload: "[]\n" }
            ]
            var out = Saves.nextPrivateWrite(queue, ["/c"])
            T.equal(out.next.path, "/s")
            T.deepEqual(out.queue, [])
            T.deepEqual(out.dropped, ["/c"])
            out = Saves.nextPrivateWrite(queue, [])
            T.equal(out.next.path, "/c")
            T.equal(out.next.retried, true)
            T.deepEqual(out.queue, [queue[1]])
            T.deepEqual(out.dropped, [])
            out = Saves.nextPrivateWrite(queue, ["/s", "/c"])
            T.equal(out.next, null)
            T.deepEqual(out.queue, [])
            T.deepEqual(out.dropped, ["/c", "/s"])
        })

        T.test("overlapping saves coalesce newest-per-path and drain FIFO across paths", function () {
            var step = Saves.enqueue(Saves.create(), "/c", "c1")
            T.equal(step.actions.length, 1)
            T.equal(step.actions[0].op, "startWrite")
            T.equal(step.actions[0].path, "/c")
            T.equal(step.actions[0].payload, "c1")
            T.deepEqual(step.actions[0].command.slice(0, 6),
                ["timeout", "-k", "2", "10", "bash", "-c"])
            T.equal(step.actions[0].command[6], Saves.PRIVATE_WRITE_SCRIPT)
            T.deepEqual(step.actions[0].command.slice(7),
                ["oskar-private-write", "/c", "2"])

            // While /c is in flight, queue /s, then /c v2, then /s v2, then /c v3:
            // newest wins per path; /c replaced in-place at the back when re-pushed.
            step = Saves.enqueue(step.state, "/s", "s1")
            T.deepEqual(step.actions, [])
            step = Saves.enqueue(step.state, "/c", "c2")
            step = Saves.enqueue(step.state, "/s", "s2")
            step = Saves.enqueue(step.state, "/c", "c3")
            T.equal(step.state.queue.length, 2)
            T.equal(step.state.queue[0].path, "/s")
            T.equal(step.state.queue[0].payload, "s2")
            T.equal(step.state.queue[1].path, "/c")
            T.equal(step.state.queue[1].payload, "c3")

            // Drain /s then /c.
            step = Saves.finished(step.state, true, "exit 0", [])
            T.equal(step.actions.length, 1)
            T.equal(step.actions[0].path, "/s")
            T.equal(step.actions[0].payload, "s2")

            step = Saves.finished(step.state, true, "exit 0", [])
            T.equal(step.actions.length, 1)
            T.equal(step.actions[0].path, "/c")
            T.equal(step.actions[0].payload, "c3")

            step = Saves.finished(step.state, true, "exit 0", [])
            T.deepEqual(step.actions, [])
            T.equal(step.state.inFlight, null)
            T.deepEqual(step.state.failedPaths, [])
        })

        T.test("a failed write retries once, then marks only its path failed until that path lands", function () {
            var step = Saves.enqueue(Saves.create(), "/c", "c1")
            // First failure: requeued once with retried: true and launched immediately.
            step = Saves.finished(step.state, false, "exit 6", [])
            T.equal(step.state.failedPaths.length, 0, "first failure retries before warning the user")
            T.equal(step.actions.length, 2)
            T.equal(step.actions[0].op, "warn")
            T.equal(step.actions[0].text.indexOf(", retrying") >= 0, true)
            T.equal(step.actions[1].op, "startWrite")
            T.equal(step.actions[1].payload, "c1")
            T.equal(step.state.inFlight.retried, true)

            // Second failure: marks /c failed and stops retrying.
            step = Saves.finished(step.state, false, "exit 6", [])
            T.deepEqual(step.state.failedPaths, ["/c"])
            T.equal(step.state.inFlight, null)
            T.equal(step.actions.length, 1)
            T.equal(step.actions[0].text.indexOf("— again") >= 0, true)

            // A landed /s write does NOT clear /c's failure notice.
            step = Saves.enqueue(step.state, "/s", "s1")
            step = Saves.finished(step.state, true, "exit 0", [])
            T.deepEqual(step.state.failedPaths, ["/c"])

            // A later landed /c write clears /c.
            step = Saves.enqueue(step.state, "/c", "c2")
            step = Saves.finished(step.state, true, "exit 0", [])
            T.deepEqual(step.state.failedPaths, [])
        })

        T.test("a failed write does not requeue stale data when a newer save for that path is already queued", function () {
            var step = Saves.enqueue(Saves.create(), "/c", "stale")
            step = Saves.enqueue(step.state, "/c", "fresh")
            step = Saves.finished(step.state, false, "exit 6", [])
            T.equal(step.actions.length, 2)
            T.equal(step.actions[1].op, "startWrite")
            T.equal(step.actions[1].payload, "fresh",
                "the queued newer payload runs instead of retrying the stale one")
            T.equal(step.state.inFlight.retried, false)
            T.deepEqual(step.state.queue, [])
        })

        T.test("dir-maker exit enforces stand-off guard and marks failed dir creation per path", function () {
            var st = Saves.create()
            // Stand-off guard suppresses both write and failure marking.
            var step = Saves.dirExited(st, {
                kind: "config", dir: "/cfg", path: "/cfg/config.json",
                error: "parse error", exitCode: 0, exitStatus: 0, payload: "{}\n"
            })
            T.deepEqual(step.actions, [])
            T.equal(step.state.inFlight, null)
            T.deepEqual(step.state.failedPaths, [])

            // Dir creation failure warns and marks only that path.
            step = Saves.dirExited(step.state, {
                kind: "config", dir: "/cfg", path: "/cfg/config.json",
                error: "", exitCode: 1, exitStatus: 0, payload: ""
            })
            T.equal(step.actions.length, 1)
            T.equal(step.actions[0].op, "warn")
            T.equal(step.actions[0].text.indexOf("configuration not saved") >= 0, true)
            T.deepEqual(step.state.failedPaths, ["/cfg/config.json"])

            // Healthy state dir starts a write without clearing config's failure.
            step = Saves.dirExited(step.state, {
                kind: "state", dir: "/st", path: "/st/state.json",
                error: "", exitCode: 0, exitStatus: 0, payload: "{}\n"
            })
            T.equal(step.actions.length, 1)
            T.equal(step.actions[0].op, "startWrite")
            T.equal(step.actions[0].path, "/st/state.json")
            T.deepEqual(step.state.failedPaths, ["/cfg/config.json"])
        })

        T.test("queued retry is dropped if its file became unhealthy while waiting", function () {
            var step = Saves.enqueue(Saves.create(), "/c", "c1")
            step = Saves.finished(step.state, false, "exit 6", ["/c"])
            T.equal(step.state.inFlight, null)
            T.equal(step.actions.length, 2)
            T.equal(step.actions[0].op, "warn")
            T.equal(step.actions[1].op, "warn")
            T.equal(step.actions[1].text.indexOf("pending save is dropped") >= 0, true)
        })

        // ---- own echoes, deferred reloads, external edits ----

        var paths = [cfg, sta]

        T.test("a save is pending through its dir maker, its queue wait and its write", function () {
            var st = opened(cfg, "0")
            T.equal(Saves.savePending(st, cfg), false)
            var step = request(st, cfg)
            T.deepEqual(ops(step), ["makeDir"])
            T.deepEqual(step.actions[0].command, ["timeout", "-k", "2", "10", "bash", "-c",
                "[[ -d \"$1\" ]] || mkdir -p -m 700 -- \"$1\"", "oskar-config-dir", "/cfg"])
            T.equal(Saves.savePending(step.state, cfg), true)
            T.equal(Saves.savePending(step.state, sta), false)
            step = dirDone(step.state, cfg, "1")
            T.equal(Saves.savePending(step.state, cfg), true, "in flight")
            // The other file's save waits behind it, and is pending while queued.
            step = dirDone(request(step.state, sta).state, sta, "s")
            T.deepEqual(ops(step), [])
            T.equal(Saves.savePending(step.state, sta), true, "queued")
            step = Saves.finished(step.state, true, "exit 0", [])
            T.equal(Saves.savePending(step.state, cfg), false)
            T.equal(Saves.savePending(step.state, sta), true)
            T.equal(Saves.savePending(Saves.finished(step.state, true, "exit 0", []).state, sta), false)
        })

        T.test("a save's echo never overwrites a newer pending edit, in either file", function () {
            paths.forEach(function (path) {
                var step = saved(opened(path, "0"), path, "1")
                step = request(step.state, path)              // the live value is 2
                step = Saves.reloadRequested(step.state, path)
                T.deepEqual(ops(step), ["reload"])
                step = Saves.loaded(step.state, path, "1", "")
                T.equal(step.accept, false, "dir maker in flight")
                T.deepEqual(ops(step), [])
                step = dirDone(step.state, path, "2")
                step = Saves.loaded(Saves.reloadRequested(step.state, path).state, path, "1", "")
                T.equal(step.accept, false, "writer in flight")
                // Settled: the deferred reload runs, reads 2 and stands.
                step = Saves.finished(step.state, true, "exit 0", [])
                T.deepEqual(ops(step), ["reload"])
                T.equal(step.actions[0].path, path)
                step = Saves.loaded(step.state, path, "2", "")
                T.equal(step.accept, true)
                T.deepEqual(ops(step), [])
            })
        })

        T.test("a stale echo landing after the last save settled is read again, not applied", function () {
            paths.forEach(function (path) {
                var step = saved(opened(path, "0"), path, "1")
                step = Saves.reloadRequested(step.state, path)   // reads 1 ...
                step = saved(step.state, path, "2")
                T.equal(Saves.savePending(step.state, path), false)
                step = Saves.loaded(step.state, path, "1", "")   // ... lands late
                T.equal(step.accept, false)
                T.deepEqual(ops(step), ["reload"])
                step = Saves.loaded(step.state, path, "2", "")
                T.equal(step.accept, true)
                T.deepEqual(ops(step), [])
            })
        })

        T.test("a superseded payload is recognized even when no read was seen to overlap", function () {
            var step = saved(saved(opened(cfg, "0"), cfg, "1").state, cfg, "2")
            step = Saves.loaded(step.state, cfg, "1", "")
            T.equal(step.accept, false)
            T.deepEqual(ops(step), ["reload"])
            // The fresh read began with nothing pending: what it finds is the
            // disk's word, an external revert included, and it never loops.
            step = Saves.loaded(step.state, cfg, "1", "")
            T.equal(step.accept, true)
            T.deepEqual(ops(step), [])
        })

        T.test("once the latest write is observed, an external revert is applied", function () {
            var step = saved(saved(opened(cfg, "0"), cfg, "1").state, cfg, "2")
            step = Saves.loaded(step.state, cfg, "2", "")
            T.equal(step.accept, true)
            step = Saves.loaded(Saves.reloadRequested(step.state, cfg).state, cfg, "1", "")
            T.equal(step.accept, true)
            T.deepEqual(ops(step), [])
        })

        T.test("an external edit while idle is applied at once and ends the echo history", function () {
            var step = saved(saved(opened(cfg, "0"), cfg, "1").state, cfg, "2")
            step = Saves.loaded(Saves.reloadRequested(step.state, cfg).state, cfg, "X", "")
            T.equal(step.accept, true)
            T.deepEqual(ops(step), [])
            step = Saves.loaded(Saves.reloadRequested(step.state, cfg).state, cfg, "1", "")
            T.equal(step.accept, true)
        })

        T.test("a read that overlapped a write is not mistaken for an external edit", function () {
            // X is read, then our write lands over it, then the read arrives.
            var step = Saves.reloadRequested(opened(cfg, "0"), cfg)
            step = saved(step.state, cfg, "2")
            step = Saves.loaded(step.state, cfg, "X", "")
            T.equal(step.accept, false)
            T.deepEqual(ops(step), ["reload"])
            T.equal(Saves.loaded(step.state, cfg, "2", "").accept, true)
        })

        T.test("a change during a read is read again: FileView drops the reload", function () {
            var step = Saves.reloadRequested(opened(cfg, "0"), cfg)
            step = Saves.reloadRequested(step.state, cfg)
            T.deepEqual(ops(step), [])
            step = Saves.loaded(step.state, cfg, "X", "")
            T.equal(step.accept, true)
            T.deepEqual(ops(step), ["reload"])
            step = Saves.loaded(step.state, cfg, "Y", "")
            T.equal(step.accept, true)
            T.deepEqual(ops(step), [])
        })

        T.test("an external edit deferred by a save is read when the save fails", function () {
            var step = dirDone(request(opened(cfg, "0"), cfg).state, cfg, "1")
            step = Saves.loaded(Saves.reloadRequested(step.state, cfg).state, cfg, "X", "")
            T.equal(step.accept, false)
            step = Saves.finished(step.state, false, "exit 6", [])
            T.deepEqual(ops(step), ["warn", "startWrite"], "the retry is still pending")
            step = Saves.finished(step.state, false, "exit 6", [])
            T.deepEqual(ops(step), ["warn", "reload"])
            T.deepEqual(step.state.failedPaths, [cfg])
            T.equal(Saves.loaded(step.state, cfg, "X", "").accept, true)
        })

        T.test("a failed dir maker settles the save and runs its deferred reload", function () {
            var step = request(opened(sta, "0"), sta)
            step = Saves.loaded(Saves.reloadRequested(step.state, sta).state, sta, "X", "")
            step = dirDone(step.state, sta, "", { exitCode: 1 })
            T.deepEqual(ops(step), ["warn", "reload"])
            T.equal(Saves.savePending(step.state, sta), false)
            T.equal(Saves.loaded(step.state, sta, "X", "").accept, true)
        })

        T.test("an edit whose save failed is not reverted to what the disk already held", function () {
            // Save 1 lands; save 2 fails; 1's echo must not take 2 off the
            // screen while the notice says it is not saved.
            var step = saved(opened(cfg, "0"), cfg, "1")
            step = dirDone(request(step.state, cfg).state, cfg, "2")
            step = Saves.loaded(Saves.reloadRequested(step.state, cfg).state, cfg, "1", "")
            step = Saves.finished(step.state, false, "exit 6", [])
            step = Saves.finished(step.state, false, "exit 6", [])
            T.deepEqual(ops(step), ["warn", "reload"])
            step = Saves.loaded(step.state, cfg, "1", "")
            T.equal(step.accept, false)
            T.deepEqual(ops(step), [])
            // Only an actual change of the file ends that.
            step = Saves.loaded(Saves.reloadRequested(step.state, cfg).state, cfg, "X", "")
            T.equal(step.accept, true)
            // The same for a file that was missing all along.
            step = dirDone(request(opened(cfg, null), cfg).state, cfg, "", { exitCode: 1 })
            T.equal(Saves.missing(step.state, cfg).accept, false)
        })

        T.test("an older write landing does not clear a newer save's failure", function () {
            var step = dirDone(request(opened(cfg, "0"), cfg).state, cfg, "1")
            step = dirDone(request(step.state, cfg).state, cfg, "", { exitCode: 1 })
            T.deepEqual(step.state.failedPaths, [cfg])
            step = Saves.finished(step.state, true, "exit 0", [])
            T.deepEqual(step.state.failedPaths, [cfg], "the live value is still unsaved")
            T.equal(Saves.loaded(step.state, cfg, "1", "").accept, false)
            T.deepEqual(saved(step.state, cfg, "2").state.failedPaths, [])
        })

        T.test("a malformed edit during a save reports at once and drops the write (§114)", function () {
            paths.forEach(function (path) {
                // Dir maker in flight: its exit writes nothing.
                var step = request(opened(path, "0"), path)
                step = Saves.loaded(Saves.reloadRequested(step.state, path).state, path, "{", "bad")
                T.equal(step.accept, true, "the panel takes the error")
                step = dirDone(step.state, path, "1", { error: "bad" })
                T.deepEqual(ops(step), ["reload"], "no write; the file is read again")
                // Queued behind the other file: dropped at its turn.
                var other = path === cfg ? sta : cfg
                step = dirDone(request(opened(path, "0"), other).state, other, "o")
                step = dirDone(request(step.state, path).state, path, "1")
                step = Saves.loaded(step.state, path, "{", "bad")
                T.equal(step.accept, true)
                step = Saves.finished(step.state, true, "exit 0", [path])
                T.deepEqual(ops(step), ["warn", "reload"])
                T.equal(step.state.inFlight, null)
            })
        })

        T.test("a fix that restores an earlier own payload is applied after a malformed edit", function () {
            var step = saved(saved(opened(cfg, "0"), cfg, "1").state, cfg, "2")
            step = Saves.loaded(Saves.reloadRequested(step.state, cfg).state, cfg, "{", "bad")
            step = Saves.loaded(Saves.reloadRequested(step.state, cfg).state, cfg, "1", "")
            T.equal(step.accept, true)
        })

        T.test("a missing file during the first save does not wipe the live edit", function () {
            paths.forEach(function (path) {
                var step = request(opened(path, null), path)
                step = Saves.missing(Saves.reloadRequested(step.state, path).state, path)
                T.equal(step.accept, false)
                step = dirDone(step.state, path, "1")
                step = Saves.finished(step.state, true, "exit 0", [])
                T.deepEqual(ops(step), ["reload"])
                T.equal(Saves.loaded(step.state, path, "1", "").accept, true)
            })
            // Before the first read has landed at all, too.
            T.equal(Saves.missing(request(Saves.create(), cfg).state, cfg).accept, false)
            // Late: the read began before the save created the file.
            var late = Saves.reloadRequested(opened(cfg, null), cfg)
            late = Saves.missing(saved(late.state, cfg, "1").state, cfg)
            T.equal(late.accept, false)
            T.deepEqual(ops(late), ["reload"])
        })

        T.test("a file deleted while idle returns to the defaults", function () {
            var step = saved(opened(cfg, "0"), cfg, "1")
            step = Saves.loaded(Saves.reloadRequested(step.state, cfg).state, cfg, "1", "")
            step = Saves.missing(Saves.reloadRequested(step.state, cfg).state, cfg)
            T.equal(step.accept, true)
        })

        T.test("the first read is applied even under a pending save", function () {
            // Holding it would write the defaults over the user's own file.
            var step = Saves.loaded(request(Saves.create(), sta).state, sta, "user", "")
            T.equal(step.accept, true)
            // A change noticed during that read is still read, after the save.
            step = Saves.reloadRequested(request(Saves.create(), sta).state, sta)
            step = Saves.loaded(step.state, sta, "user", "")
            T.deepEqual(ops(step), [])
            step = Saves.finished(dirDone(step.state, sta, "1").state, true, "exit 0", [])
            T.deepEqual(ops(step), ["reload"])
        })

        T.test("the echo history is bounded, newest kept", function () {
            var st = opened(cfg, "0")
            for (var i = 1; i <= Saves.MAX_WRITTEN * 3; i++)
                st = saved(st, cfg, "v" + i).state
            var written = Saves.viewOf(st, cfg).written
            T.equal(written.length, Saves.MAX_WRITTEN)
            T.equal(written[written.length - 1], "v" + Saves.MAX_WRITTEN * 3)
            // A retry is the same payload, not another entry.
            st = dirDone(request(opened(cfg, "0"), cfg).state, cfg, "1").state
            st = Saves.finished(st, false, "exit 6", []).state
            T.deepEqual(Saves.viewOf(st, cfg).written, ["1"])
        })

        T.test("a save asked for while the dir maker runs survives that maker's failure", function () {
            var step = request(opened(cfg, "0"), cfg)
            step = request(step.state, cfg)
            T.deepEqual(ops(step), [], "one maker at a time")
            step = dirDone(step.state, cfg, "", { exitCode: -1, why: "could not start" })
            T.deepEqual(ops(step), ["warn", "makeDir"])
            T.equal(step.actions[0].text.indexOf("(could not start)") >= 0, true)
            T.deepEqual(step.state.failedPaths, [])
            T.equal(Saves.savePending(step.state, cfg), true)
            step = dirDone(step.state, cfg, "", { exitCode: 1 })
            T.deepEqual(step.state.failedPaths, [cfg], "asked once, tried once")
            // A maker that succeeds serializes the newest: no second run.
            step = request(request(step.state, cfg).state, cfg)
            step = dirDone(step.state, cfg, "2")
            T.deepEqual(ops(step), ["startWrite"])
            T.deepEqual(ops(Saves.finished(step.state, true, "exit 0", [])), [])
        })

        Qt.exit(T.report("private saves"))
    }
}
