// The dwell state machine, a pure seam. Hover a cap for D milliseconds
// and it types — press+release as one click — with a second threshold
// that opens the hold-column menu for caps that carry one. Everything
// timing-shaped is decided here against an INJECTED clock, so the host
// suite can pin it (tests/dwell.qml, the HoldColumn.js discipline):
// the QML side only delivers enter/move/leave events, runs the deadline
// timer, and maps the returned action onto the same press paths a physical
// click takes. Run with tools/run-tests.sh — no compositor, no display.
import QtQml
import "../Dwell.js" as Dwell
import "../HoldColumn.js" as HoldColumn
import "harness.js" as T

QtObject {
    Component.onCompleted: {
        // ---- the delay pair's bounds ----

        T.test("the delay default sits inside its designed window", function () {
            // 400 ms is faster than a deliberate pause, 2000 ms slower than
            // anyone would wait; ~800 reads as "rest", not "brush". Off by
            // default either way — the setting is the user's opt-in.
            T.equal(Dwell.DELAY_DEFAULT_MS >= Dwell.DELAY_MIN_MS, true)
            T.equal(Dwell.DELAY_DEFAULT_MS <= Dwell.DELAY_MAX_MS, true)
            T.equal(Dwell.DELAY_MIN_MS, 400)
            T.equal(Dwell.DELAY_MAX_MS, 2000)
            T.equal(Dwell.DELAY_DEFAULT_MS, 800)
        })

        T.test("delayFor clamps a stray value into the window", function () {
            // The QML boundary hands the machine whatever the merged config
            // produced; validation owns the FILE, this owns the timer.
            T.equal(Dwell.delayFor(650), 650)
            T.equal(Dwell.delayFor(10), 400)
            T.equal(Dwell.delayFor(60000), 2000)
            T.equal(Dwell.delayFor("not a number"), 800)
            T.equal(Dwell.delayFor(undefined), 800)
            T.equal(Dwell.delayFor(812.6), 813)
        })

        T.test("the menu window scales with dwell delay above the hold threshold floor", function () {
            T.equal(Dwell.MENU_WINDOW_MS, HoldColumn.HOLD_THRESHOLD_MS)
            // 400ms * 0.6 = 240 -> floored at HOLD_THRESHOLD_MS (320)
            T.equal(Dwell.menuWindowFor(400), HoldColumn.HOLD_THRESHOLD_MS)
            T.equal(Dwell.menuDelayFor(10), 400 + HoldColumn.HOLD_THRESHOLD_MS)
            // 800ms * 0.6 = 480
            T.equal(Dwell.menuWindowFor(800), 480)
            T.equal(Dwell.menuDelayFor(800), 1280)
            // 1400ms * 0.6 = 840
            T.equal(Dwell.menuWindowFor(1400), 840)
            // Chrome and command caps dwell at 1.5x typing delay
            T.equal(Dwell.chromeDelayFor(800), 1200)
            T.equal(Dwell.capDelayFor({ key: "page" }, 800), 1200)
            T.equal(Dwell.capDelayFor({ chr: "q" }, 800), 800)
        })

        // ---- the machine: two thresholds, one injected clock ----
        //
        // Fixtures drive the clock by hand: t0 is whenever the caller says
        // it is, and every tick names its own now. Nothing in the module
        // reads Date.now() — that absence is what makes this a seam.

        var DELAY = 800
        var MENU = Dwell.menuDelayFor(DELAY)

        T.test("a rest under the delay types nothing", function () {
            var s = Dwell.enter(5000, DELAY, MENU, false)
            T.equal(Dwell.tick(s, 5000 + 799).action, "none")
            T.equal(s.phase, "armed")
        })

        T.test("the delay fires at exactly its boundary", function () {
            // >=, not >: the deadline the timer fires on IS the type.
            var s = Dwell.enter(0, DELAY, MENU, false)
            var at = Dwell.tick(s, DELAY)
            T.equal(at.action, "press")
            T.equal(at.state.phase, "done")
        })

        T.test("a cap without a column types once and never repeats", function () {
            // Dwell is click-shaped. Repeat belongs to a key held down
            // at the compositor, and a dwell press+release is over
            // when it is over — resting
            // on an ordinary letter must not machine-gun it. The fired
            // state is the RETURNED one; the machine never mutates in
            // place.
            var s = Dwell.enter(0, DELAY, MENU, false)
            var fired = Dwell.tick(s, DELAY)
            T.equal(fired.action, "press")
            var after = Dwell.tick(fired.state, DELAY + 1)
            T.equal(after.action, "none")
            T.equal(after.state.phase, "done")
            T.equal(Dwell.tick(fired.state, DELAY + 60000).action, "none")
        })

        T.test("a column cap marks ready at delay without double-typing, then opens menu at menuDelay", function () {
            // Dwell v2 (D3): resting on a column cap reaches "pending" at delay
            // without typing the base letter yet; leaving commits the base once,
            // while continuing to rest opens the hold strip cleanly (never "eé").
            var s = Dwell.enter(0, DELAY, MENU, true)
            var ready = Dwell.tick(s, DELAY)
            T.equal(ready.action, "ready")
            T.equal(ready.state.phase, "pending")
            T.equal(Dwell.tick(ready.state, MENU - 1).action, "none")
            var opened = Dwell.tick(ready.state, MENU)
            T.equal(opened.action, "menu")
            T.equal(opened.state.phase, "done")
        })

        T.test("the pending phase keeps its own deadline from the enter, not the ready tick", function () {
            var s = Dwell.enter(100, DELAY, MENU, true)
            var ready = Dwell.tick(s, 100 + DELAY)
            T.equal(ready.action, "ready")
            var late = Dwell.tick(ready.state, 100 + MENU + 250)
            T.equal(late.action, "menu")
            T.equal(Dwell.tick(late.state, 100 + MENU + 500).action, "none")
        })

        // ---- cancellation ----

        T.test("leaving before the delay cancels the rest", function () {
            var s = Dwell.enter(0, DELAY, MENU, true)
            var left = Dwell.leave(s)
            T.equal(left.action, "cancel")
            // And the cancelled state is inert: a late timer tick — the
            // QML side's leave stops the timer, but the machine does not
            // trust that — types nothing. The dead state is the one the
            // cancel CARRIES.
            T.equal(left.state, null)
            T.equal(Dwell.tick(left.state, DELAY).action, "none")
        })

        T.test("leaving during pending commits the base cap and cancels the menu arm", function () {
            var s = Dwell.enter(0, DELAY, MENU, true)
            var ready = Dwell.tick(s, DELAY)
            var left = Dwell.leave(ready.state)
            T.equal(left.action, "commit")
            T.equal(left.state, null)
            T.equal(Dwell.tick(left.state, MENU).action, "none")
        })

        T.test("leaving an idle or finished machine is none", function () {
            T.equal(Dwell.leave(null).action, "none")
            var s = Dwell.enter(0, DELAY, MENU, false)
            var done = Dwell.tick(s, DELAY)
            T.equal(Dwell.leave(done.state).action, "none")
        })

        T.test("a move inside the cap neither cancels nor restarts the dwell", function () {
            // The decision the ticket left to design, pinned: cancel-on-
            // LEAVE, not cancel-on-move. A trembling pointer — the exact
            // user dwell is for — must be able to rest on a key while its
            // hand shakes; only leaving the cap's hit area cancels. The
            // move event stays in the API so the seam can say so.
            var s = Dwell.enter(0, DELAY, MENU, false)
            T.equal(Dwell.move(s, 100).action, "none")
            T.equal(Dwell.move(s, 400).action, "none")
            // The move did not restart the clock: the ORIGINAL deadline
            // still fires, and the fired state is the returned one.
            var fired = Dwell.tick(s, DELAY)
            T.equal(fired.action, "press")
            // Had the clock restarted at a move, a 500 ms move would push
            // the deadline to 500+DELAY; the true deadline is the enter's,
            // so the rest fires long before that.
            var moved = Dwell.enter(0, DELAY, MENU, false)
            Dwell.move(moved, 500)
            T.equal(Dwell.tick(moved, DELAY - 1).action, "none")
            var firedMoved = Dwell.tick(moved, 500 + DELAY - 1)
            T.equal(firedMoved.action, "press")
            T.equal(Dwell.tick(firedMoved.state, 500 + DELAY).action, "none")
        })

        T.test("re-entering after a fired rest arms a fresh dwell", function () {
            // Dwell typing is rest-after-rest: leave, come back, and the
            // delay starts over. The machine is one cap's current rest,
            // not a session.
            var s = Dwell.enter(0, DELAY, MENU, false)
            Dwell.tick(s, DELAY)
            var again = Dwell.enter(4000, DELAY, MENU, false)
            T.equal(again.phase, "armed")
            T.equal(Dwell.tick(again, 4000 + DELAY - 1).action, "none")
            T.equal(Dwell.tick(again, 4000 + DELAY).action, "press")
        })

        T.test("a null state is inert under every event", function () {
            T.equal(Dwell.tick(null, 99999).action, "none")
            T.equal(Dwell.move(null, 5).action, "none")
        })

        T.test("progress is the affordance's fraction, not a state", function () {
            // The underline the cap draws is progress toward the type —
            // never a second "unavailable/dim" reading. The machine states
            // that as a number: 0 at enter, half at half the delay, full
            // at the deadline, and full afterwards too (a completed rest
            // is not an error state).
            var s = Dwell.enter(0, DELAY, MENU, true)
            T.equal(Dwell.progress(s, 0), 0)
            T.equal(Dwell.progress(s, DELAY / 2), 0.5)
            T.equal(Dwell.progress(s, DELAY), 1)
            T.equal(Dwell.progress(s, MENU + 5), 1)
            T.equal(Dwell.progress(null, 100), 0)
        })

        // ---- the re-arm interval: one function for the remaining time ----
        //
        // The wiring re-arms the deadline timer for the REMAINING time
        // against the absolute deadline. Which deadline a phase waits
        // for is the machine's own fact (nextArmMs restates tick's two
        // comparisons, once, instead of duplicating the arithmetic per
        // caller), and the wiring only delivers. The fixtures use the
        // leg's own shape: an 800 delay, an 1120 menu window.

        T.test("nextArmMs answers the ms to the phase's own deadline, from the enter", function () {
            // Armed waits for the type deadline, spent for the menu
            // deadline — both anchored on the ENTER (t0), never on the
            // fire: a late delivery still waits exactly the designed
            // window. 750ms into an 800ms delay leaves 50; 1050 into the
            // 1120 menu leaves 70.
            var s = Dwell.enter(0, DELAY, MENU, true)
            T.equal(Dwell.nextArmMs(s, 750), 50)
            var ready = Dwell.tick(s, DELAY)
            T.equal(ready.action, "ready")
            T.equal(Dwell.nextArmMs(ready.state, MENU - 70), 70)
            // A nonzero enter keeps the same arithmetic — elapsed is
            // always measured from t0, not from zero.
            var late = Dwell.enter(1000, DELAY, MENU, true)
            T.equal(Dwell.nextArmMs(late, 1000 + 750), 50)
        })

        T.test("nextArmMs is floored at 1: a crossed deadline still owes one delivery", function () {
            // The answer is a timer interval, so it is never 0 and never
            // negative. A deadline already reached at the moment of asking
            // (remaining 0) or already passed (remaining negative — the
            // double-crossing case below) still owes exactly one more
            // tick to notice the crossing, and 1ms is the soonest rest.
            var s = Dwell.enter(0, DELAY, MENU, true)
            T.equal(Dwell.nextArmMs(s, DELAY), 1)
            T.equal(Dwell.nextArmMs(s, DELAY + 400), 1)
            var spent = Dwell.tick(s, DELAY).state
            T.equal(Dwell.nextArmMs(spent, MENU), 1)
            T.equal(Dwell.nextArmMs(spent, MENU + 500), 1)
        })

        T.test("dead and finished states answer null: no next arm exists", function () {
            // The wiring drops the state on leave; a stray call on the
            // dead state (or a finished one — both crossings consumed)
            // must not look like a timing value. null says "nothing to
            // arm" and cannot be confused with an interval.
            T.equal(Dwell.nextArmMs(null, 99999), null)
            var done = Dwell.tick(Dwell.enter(0, DELAY, MENU, false), DELAY)
            T.equal(done.state.phase, "done")
            T.equal(Dwell.nextArmMs(done.state, DELAY + 5), null)
            var fired = Dwell.tick(Dwell.enter(0, DELAY, MENU, true), DELAY)
            var opened = Dwell.tick(fired.state, MENU)
            T.equal(opened.state.phase, "done")
            T.equal(Dwell.nextArmMs(opened.state, MENU + 1), null)
        })

        T.test("a double-crossing delivery still converges: ready then 1ms then menu", function () {
            var s = Dwell.enter(0, DELAY, MENU, true)
            var first = Dwell.tick(s, MENU + 80)
            T.equal(first.action, "ready")
            T.equal(first.state.phase, "pending")
            T.equal(Dwell.nextArmMs(first.state, MENU + 80), 1)
            var second = Dwell.tick(first.state, MENU + 81)
            T.equal(second.action, "menu")
            T.equal(second.state.phase, "done")
            T.equal(Dwell.nextArmMs(second.state, MENU + 81), null)
        })

        // ---- eligibility: which caps dwell at all ----

        T.test("a character cap dwells; a gated keyboard dwells nothing", function () {
            // inputReady is the existing disabled discipline: a cap that
            // cannot type has no press path, and a dwell is a press.
            // Readiness is checked at enter AND the wiring
            // re-checks at fire — the machine itself only guards entry.
            T.equal(Dwell.eligible({ chr: "q", xkb: "AD01" }, false, true), true)
            T.equal(Dwell.eligible({ chr: "q", xkb: "AD01" }, false, false), false)
            // Space is a character cap (its fixed label is the panel's
            // own, its chr is a real space): dwell has to type the most
            // common key on the board.
            T.equal(Dwell.eligible(
                { chr: " ", label: "", w: 4.5, xkb: "SPCE" }, false, true), true)
        })

        T.test("emoji search dwells character caps, BackSpace, Escape, and command caps locally (D5)", function () {
            T.equal(Dwell.eligible({ chr: "q", xkb: "AD01" }, true, true), true)
            T.equal(Dwell.eligible({ chr: "q", xkb: "AD01" }, true, false), true)
            T.equal(Dwell.eligible({ key: "BackSpace", label: "⌫" }, true, false), true)
            T.equal(Dwell.eligible({ key: "Escape", label: "Esc" }, true, false), true)
            T.equal(Dwell.eligible({ key: "Return", label: "Enter" }, true, true), false)
            T.equal(Dwell.eligible({ key: "Left", label: "←" }, true, true), false)
        })

        T.test("sticky modifiers dwell-press exactly like a click", function () {
            // A dwell on Shift latches Shift, precisely what a click
            // does — applyModifierEvent's click event, lock upgrades
            // included where the reducer allows.
            var clickable = ["ctrl", "alt", "logo", "altgr", "shift"]
            for (var i = 0; i < clickable.length; i++) {
                T.equal(Dwell.eligible(
                    { key: clickable[i], label: "mod" }, false, true), true)
            }
        })

        T.test("keysym caps dwell: they are input, not chrome", function () {
            // BackSpace, Enter, Tab, the arrows — the nav caps exist
            // because they are pointer-unreachable; for a dwell user
            // they are the whole point.
            var keysyms = ["BackSpace", "Return", "Tab", "Left", "Right",
                "Up", "Down", "Delete", "Home", "End"]
            for (var i = 0; i < keysyms.length; i++) {
                T.equal(Dwell.eligible(
                    { key: keysyms[i], label: keysyms[i] }, false, true), true)
            }
        })

        T.test("command caps dwell even when disconnected; null/spacer/unavailable never dwell (§54 amended)", function () {
            var commands = ["close", "page", "emoji", "fn", "caps"]
            for (var i = 0; i < commands.length; i++) {
                T.equal(Dwell.eligible(
                    { key: commands[i], label: commands[i] }, false, true), true)
                T.equal(Dwell.eligible(
                    { key: commands[i], label: commands[i] }, false, false), true)
            }
            T.equal(Dwell.eligible(null, false, true), false)
            T.equal(Dwell.eligible({ spacer: true, w: 1 }, false, true), false)
            T.equal(Dwell.eligible(
                { chr: "\u2603", unavailable: true, xkb: "AB11" }, false, true),
                false)
        })

        T.test("chromeStep latches on physical press, active-while-hovered, and resets cleanly on delegate reuse", function () {
            var ctx = { active: true, hovered: true, canTrigger: true, delayMs: 1200 }
            // Turning dwell ON while pointer is already resting latches instead
            // of arming (prevents Dwell switch from turning itself back off).
            var act = Dwell.chromeStep(Dwell.chromeInitial(), "active", ctx)
            T.equal(act.op, "cancel")
            T.equal(act.state.latched, true)
            T.equal(act.state.armed, false)
            // Leave clears latch; re-enter arms.
            var left = Dwell.chromeStep(act.state, "hover",
                { active: true, hovered: false, canTrigger: true, delayMs: 1200 })
            T.equal(left.state.latched, false)
            var armed = Dwell.chromeStep(left.state, "hover", ctx)
            T.equal(armed.op, "arm")
            T.equal(armed.ms, 1200)
            // Physical press latches so release (canTrigger -> true) does not
            // re-arm and double-fire while pointer stays parked.
            var pressed = Dwell.chromeStep(armed.state, "press", ctx)
            T.equal(pressed.op, "cancel")
            T.equal(pressed.state.latched, true)
            var released = Dwell.chromeStep(pressed.state, "canTrigger", ctx)
            T.equal(released.op, "none")
            T.equal(released.state.armed, false)
            // Delegate reuse under hover resets stale latch and re-arms cleanly.
            var reused = Dwell.chromeStep(pressed.state, "reset", ctx)
            T.equal(reused.op, "arm")
            T.equal(reused.state.latched, false)
            // Fire triggers once and latches until leave.
            var fired = Dwell.chromeStep(reused.state, "fire", ctx)
            T.equal(fired.op, "fire")
            T.equal(fired.state.latched, true)
            T.equal(Dwell.chromeStep(fired.state, "fire", ctx).op, "cancel")
        })

        Qt.exit(T.report("dwell"))
    }
}
