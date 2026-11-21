
// The keymap-share scheduler: one run at a time, launched for a
// generation, the wish consumed on success; the retry ladder and the
// reply classes that end a run; the connection reset. Run with
// tools/run-tests.sh — no compositor, no display.
import QtQml
import "../ShareQueue.js" as ShareQueue
import "harness.js" as T

QtObject {
    // A run launched for `generation` from a fresh scheduler.
    function running(generation) {
        return ShareQueue.acked(ShareQueue.initial(), generation).state
    }

    // Feed `count` ordinary failures into the run; returns the last verdict.
    function failTimes(state, count, reply) {
        var v = { state: state, action: "none" }
        for (var i = 0; i < count; i++)
            v = ShareQueue.verdict(v.state, false, reply || "err share timed out")
        return v
    }

    Component.onCompleted: {
        T.test("an acknowledged generation launches a run for itself", function () {
            var out = ShareQueue.acked(ShareQueue.initial(), 3)
            T.equal(out.start, true)
            T.equal(out.state.running, true)
            T.equal(out.state.launched, 3)
            T.equal(out.state.wished, 3)
        })

        T.test("zero, negative and already-shared generations launch nothing", function () {
            T.equal(ShareQueue.acked(ShareQueue.initial(), 0).start, false)
            T.equal(ShareQueue.acked(ShareQueue.initial(), -1).start, false)
            var shared = ShareQueue.verdict(running(3), true, "").state
            T.equal(ShareQueue.acked(shared, 3).start, false)
        })

        T.test("a newer generation mid-run only updates the wish", function () {
            var mid = ShareQueue.acked(running(1), 2)
            T.equal(mid.start, false, "no second run while one is in flight")
            T.equal(mid.state.running, true)
            T.equal(mid.state.launched, 1, "the running run keeps its own target")
            T.equal(mid.state.wished, 2)
        })

        T.test("success shares what the run launched, and consumes the wish", function () {
            // Success must leave: shared 1, helper at 2, nothing running,
            // nothing retrying.
            var state = ShareQueue.acked(running(1), 2).state
            var done = ShareQueue.verdict(state, true, "")
            T.equal(done.state.shared, 1, "only what this run launched is shared")
            T.equal(done.action, "start", "the pending generation is scheduled now")
            T.equal(done.state.running, true)
            T.equal(done.state.launched, 2)
            T.equal(done.log, null)
            // And the scheduled run completes the sequence.
            var second = ShareQueue.verdict(done.state, true, "")
            T.equal(second.state.shared, 2)
            T.equal(second.action, "none")
            T.equal(second.state.running, false)
        })

        T.test("a failed run keeps its generation and the wish for the retry", function () {
            var state = ShareQueue.acked(running(1), 2).state
            var failed = ShareQueue.verdict(state, false, "err share timed out")
            T.equal(failed.action, "retry")
            T.equal(ShareQueue.RETRY_DELAY_MS, 400, "the ladder's spacing")
            T.equal(failed.state.running, true, "the retry still owns the run")
            T.equal(failed.state.launched, 1)
            T.equal(failed.state.wished, 2)
            T.equal(failed.state.shared, 0)
            T.equal(failed.state.attempts, 1)
            T.equal(failed.log, null, "a retried failure is not said yet")
        })

        T.test("a wish older than what is shared never launches", function () {
            // The panel's fallback paths can replay stale acks: a
            // generation at or below what is already shared is no work.
            var state = ShareQueue.verdict(running(5), true, "").state
            T.equal(state.shared, 5)
            var stale = ShareQueue.acked(state, 3)
            T.equal(stale.start, false)
            T.equal(stale.state.wished, 5, "the wish never regresses")
        })

        // ---- the ladder ----

        T.test("five failures are retried; the sixth gives the run up", function () {
            // The first run plus five retries: every failure up to the
            // fifth arms the retry, the sixth ends the run loudly.
            var state = running(4)
            for (var i = 1; i <= 5; i++) {
                var v = ShareQueue.verdict(state, false, "err share timed out")
                T.equal(v.action, "retry", "failure " + i + " is retried")
                T.equal(v.state.attempts, i)
                T.equal(v.state.running, true)
                state = v.state
            }
            var last = ShareQueue.verdict(state, false, "err share timed out")
            T.equal(last.action, "giveUp")
            T.equal(last.state.running, false, "the scheduler's slot is released")
            T.equal(last.state.launched, 0)
            T.equal(last.state.wished, 4, "the wish stays")
            T.equal(last.state.shared, 0)
            T.equal(last.state.attempts, 0, "the ladder restarts for the next run")
            T.equal(last.log.level, "error")
            T.equal(last.log.text, "[oskar] could not give the compositor the published"
                + " keymap (err share timed out, five attempts): the seat is"
                + " carrying two keymaps and a client's layout group will"
                + " reset on every focus change (decisions §35).")
        })

        T.test("after a give-up the next acknowledged generation launches afresh", function () {
            var given = failTimes(running(1), 6)
            T.equal(given.action, "giveUp")
            var next = ShareQueue.acked(given.state, 2)
            T.equal(next.start, true)
            T.equal(next.state.launched, 2)
            T.equal(ShareQueue.verdict(next.state, false, "err x").state.attempts, 1,
                "the fresh run climbs the ladder from the bottom")
        })

        T.test("success resets the ladder", function () {
            var climbed = failTimes(running(1), 3)
            T.equal(climbed.state.attempts, 3)
            var done = ShareQueue.verdict(climbed.state, true, "")
            T.equal(done.state.attempts, 0)
            T.equal(done.state.shared, 1)
        })

        T.test("a scheduled follow-up run starts at the bottom of the ladder", function () {
            var state = ShareQueue.acked(failTimes(running(1), 4).state, 2).state
            var done = ShareQueue.verdict(state, true, "")
            T.equal(done.action, "start")
            T.equal(done.state.attempts, 0)
        })

        // ---- refusals that end a run differently ----

        T.test("no seat backend holds the run: owned, not retried, said once", function () {
            var state = ShareQueue.acked(failTimes(running(1), 2).state, 2).state
            var v = ShareQueue.verdict(state, false, "err no seat backend")
            T.equal(v.action, "hold")
            T.equal(v.state.running, true, "no later generation launches another run")
            T.equal(v.state.launched, 1)
            T.equal(v.state.wished, 2)
            T.equal(v.state.attempts, 0)
            T.equal(v.log.level, "warn")
            T.equal(v.log.text, "[oskar] the published keymap is not shared: the"
                + " helper has no seat backend")
            T.equal(ShareQueue.acked(v.state, 3).start, false,
                "a held run blocks new launches until the connection resets")
        })

        T.test("a helper shutting down holds the run until the reset", function () {
            var v = ShareQueue.verdict(failTimes(running(1), 1).state, false, "err shutting down")
            T.equal(v.action, "hold")
            T.equal(v.state.running, true)
            T.equal(v.state.launched, 1)
            T.equal(v.state.attempts, 0)
            T.equal(v.log.level, "log")
            T.equal(v.log.text,
                "[oskar] the helper is shutting down; the share waits for the next one")
        })

        T.test("a user keymap that cannot be restored gives up at once", function () {
            var state = ShareQueue.acked(failTimes(running(1), 2).state, 2).state
            var v = ShareQueue.verdict(state, false, "err user keymap not restorable")
            T.equal(v.action, "giveUp")
            T.equal(v.state.running, false)
            T.equal(v.state.launched, 0)
            T.equal(v.state.wished, 2, "the wish stays")
            T.equal(v.state.attempts, 0)
            T.equal(v.log.level, "warn")
            T.equal(v.log.text, "[oskar] the published keymap is not shared: the"
                + " compositor's kb_file is not an absolute path, and the helper"
                + " would not be able to put it back")
        })

        T.test("any other refusal climbs the ladder", function () {
            var v = ShareQueue.verdict(running(1), false, "err compositor refused")
            T.equal(v.action, "retry")
            T.equal(v.state.attempts, 1)
            var empty = ShareQueue.verdict(running(1), false, "")
            T.equal(empty.action, "retry", "a failure without a reply text is ordinary")
        })

        // ---- a run the scheduler no longer owns ----

        T.test("a verdict for a run the scheduler no longer owns is a no-op", function () {
            // A connection reset ended it: neither a success nor a failure
            // may restart retries the reset cancelled or mark anything shared.
            var reset = ShareQueue.connectionReset(running(3))
            ;[true, false].forEach(function (ok) {
                var v = ShareQueue.verdict(reset, ok, ok ? "" : "err share timed out")
                T.equal(v.action, "none")
                T.equal(v.log, null)
                T.equal(v.state.running, false)
                T.equal(v.state.shared, 0)
            })
            ;["err no seat backend", "err shutting down",
              "err user keymap not restorable"].forEach(function (reply) {
                T.equal(ShareQueue.verdict(reset, false, reply).action, "none", reply)
            })
        })

        T.test("an unowned verdict clears a ladder an abandoned launch left", function () {
            // A launch that could not be written abandons the run without
            // touching the ladder; a stray verdict then lands on no run.
            var climbed = failTimes(running(1), 3).state
            var abandoned = ShareQueue.runAbandoned(climbed)
            T.equal(abandoned.attempts, 3, "abandoning a launch leaves the count")
            var v = ShareQueue.verdict(abandoned, false, "err share timed out")
            T.equal(v.action, "none")
            T.equal(v.state.attempts, 0)
        })

        // ---- connection reset ----

        T.test("a connection reset forgets everything, the shared generation too", function () {
            // A restarted helper counts its installs from one again, so the
            // generation last shared can repeat: a reset that kept it would
            // let the once-per-generation guard skip a keymap the compositor
            // has never seen from this helper.
            var state = ShareQueue.verdict(running(5), true, "").state
            state = ShareQueue.acked(state, 6).state
            state = failTimes(state, 2).state
            var reset = ShareQueue.connectionReset(state)
            T.deepEqual(reset, ShareQueue.initial())
            var again = ShareQueue.acked(reset, 5)
            T.equal(again.start, true, "the repeated generation is shared again")
        })

        T.test("a reset during a held run lets the next helper's ack launch", function () {
            var held = ShareQueue.verdict(running(1), false, "err no seat backend").state
            var after = ShareQueue.acked(ShareQueue.connectionReset(held), 1)
            T.equal(after.start, true)
        })

        // ---- displacement ----

        T.test("a displaced share voids the record and keeps the run", function () {
            var state = ShareQueue.verdict(running(2), true, "").state
            var d = ShareQueue.displaced(state)
            T.equal(d.shared, 0)
            T.equal(ShareQueue.acked(d, 2).start, true, "the same generation is shared again")
            var mid = ShareQueue.displaced(failTimes(running(3), 2).state)
            T.equal(mid.running, true)
            T.equal(mid.launched, 3)
            T.equal(mid.attempts, 2, "the ladder of a run in flight stays")
        })

        Qt.exit(T.report("share queue"))
    }
}
