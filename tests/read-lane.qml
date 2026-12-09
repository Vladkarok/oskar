// The one-shot read lane: one run at a time on one Process, a request
// during a run kills it and waits for the exit, the killed (retired) run's
// output is never delivered, and the request that waited is handed back
// on that exit — never re-armed inline (decisions §107). Run with
// tools/run-tests.sh — no compositor, no display.
import QtQml
import "../ReadLane.js" as ReadLane
import "harness.js" as T

QtObject {
    function ops(actions) {
        return actions.map(function (a) { return a.op })
    }

    // A lane with one run in flight that has reported started.
    function running(tag) {
        var s = ReadLane.request(ReadLane.initial(), tag, false).state
        return ReadLane.started(s, s.run)
    }

    Component.onCompleted: {
        T.test("a request on an idle lane starts one run", function () {
            var step = ReadLane.request(ReadLane.initial(), "a", false)
            T.deepEqual(ops(step.actions), ["start"])
            T.equal(step.actions[0].run, 1)
            T.equal(step.actions[0].tag, "a")
            T.equal(ReadLane.busy(step.state, true), true)
        })

        T.test("the live run's exit delivers its output under its tag", function () {
            var s = running("a")
            var step = ReadLane.exited(s, s.run, 0, "text")
            T.deepEqual(step.actions, [{ op: "answer", tag: "a", exitCode: 0, text: "text" }])
            T.equal(ReadLane.busy(step.state, false), false)
        })

        T.test("a request during a run kills it and queues, starting nothing", function () {
            var s = running("a")
            var step = ReadLane.request(s, "b", true)
            T.deepEqual(ops(step.actions), ["kill"])
            T.equal(step.state.retiring, true)
            T.equal(ReadLane.busy(step.state, true), true)
        })

        T.test("requests during the kill window queue only, and the newest wins", function () {
            var s = ReadLane.request(running("a"), "b", true).state
            var step = ReadLane.request(s, "c", true)
            T.deepEqual(step.actions, [])
            var exit = ReadLane.exited(step.state, step.state.run, 9, "")
            T.deepEqual(exit.actions, [{ op: "redrive", tag: "c" }])
        })

        T.test("the retired run's output is never delivered", function () {
            var s = ReadLane.request(running("a"), "b", true).state
            var step = ReadLane.exited(s, s.run, 0, "stale clipboard bytes")
            T.equal(step.actions.filter(function (a) { return a.op === "answer" }).length, 0)
            T.equal(JSON.stringify(step).indexOf("stale clipboard bytes"), -1)
        })

        T.test("the queued request is handed back on the retired exit, once", function () {
            var s = ReadLane.request(running("a"), "b", true).state
            var step = ReadLane.exited(s, s.run, 9, "")
            T.deepEqual(step.actions, [{ op: "redrive", tag: "b" }])
            T.equal(ReadLane.busy(step.state, false), false)
            // The re-drive is the caller's next request: it starts a fresh run.
            var again = ReadLane.request(step.state, "b", false)
            T.deepEqual(ops(again.actions), ["start"])
            T.equal(again.actions[0].run, s.run + 1)
        })

        T.test("a killed process is never re-armed inline", function () {
            // Neither the request that killed nor any request in the kill
            // window may start: the Process is reusable only after the
            // retired exit lands.
            var s = running("a")
            var all = []
            for (var i = 0; i < 4; i++) {
                var step = ReadLane.request(s, "r" + i, true)
                all = all.concat(ops(step.actions))
                s = step.state
            }
            T.equal(all.indexOf("start"), -1)
            T.deepEqual(all, ["kill"])
        })

        T.test("a retire without a queued request reports the retired exit", function () {
            var s = ReadLane.retire(running("a"), true).state
            var step = ReadLane.exited(s, s.run, 9, "x")
            T.deepEqual(step.actions, [{ op: "retired" }])
        })

        T.test("retiring an unstarted run either kills it or abandons it", function () {
            var s = ReadLane.request(ReadLane.initial(), "a", false).state
            var kill = ReadLane.retire(s, true)
            T.deepEqual(ops(kill.actions), ["kill"])
            T.equal(kill.state.retiring, true)
            var stop = ReadLane.retire(s, false)
            T.deepEqual(ops(stop.actions), ["stop"])
            T.equal(ReadLane.busy(stop.state, true), false)
            // An exit that still arrives for the abandoned run says nothing.
            T.deepEqual(ReadLane.exited(stop.state, s.run, 0, "late").actions, [])
        })

        T.test("retiring an idle or already retiring lane does nothing", function () {
            T.deepEqual(ReadLane.retire(ReadLane.initial(), true).actions, [])
            var s = ReadLane.retire(running("a"), true).state
            T.deepEqual(ReadLane.retire(s, true).actions, [])
        })

        T.test("watchdog expiry reports the live run's tag and kills nothing itself", function () {
            var s = running("a")
            var step = ReadLane.timedOut(s, s.run)
            T.deepEqual(step.actions, [{ op: "timedOut", tag: "a" }])
            T.equal(step.state.retiring, false)
        })

        T.test("watchdog expiry for a retired, settled or older run is ignored", function () {
            var s = running("a")
            T.deepEqual(ReadLane.timedOut(ReadLane.retire(s, true).state, s.run).actions, [])
            T.deepEqual(ReadLane.timedOut(ReadLane.exited(s, s.run, 0, "").state, s.run).actions, [])
            T.deepEqual(ReadLane.timedOut(s, s.run - 1).actions, [])
        })

        T.test("an aborted run is killed but stays live and is still answered", function () {
            var s = running("a")
            var step = ReadLane.abort(s)
            T.deepEqual(ops(step.actions), ["kill"])
            T.equal(step.state.retiring, false)
            T.equal(ReadLane.busy(step.state, true), true)
            T.deepEqual(ReadLane.exited(step.state, s.run, 137, "").actions,
                [{ op: "answer", tag: "a", exitCode: 137, text: "" }])
            // A request while the aborted run lingers retires it as usual.
            var req = ReadLane.request(step.state, "b", true)
            T.deepEqual(ops(req.actions), ["kill"])
            T.equal(req.state.retiring, true)
            T.deepEqual(ReadLane.abort(ReadLane.initial()).actions, [])
            T.deepEqual(ReadLane.abort(req.state).actions, [])
        })

        T.test("an exit for another run is ignored", function () {
            var s = running("a")
            T.deepEqual(ReadLane.exited(s, s.run + 1, 0, "x").actions, [])
            T.deepEqual(ReadLane.exited(ReadLane.initial(), 0, 0, "x").actions, [])
        })

        T.test("a run whose Process stopped without an exit no longer blocks", function () {
            // The host passes the Process's own running fact: a live run
            // whose Process is gone (a spawn that failed) is not busy, and
            // the next request starts at once.
            var s = running("a")
            T.equal(ReadLane.busy(s, false), false)
            var step = ReadLane.request(s, "b", false)
            T.deepEqual(ops(step.actions), ["start"])
            T.equal(step.actions[0].tag, "b")
        })

        T.test("the kill window holds even if the Process looks stopped", function () {
            var s = ReadLane.retire(running("a"), true).state
            T.equal(ReadLane.busy(s, false), true)
            T.deepEqual(ReadLane.request(s, "b", false).actions, [])
        })

        T.test("the group kill names the process group, or falls back to a signal", function () {
            T.deepEqual(ReadLane.killCommand(4242), ["kill", "-9", "--", "-4242"])
            T.equal(ReadLane.killCommand(0), null)
            T.equal(ReadLane.killCommand(undefined), null)
        })

        T.test("spawn failure settles the live run immediately as exit -1", function () {
            var s = ReadLane.request(ReadLane.initial(), "snap-1", false).state
            var failed = ReadLane.spawnFailed(s, s.run)
            T.deepEqual(failed.actions, [{ op: "answer", tag: "snap-1", exitCode: -1, text: "" }])
            T.equal(ReadLane.busy(failed.state, false), false)
            // Stale runs ignore spawnFailed; a retiring run settles cleanly so the lane cannot wedge.
            T.deepEqual(ReadLane.spawnFailed(failed.state, s.run).actions, [])
            var retiring = ReadLane.retire(running("snap-2"), true).state
            var retiredFail = ReadLane.spawnFailed(retiring, retiring.run)
            T.deepEqual(retiredFail.actions, [{ op: "retired" }])
            T.equal(ReadLane.busy(retiredFail.state, false), false)
        })

        Qt.exit(T.report("read lane"))
    }
}
