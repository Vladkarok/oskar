import QtQml
import "../Config.js" as Config
import "../PrivateSaves.js" as Saves
import "harness.js" as T

QtObject {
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
            T.equal(step.actions[0].command[3], "oskar-private-write")
            T.equal(step.actions[0].command[4], "/c")
            T.equal(step.actions[0].command[5], "2")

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

        Qt.exit(T.report("private saves"))
    }
}
