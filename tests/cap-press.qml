// One press on a cap, replayed as whole sequences: press, threshold,
// release, lost grab, rest, entry rest, and the folds from outside. The
// reducer is pure (CapPress.js); the keyboard only runs the actions it
// returns, so what each sequence sends — and what it never sends — is
// pinned here. Run with tools/run-tests.sh — no compositor, no display.
import QtQml
import "../CapPress.js" as CapPress
import "../Dwell.js" as Dwell
import "../HoldColumn.js" as HoldColumn
import "harness.js" as T

QtObject {
    Component.onCompleted: {
        var DELAY = 800
        var MENU = Dwell.menuDelayFor(DELAY)
        var HOLD = HoldColumn.HOLD_THRESHOLD_MS

        // Fixtures in the shapes the keyboard really hands over: a
        // main-page cap whose position carries levels 3-4, a plain letter
        // whose position carries none, and the delegates as opaque tokens.
        function columnCap() { return { chr: "3", chrShift: "№", xkb: "AE03" } }
        function letterCap() { return { chr: "й", chrShift: "Й", xkb: "AD01" } }
        function richColumn() {
            return [{ level: 3, text: "§" }, { level: 4, text: "₴" }]
        }
        var capA = { name: "delegate A" }
        var capB = { name: "delegate B" }
        var entryA = { name: "entry card A" }

        function facts(over) {
            var f = {
                profile: "mouse",
                dwellEnabled: false,
                searchMode: false,
                inputReady: true,
                delayMs: DELAY,
                columnFor: function (cap) {
                    return cap && cap.xkb === "AE03" ? richColumn() : []
                },
                menuOpen: false,
                menuDelegate: null
            }
            for (var k in over) f[k] = over[k]
            return f
        }
        function dwellFacts(over) {
            var f = facts({ dwellEnabled: true })
            for (var k in over) f[k] = over[k]
            return f
        }
        // What a menu that opened over `delegate` looks like to the next
        // event: HoldMenu owns it, the reducer reads it as a fact.
        function menuFacts(delegate, over) {
            var f = facts({ menuOpen: true, menuDelegate: delegate })
            for (var k in over) f[k] = over[k]
            return f
        }

        // The actions without the delegate/cap payloads, for terse
        // sequence assertions; the payloads are checked where they carry
        // the decision.
        function kinds(result) {
            var out = []
            for (var i = 0; i < result.actions.length; i++) {
                var a = result.actions[i]
                out.push(a.timer ? a.type + ":" + a.timer : a.type)
            }
            return out
        }
        function sends(result) {
            var out = []
            for (var i = 0; i < result.actions.length; i++) {
                var t = result.actions[i].type
                if (t === "typeCap" || t === "releaseKey" || t === "special"
                        || t === "pickEntry")
                    out.push(t)
            }
            return out
        }
        function action(result, type) {
            for (var i = 0; i < result.actions.length; i++)
                if (result.actions[i].type === type) return result.actions[i]
            return null
        }

        // ---- plain click ----

        T.test("a plain click on a columnless cap types on press, lifts on release", function () {
            var s = CapPress.initial()
            var p = CapPress.press(s, letterCap(), capA, facts({}))
            T.deepEqual(kinds(p), ["disarm:dwell", "typeCap"])
            T.equal(CapPress.holdPending(p.state), false)
            var r = CapPress.release(p.state, letterCap(), capA, true, true,
                facts({}), 100)
            T.deepEqual(kinds(r), ["releaseKey"])
            T.equal(r.consumed, false)
        })

        T.test("a column cap's click before the threshold sends the pair at the release", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            T.deepEqual(sends(p), [])
            T.deepEqual(action(p, "arm"), { type: "arm", timer: "hold", ms: HOLD })
            T.equal(CapPress.holdPending(p.state), true)
            var r = CapPress.release(p.state, columnCap(), capA, true, true,
                facts({}), 100)
            T.deepEqual(kinds(r), ["disarm:hold", "typeCap", "releaseKey"])
            T.equal(action(r, "typeCap").cap.xkb, "AE03")
            T.equal(r.consumed, true)
            T.equal(CapPress.holdPending(r.state), false)
        })

        T.test("key caps act on press; close is left to the click", function () {
            var bs = CapPress.press(CapPress.initial(),
                { key: "BackSpace", label: "⌫" }, capA, facts({}))
            T.deepEqual(sends(bs), ["special"])
            var shift = CapPress.press(CapPress.initial(),
                { key: "shift", label: "Shift" }, capA, facts({}))
            T.deepEqual(sends(shift), ["special"])
            var close = CapPress.press(CapPress.initial(),
                { key: "close", label: "x" }, capA, facts({}))
            T.deepEqual(sends(close), [])
            // A modifier's click is self-contained: its release lifts
            // nothing; a keysym cap's release lifts its key.
            T.deepEqual(sends(CapPress.release(shift.state,
                { key: "shift", label: "Shift" }, capA, true, true, facts({}), 0)), [])
            T.deepEqual(sends(CapPress.release(bs.state,
                { key: "BackSpace", label: "⌫" }, capA, true, true, facts({}), 0)),
                ["releaseKey"])
        })

        T.test("a cap that could not type starts nothing at the press", function () {
            T.deepEqual(kinds(CapPress.press(CapPress.initial(), columnCap(), capA,
                facts({ inputReady: false }))), ["disarm:dwell"])
            T.deepEqual(kinds(CapPress.press(CapPress.initial(),
                { chr: "☃", unavailable: true, xkb: "AB11" }, capA, facts({}))),
                ["disarm:dwell"])
        })

        T.test("panel controls and commands stay live while the helper is not ready", function () {
            var notReady = facts({ inputReady: false })
            var live = ["caps", "fn", "page", "emoji"]
            for (var i = 0; i < live.length; i++) {
                var p = CapPress.press(CapPress.initial(),
                    { key: live[i], label: live[i] }, capA, notReady)
                T.deepEqual(kinds(p), ["disarm:dwell", "special"])
                T.equal(action(p, "special").cap.key, live[i])
            }
            // What reaches the protocol stays gated: a modifier latch and
            // a keysym cap start nothing.
            T.deepEqual(kinds(CapPress.press(CapPress.initial(),
                { key: "shift", label: "Shift" }, capA, notReady)),
                ["disarm:dwell"])
            T.deepEqual(kinds(CapPress.press(CapPress.initial(),
                { key: "BackSpace", label: "⌫" }, capA, notReady)),
                ["disarm:dwell"])
            // An unavailable mark refuses whatever the readiness.
            T.deepEqual(kinds(CapPress.press(CapPress.initial(),
                { key: "page", label: "&123", unavailable: true }, capA,
                notReady)), ["disarm:dwell"])
        })

        T.test("a release is never gated: a key down before the gate still lifts", function () {
            var r = CapPress.release(CapPress.initial(), letterCap(), capA, true,
                false, facts({ inputReady: false }), 0)
            T.deepEqual(sends(r), ["releaseKey"])
        })

        // ---- hold to menu and pick ----

        T.test("holding past the threshold opens the menu; that release sends nothing", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            var t = CapPress.tick(p.state, "hold", facts({}), HOLD)
            T.equal(t.actions.length, 1)
            T.equal(action(t, "openMenu").cap.xkb, "AE03")
            T.equal(action(t, "openMenu").delegate, capA)
            T.equal(CapPress.holdPending(t.state), false)
            var r = CapPress.release(t.state, columnCap(), capA, true, true,
                menuFacts(capA), HOLD + 50)
            T.deepEqual(kinds(r), [])
            T.equal(r.consumed, true)
        })

        T.test("a hold whose column vanished stays pending, and its release types", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            var gone = facts({ columnFor: function () { return [] } })
            var t = CapPress.tick(p.state, "hold", gone, HOLD)
            T.deepEqual(kinds(t), [])
            T.equal(CapPress.holdPending(t.state), true)
            T.deepEqual(sends(CapPress.release(t.state, columnCap(), capA, true,
                true, gone, HOLD + 10)), ["typeCap", "releaseKey"])
        })

        T.test("a threshold with nothing held is inert", function () {
            T.deepEqual(kinds(CapPress.tick(CapPress.initial(), "hold", facts({}), 0)), [])
        })

        // ---- release outside, and the lost grab ----

        T.test("mouse: a deferred hold's release types wherever the button comes up", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            var r = CapPress.release(p.state, columnCap(), capA, false, false,
                facts({}), 100)
            T.deepEqual(sends(r), ["typeCap", "releaseKey"])
        })

        T.test("touch: a lift outside the cap cancels the deferred press", function () {
            var touch = facts({ profile: "touch" })
            var p = CapPress.press(CapPress.initial(), letterCap(), capA, touch)
            T.equal(CapPress.holdPending(p.state), true)
            var r = CapPress.release(p.state, letterCap(), capA, false, false,
                touch, 100)
            T.deepEqual(kinds(r), ["disarm:hold"])
            T.equal(r.consumed, true)
            var inside = CapPress.release(p.state, letterCap(), capA, true, true,
                touch, 100)
            T.deepEqual(sends(inside), ["typeCap", "releaseKey"])
        })

        T.test("readiness dropping before the release types nothing", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            var r = CapPress.release(p.state, columnCap(), capA, true, true,
                facts({ inputReady: false }), 100)
            T.deepEqual(sends(r), [])
            T.equal(r.consumed, true)
        })

        T.test("another delegate's release does not spend the hold", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            var r = CapPress.release(p.state, letterCap(), capB, true, true,
                facts({}), 100)
            T.equal(r.consumed, false)
            T.deepEqual(sends(r), ["releaseKey"])
            T.equal(CapPress.holdPending(r.state), true)
        })

        T.test("a lost grab types nothing for a hold and folds its menu", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            var c = CapPress.cancel(p.state, columnCap(), capA, facts({}))
            T.deepEqual(kinds(c), ["disarm:dwell", "disarm:hold", "closeMenu"])
            T.equal(c.consumed, true)
            var menu = CapPress.cancel(CapPress.initial(), columnCap(), capA,
                menuFacts(capA))
            T.deepEqual(kinds(menu), ["disarm:dwell", "disarm:hold", "closeMenu"])
            // A press-typing cap's lost grab lifts its key.
            var plain = CapPress.cancel(CapPress.initial(), letterCap(), capB,
                menuFacts(capA))
            T.deepEqual(kinds(plain), ["disarm:dwell", "releaseKey"])
            T.equal(plain.consumed, false)
        })

        // ---- the one defer decision ----

        T.test("mouse defers only a ready, non-searching character cap with a column", function () {
            var f = facts({})
            T.equal(CapPress.defers(columnCap(), f), true)
            T.equal(CapPress.defers(letterCap(), f), false)
            T.equal(CapPress.defers(columnCap(), facts({ searchMode: true })), false)
            T.equal(CapPress.defers(columnCap(), facts({ inputReady: false })), false)
            T.equal(CapPress.defers(null, f), false)
            T.equal(CapPress.defers({ chr: "q" }, f), false)
            T.equal(CapPress.defers({ chr: "☃", unavailable: true,
                xkb: "AE03" }, f), false)
            T.equal(CapPress.defers({ spacer: true, w: 1 }, f), false)
            T.equal(CapPress.defers(columnCap(),
                facts({ columnFor: function () { return null } })), false)
        })

        T.test("mouse keeps the exact &123 glyph caps, key caps and Space on press", function () {
            var f = facts({ columnFor: function () { return richColumn() } })
            T.equal(CapPress.defers({ chr: "£", xkb: "AB11", baseLvl: 5,
                exact: true, level3: true }, f), false)
            T.equal(CapPress.defers({ chr: "§", xkb: "AE03", baseLvl: 3 }, f),
                false)
            T.equal(CapPress.defers({ key: "shift", label: "Shift" }, f), false)
            T.equal(CapPress.defers({ key: "BackSpace", label: "⌫" }, f), false)
            T.equal(CapPress.defers({ key: "Escape", label: "esc" }, f), false)
            T.equal(CapPress.defers({ chr: " ", label: "", w: 4.5, xkb: "SPCE" }, f),
                false)
        })

        T.test("dwell mode defers nothing in the mouse profile: the dwell is the click", function () {
            T.equal(CapPress.defers(columnCap(), facts({ dwellEnabled: true })), false)
            var p = CapPress.press(CapPress.initial(), columnCap(), capA,
                facts({ dwellEnabled: true }))
            T.deepEqual(sends(p), ["typeCap"])
        })

        T.test("touch source deferral: every character cap types at the lift", function () {
            var touch = facts({ profile: "touch" })
            T.equal(CapPress.defers(letterCap(), touch), true)
            T.equal(CapPress.defers(columnCap(), touch), true)
            T.equal(CapPress.defers({ chr: "£", xkb: "AB11", baseLvl: 5,
                exact: true, level3: true }, touch), true)
            // A leftover dwell setting does not veto the touch rule.
            T.equal(CapPress.defers(letterCap(),
                facts({ profile: "touch", dwellEnabled: true })), true)
            // Repeat is the point of key caps and Space.
            T.equal(CapPress.defers({ key: "BackSpace", label: "⌫" }, touch), false)
            T.equal(CapPress.defers({ key: "shift", label: "Shift" }, touch), false)
            T.equal(CapPress.defers({ chr: " ", label: "", w: 4.5, xkb: "SPCE" },
                touch), false)
            // The moment gates.
            T.equal(CapPress.defers(letterCap(),
                facts({ profile: "touch", inputReady: false })), false)
            T.equal(CapPress.defers(letterCap(),
                facts({ profile: "touch", searchMode: true })), false)
            T.equal(CapPress.defers({ chr: "☃", unavailable: true,
                xkb: "AB11" }, touch), false)
            T.equal(CapPress.defers({ spacer: true, w: 1 }, touch), false)
            T.equal(CapPress.defers(null, touch), false)
        })

        T.test("a columnless touch hold stays pending past the threshold, then types", function () {
            var touch = facts({ profile: "touch" })
            var p = CapPress.press(CapPress.initial(), letterCap(), capA, touch)
            var t = CapPress.tick(p.state, "hold", touch, HOLD)
            T.deepEqual(kinds(t), [])
            T.deepEqual(sends(CapPress.release(t.state, letterCap(), capA, true,
                true, touch, HOLD + 200)), ["typeCap", "releaseKey"])
        })

        // ---- dwell: type, menu, entry ----

        T.test("the dwell gate: the setting AND a profile with hover", function () {
            T.equal(CapPress.dwellArms(facts({ dwellEnabled: true })), true)
            T.equal(CapPress.dwellArms(facts({ dwellEnabled: false })), false)
            T.equal(CapPress.dwellArms(facts({ dwellEnabled: true, profile: "touch" })), false)
            T.equal(CapPress.dwellArms(facts({ dwellEnabled: true, profile: undefined })), true)
            T.deepEqual(kinds(CapPress.enter(CapPress.initial(), letterCap(), capA,
                facts({ dwellEnabled: true, profile: "touch" }), 0)), ["disarm:dwell"])
        })

        T.test("dwell type: a rest types once at the delay, press and release", function () {
            var e = CapPress.enter(CapPress.initial(), letterCap(), capA, dwellFacts({}), 0)
            T.deepEqual(kinds(e), ["disarm:dwell", "arm:dwell", "fill"])
            T.deepEqual(action(e, "fill"), { type: "fill", delegate: capA, ms: DELAY })
            var fire = CapPress.tick(e.state, "dwell", dwellFacts({}), DELAY)
            T.deepEqual(kinds(fire), ["stopFill", "typeCap", "releaseKey"])
            // Done: a later stray delivery types nothing and arms nothing.
            T.deepEqual(kinds(CapPress.tick(fire.state, "dwell", dwellFacts({}),
                DELAY + 60000)), [])
            // The leave then ends it.
            var left = CapPress.leave(fire.state, capA)
            T.deepEqual(kinds(left), ["stopFill", "disarm:dwell"])
            T.equal(left.state.rest, null)
        })

        T.test("dwell to menu: column cap defers base until leave or opens menu with base entry (no eé bug)", function () {
            var f = dwellFacts({})
            var e = CapPress.enter(CapPress.initial(), columnCap(), capA, f, 0)
            var ready = CapPress.tick(e.state, "dwell", f, DELAY)
            // At DELAY: enters pending + fillReady WITHOUT typing base yet.
            T.deepEqual(kinds(ready), ["arm:dwell", "fillReady"])
            T.equal(action(ready, "arm").ms, MENU - DELAY)
            // H1 regression: Qt delivers capB.onEntered BEFORE capA.onExited on
            // touching caps. Moving directly from pending capA to capB must
            // STILL commit capA's base letter before arming capB.
            var moveDirect = CapPress.enter(ready.state, letterCap(), capB, f, DELAY + 50)
            T.deepEqual(kinds(moveDirect), ["typeCap", "releaseKey", "stopFill", "disarm:dwell", "arm:dwell", "fill"])
            T.equal(action(moveDirect, "typeCap").cap.xkb, columnCap().xkb)
            // Follow-up leave(capA) is then a harmless no-op (no double-type).
            T.deepEqual(kinds(CapPress.leave(moveDirect.state, capA, f)), [])
            // Leaving during pending commits the base cap once.
            var committed = CapPress.leave(ready.state, capA, f)
            T.deepEqual(kinds(committed), ["stopFill", "disarm:dwell", "typeCap", "releaseKey"])
            // Continuing to rest until MENU opens the strip with includeBase: true
            // and NEVER emits a stray base keystroke.
            var menu = CapPress.tick(ready.state, "dwell", f, MENU)
            T.deepEqual(kinds(menu), ["stopFill", "disarm:dwell", "disarm:hold", "openMenu"])
            T.equal(action(menu, "openMenu").delegate, capA)
            T.equal(action(menu, "openMenu").includeBase, true)
            T.equal(menu.state.rest, null)
            T.equal(menu.state.hold, null)
            // D10 diagonal approach grace: entering a neighbour cap within
            // MENU_APPROACH_GRACE_MS does NOT fold the menu or arm the neighbour.
            var menuOpenF = dwellFacts({ menuOpen: true, menuDelegate: capA })
            var clipped = CapPress.enter(menu.state, letterCap(), capB, menuOpenF, MENU + 100)
            T.deepEqual(kinds(clipped), [])
            // Past grace window, entering a neighbour folds the menu and arms.
            var pastGrace = CapPress.enter(menu.state, letterCap(), capB, menuOpenF,
                MENU + Dwell.MENU_APPROACH_GRACE_MS + 1)
            T.deepEqual(kinds(pastGrace), ["disarm:dwell", "closeMenu", "arm:dwell", "fill"])
        })

        T.test("a menu deadline after the column vanished ends the rest quietly", function () {
            var e = CapPress.enter(CapPress.initial(), columnCap(), capA, dwellFacts({}), 0)
            var fire = CapPress.tick(e.state, "dwell", dwellFacts({}), DELAY)
            var gone = dwellFacts({ columnFor: function () { return [] } })
            var menu = CapPress.tick(fire.state, "dwell", gone, MENU)
            T.deepEqual(kinds(menu), ["stopFill", "disarm:dwell"])
            T.equal(menu.state.hold, null)
        })

        T.test("leaving before the delay types nothing; a stray leave changes nothing", function () {
            var e = CapPress.enter(CapPress.initial(), letterCap(), capA, dwellFacts({}), 0)
            T.deepEqual(kinds(CapPress.leave(e.state, capB)), [])
            var left = CapPress.leave(e.state, capA)
            T.equal(left.state.rest, null)
            T.deepEqual(kinds(CapPress.tick(left.state, "dwell", dwellFacts({}), DELAY)), [])
        })

        T.test("a rest that cannot type at the delay ends and sends nothing", function () {
            var e = CapPress.enter(CapPress.initial(), letterCap(), capA, dwellFacts({}), 0)
            var gated = CapPress.tick(e.state, "dwell", dwellFacts({ inputReady: false }), DELAY)
            T.deepEqual(sends(gated), [])
            T.equal(gated.state.rest, null)
        })

        T.test("command caps dwell at 1.5x delay with leave-before-rearm latch; emoji search dwells locally", function () {
            var e = CapPress.enter(CapPress.initial(), letterCap(), capB,
                dwellFacts({ menuOpen: true, menuDelegate: capA }), 0)
            T.deepEqual(kinds(e), ["disarm:dwell", "closeMenu", "arm:dwell", "fill"])
            // Command cap dwells at 1.5x delay even when inputReady is false.
            var cmd = { key: "page", label: "&123" }
            var cEnter = CapPress.enter(CapPress.initial(), cmd, capA,
                dwellFacts({ inputReady: false }), 0)
            T.equal(action(cEnter, "arm").ms, Dwell.chromeDelayFor(DELAY))
            var cFire = CapPress.tick(cEnter.state, "dwell",
                dwellFacts({ inputReady: false }), Dwell.chromeDelayFor(DELAY))
            T.deepEqual(sends(cFire), ["special"])
            // Latched until leave — AND survives row rebuilds ("rows") even if
            // the Repeater recreates the delegate (H2: prevents &123/Fn loop).
            var rebuilt = CapPress.invalidate(cFire.state, "rows")
            var newDelegate = { name: "recreated page delegate" }
            var blockedAfterRebuild = CapPress.enter(rebuilt.state, cmd, newDelegate,
                dwellFacts({ inputReady: false }), Dwell.chromeDelayFor(DELAY) + 50)
            T.deepEqual(kinds(blockedAfterRebuild), ["disarm:dwell"])
            // Leaving the recreated delegate to empty space clears the latch.
            var leftRecreated = CapPress.leave(blockedAfterRebuild.state, newDelegate,
                dwellFacts({ inputReady: false }))
            T.equal(leftRecreated.state.latchedKey, null)
            T.equal(leftRecreated.state.latchedDelegate, null)
            // Moving onto a different cap clears the latch and arms normally.
            var otherCap = CapPress.enter(rebuilt.state, letterCap(), capB,
                dwellFacts({}), Dwell.chromeDelayFor(DELAY) + 80)
            T.equal(action(otherCap, "arm").ms, DELAY)
            var left = CapPress.leave(cFire.state, capA, dwellFacts({ inputReady: false }))
            var rearmed = CapPress.enter(left.state, cmd, capA,
                dwellFacts({ inputReady: false }), Dwell.chromeDelayFor(DELAY) + 100)
            T.equal(action(rearmed, "arm").ms, Dwell.chromeDelayFor(DELAY))
            // Emoji search dwells letters and BackSpace locally (no hold column).
            var sEnter = CapPress.enter(CapPress.initial(), columnCap(), capA,
                dwellFacts({ searchMode: true, inputReady: false }), 0)
            T.equal(action(sEnter, "arm").ms, DELAY)
            var sFire = CapPress.tick(sEnter.state, "dwell",
                dwellFacts({ searchMode: true, inputReady: false }), DELAY)
            T.deepEqual(sends(sFire), ["typeCap"])
        })

        T.test("a dwelled Shift latches, then locks on a second dwell after leave (D2)", function () {
            var shift = { key: "shift", label: "Shift" }
            var e1 = CapPress.enter(CapPress.initial(), shift, capA,
                dwellFacts({ modifierStateFor: function () { return "idle" } }), 0)
            var f1 = CapPress.tick(e1.state, "dwell",
                dwellFacts({ modifierStateFor: function () { return "idle" } }), DELAY)
            T.deepEqual(sends(f1), ["special"])
            T.equal(!!action(f1, "special").lockShift, false)
            var left = CapPress.leave(f1.state, capA, dwellFacts({}))
            var e2 = CapPress.enter(left.state, shift, capA,
                dwellFacts({ modifierStateFor: function () { return "latched" } }), DELAY + 100)
            var f2 = CapPress.tick(e2.state, "dwell",
                dwellFacts({ modifierStateFor: function () { return "latched" } }), DELAY * 2 + 100)
            T.equal(action(f2, "special").lockShift, true)
            var bs = { key: "BackSpace", label: "⌫" }
            var e3 = CapPress.enter(CapPress.initial(), bs, capA, dwellFacts({}), 0)
            T.deepEqual(sends(CapPress.tick(e3.state, "dwell", dwellFacts({}), DELAY)),
                ["special", "releaseKey"])
        })

        T.test("a physical press supersedes a rest: dwell and click never double-type", function () {
            var e = CapPress.enter(CapPress.initial(), letterCap(), capA, dwellFacts({}), 0)
            var p = CapPress.press(e.state, letterCap(), capA, dwellFacts({}))
            T.deepEqual(kinds(p), ["stopFill", "disarm:dwell", "typeCap"])
            T.equal(p.state.rest, null)
        })

        T.test("a release still on the cap re-arms the rest; touch never does", function () {
            var p = CapPress.press(CapPress.initial(), letterCap(), capA, dwellFacts({}))
            var r = CapPress.release(p.state, letterCap(), capA, true, true,
                dwellFacts({}), 500)
            T.deepEqual(kinds(r), ["releaseKey", "disarm:dwell", "arm:dwell", "fill"])
            T.equal(r.state.rest.clock.t0, 500)
            var off = CapPress.release(p.state, letterCap(), capA, true, false,
                dwellFacts({}), 500)
            T.deepEqual(kinds(off), ["releaseKey"])
            var touch = CapPress.release(CapPress.initial(),
                { key: "BackSpace", label: "⌫" }, capA, true, true,
                dwellFacts({ profile: "touch" }), 500)
            T.deepEqual(kinds(touch), ["releaseKey"])
        })

        T.test("a click on a toggle is this visit's act: no rest arms until the pointer leaves", function () {
            var toggles = ["page", "emoji", "fn", "caps", "ctrl", "alt", "altgr",
                "logo", "shift"]
            for (var i = 0; i < toggles.length; i++) {
                var cap = { key: toggles[i], label: toggles[i] }
                var p = CapPress.press(CapPress.initial(), cap, capA, dwellFacts({}))
                T.deepEqual(sends(p), ["special"])
                T.equal(p.state.latchedKey, cap.key)
                var r = CapPress.release(p.state, cap, capA, true, true,
                    dwellFacts({}), 100)
                T.equal(action(r, "arm"), null)
                T.equal(r.state.rest, null)
                // Leaving ends the visit; the next one rests as usual.
                var left = CapPress.leave(r.state, capA, dwellFacts({}))
                T.equal(left.state.latchedKey, null)
                var again = CapPress.enter(left.state, cap, capA, dwellFacts({}), 200)
                T.equal(action(again, "arm").ms, Dwell.capDelayFor(cap, DELAY))
            }
        })

        T.test("a toggle that rebuilds its own row on the press arms nothing on the new cap", function () {
            // The press destroys the delegate, so no release ever arrives:
            // the latch has to be standing before the rows go.
            var toggles = ["page", "fn"]
            for (var i = 0; i < toggles.length; i++) {
                var cap = { key: toggles[i], label: toggles[i] }
                var p = CapPress.press(CapPress.initial(), cap, capA, dwellFacts({}))
                var rebuilt = CapPress.invalidate(p.state, "rows")
                var e = CapPress.enter(rebuilt.state, cap, capB, dwellFacts({}), 50)
                T.equal(action(e, "arm"), null)
                T.equal(e.state.rest, null)
                var left = CapPress.leave(e.state, capB, dwellFacts({}))
                T.equal(!!action(CapPress.enter(left.state, cap, capB,
                    dwellFacts({}), 100), "arm"), true)
            }
        })

        T.test("drifting off a held toggle and back still ends in one act", function () {
            // The leave clears the press's latch, so the release sets its own.
            var ctrl = { key: "ctrl", label: "Ctrl" }
            var p = CapPress.press(CapPress.initial(), ctrl, capA, dwellFacts({}))
            var left = CapPress.leave(p.state, capA, dwellFacts({}))
            var r = CapPress.release(left.state, ctrl, capA, true, true,
                dwellFacts({}), 100)
            T.equal(action(r, "arm"), null)
            T.equal(r.state.latchedKey, "ctrl")
            // Released off the cap there is no visit left to end.
            var off = CapPress.release(left.state, ctrl, capA, false, false,
                dwellFacts({}), 100)
            T.equal(off.state.latchedKey, null)
        })

        T.test("Shift clicked, left and rested on again still locks", function () {
            var shift = { key: "shift", label: "Shift" }
            var latched = dwellFacts({ modifierStateFor: function () { return "latched" } })
            var p = CapPress.press(CapPress.initial(), shift, capA, dwellFacts({}))
            var r = CapPress.release(p.state, shift, capA, true, true, latched, 50)
            var left = CapPress.leave(r.state, capA, latched)
            var e = CapPress.enter(left.state, shift, capA, latched, 100)
            var fire = CapPress.tick(e.state, "dwell", latched, 100 + DELAY)
            T.equal(action(fire, "special").lockShift, true)
        })

        T.test("letters, Space, Backspace and Enter still click and rest", function () {
            var caps = [letterCap(), columnCap(), { label: "", xkb: "SPCE" },
                { key: "BackSpace", label: "⌫" }, { key: "Return", label: "⏎" }]
            for (var i = 0; i < caps.length; i++) {
                var p = CapPress.press(CapPress.initial(), caps[i], capA, dwellFacts({}))
                T.equal(p.state.latchedDelegate, null)
                T.equal(p.state.latchedKey, null)
                var r = CapPress.release(p.state, caps[i], capA, true, true,
                    dwellFacts({}), 100)
                T.equal(action(r, "arm").ms, DELAY)
            }
        })

        T.test("a click latches nothing where no rest can arm", function () {
            var ctrl = { key: "ctrl", label: "Ctrl" }
            var off = CapPress.press(CapPress.initial(), ctrl, capA, facts({}))
            T.equal(off.state.latchedKey, null)
            var touch = CapPress.press(CapPress.initial(), ctrl, capA,
                dwellFacts({ profile: "touch" }))
            T.equal(touch.state.latchedKey, null)
        })

        T.test("entry dwell: a rest on a menu entry picks it once, menu untouched", function () {
            var entry = { level: 3, text: "§" }
            var f = dwellFacts({ menuOpen: true, menuDelegate: capA })
            var e = CapPress.enterEntry(CapPress.initial(), entry, entryA, f, 0)
            T.deepEqual(kinds(e), ["disarm:dwell", "arm:dwell", "fill"])
            T.deepEqual(kinds(CapPress.tick(e.state, "dwell", f, DELAY - 1)),
                ["arm:dwell"])
            var fire = CapPress.tick(e.state, "dwell", f, DELAY)
            T.deepEqual(kinds(fire), ["stopFill", "disarm:dwell", "pickEntry"])
            T.equal(action(fire, "pickEntry").entry, entry)
            T.equal(fire.state.rest, null)
            // D6 post-pick stationary guard: newly revealed cap underneath does
            // not arm until pointer moves >= POST_PICK_MOVE_PX px.
            var suppressed = CapPress.enter(fire.state, letterCap(), capB,
                dwellFacts({}), DELAY + 10)
            T.deepEqual(kinds(suppressed), ["disarm:dwell"])
            var m1 = CapPress.pointerMoved(suppressed.state, 100, 100)
            T.equal(m1.cleared, false)
            var m2 = CapPress.pointerMoved(m1.state, 103, 102)
            T.equal(m2.cleared, false)
            var m3 = CapPress.pointerMoved(m2.state, 107, 100)
            T.equal(m3.cleared, true)
            var armed = CapPress.enter(m3.state, letterCap(), capB,
                dwellFacts({}), DELAY + 50)
            T.deepEqual(kinds(armed), ["disarm:dwell", "arm:dwell", "fill"])
            // Seeded notePickAt (covers click picks too) clears immediately
            // when entering another cap >= POST_PICK_MOVE_PX away (H4).
            var clicked = CapPress.notePickAt(CapPress.initial(), 200, 150, dwellFacts({}))
            var stillParked = CapPress.enter(clicked, letterCap(), capB,
                dwellFacts({}), DELAY + 60, { x: 202, y: 151 })
            T.deepEqual(kinds(stillParked), ["disarm:dwell"])
            var jumpedFar = CapPress.enter(clicked, letterCap(), capB,
                dwellFacts({}), DELAY + 70, { x: 250, y: 150 })
            T.deepEqual(kinds(jumpedFar), ["disarm:dwell", "arm:dwell", "fill"])
        })

        T.test("entry dwell refuses where the pick would, and re-targets on a new enter", function () {
            var entry = { level: 3, text: "§" }
            T.deepEqual(kinds(CapPress.enterEntry(CapPress.initial(), entry, entryA,
                facts({}), 0)), ["disarm:dwell"])
            T.deepEqual(kinds(CapPress.enterEntry(CapPress.initial(), entry, entryA,
                dwellFacts({ inputReady: false }), 0)), ["disarm:dwell"])
            T.deepEqual(kinds(CapPress.enterEntry(CapPress.initial(), entry, entryA,
                dwellFacts({ searchMode: true }), 0)), ["disarm:dwell"])
            T.deepEqual(kinds(CapPress.enterEntry(CapPress.initial(), null, entryA,
                dwellFacts({}), 0)), ["disarm:dwell"])
            var a = CapPress.enterEntry(CapPress.initial(), entry, entryA, dwellFacts({}), 0)
            var b = CapPress.enterEntry(a.state, { level: 4, text: "₴" },
                capB, dwellFacts({}), 350)
            T.deepEqual(kinds(b), ["stopFill", "disarm:dwell", "arm:dwell", "fill"])
            T.deepEqual(sends(CapPress.tick(b.state, "dwell", dwellFacts({}),
                350 + DELAY - 1)), [])
            T.deepEqual(sends(CapPress.tick(b.state, "dwell", dwellFacts({}),
                350 + DELAY)), ["pickEntry"])
            // Readiness dropping during the rest: the pick is refused.
            var gated = CapPress.tick(a.state, "dwell", dwellFacts({ inputReady: false }), DELAY)
            T.deepEqual(sends(gated), [])
        })

        // ---- the early timer fire ----

        T.test("an early delivery re-arms for the remaining time, for both deadlines", function () {
            var f = dwellFacts({})
            var e = CapPress.enter(CapPress.initial(), columnCap(), capA, f, 0)
            // Measured live: 782ms into an 800ms rest.
            var early = CapPress.tick(e.state, "dwell", f, 782)
            T.deepEqual(kinds(early), ["arm:dwell"])
            T.equal(action(early, "arm").ms, DELAY - 782)
            var ready = CapPress.tick(early.state, "dwell", f, DELAY)
            T.deepEqual(kinds(ready), ["arm:dwell", "fillReady"])
            var earlyMenu = CapPress.tick(ready.state, "dwell", f, MENU - 9)
            T.deepEqual(kinds(earlyMenu), ["arm:dwell"])
            T.equal(action(earlyMenu, "arm").ms, 9)
            T.equal(action(CapPress.tick(earlyMenu.state, "dwell", f, MENU), "openMenu")
                .delegate, capA)
        })

        T.test("a late delivery past both deadlines still converges: ready, 1ms, menu", function () {
            var f = dwellFacts({})
            var e = CapPress.enter(CapPress.initial(), columnCap(), capA, f, 0)
            var ready = CapPress.tick(e.state, "dwell", f, MENU + 50)
            T.equal(action(ready, "arm").ms, 1)
            T.deepEqual(kinds(ready), ["arm:dwell", "fillReady"])
            T.equal(!!action(CapPress.tick(ready.state, "dwell", f, MENU + 51), "openMenu"),
                true)
        })

        // ---- folds from outside ----

        T.test("rows rebuilt under a hold: the key is released and the hold is gone", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            var inv = CapPress.invalidate(p.state, "rows")
            T.deepEqual(kinds(inv), ["disarm:hold", "disarm:dwell", "releaseKey"])
            T.equal(CapPress.holdPending(inv.state), false)
            // The threshold after the rebuild opens nothing.
            T.deepEqual(kinds(CapPress.tick(inv.state, "hold", facts({}), HOLD)), [])
        })

        T.test("a row rebuild releases any held key, even with nothing pending", function () {
            var inv = CapPress.invalidate(CapPress.initial(), "rows")
            T.equal(action(inv, "releaseKey") !== null, true)
            T.equal(action(inv, "closeMenu"), null)
        })

        T.test("rows rebuilt under a rest: it dies with its delegate", function () {
            var e = CapPress.enter(CapPress.initial(), letterCap(), capA, dwellFacts({}), 0)
            var inv = CapPress.invalidate(e.state, "rows")
            T.equal(inv.state.rest, null)
            T.deepEqual(action(inv, "stopFill"), { type: "stopFill", delegate: capA })
            T.deepEqual(kinds(CapPress.tick(inv.state, "dwell", dwellFacts({}), DELAY)), [])
        })

        T.test("search mode armed under a hold folds hold, menu and rest", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            var inv = CapPress.invalidate(p.state, "search")
            T.deepEqual(kinds(inv), ["disarm:hold", "closeMenu", "disarm:dwell"])
            T.equal(CapPress.holdPending(inv.state), false)
            // The release after it can only lift what the press sent:
            // nothing was typed, and nothing is typed now.
            var r = CapPress.release(inv.state, columnCap(), capA, true, true,
                facts({ searchMode: true }), 100)
            T.equal(r.consumed, false)
            T.equal(action(r, "typeCap"), null)
        })

        T.test("caps facts changed: the menu and the rest fold, a pending hold stays", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            var inv = CapPress.invalidate(p.state, "facts")
            T.deepEqual(kinds(inv), ["closeMenu", "disarm:dwell"])
            T.equal(CapPress.holdPending(inv.state), true)
            T.deepEqual(sends(CapPress.release(inv.state, columnCap(), capA, true,
                true, facts({}), 100)), ["typeCap", "releaseKey"])
        })

        T.test("closing folds everything; a rest-only fold leaves the hold", function () {
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, facts({}))
            T.deepEqual(kinds(CapPress.invalidate(p.state, "closing")),
                ["disarm:hold", "closeMenu", "disarm:dwell"])
            var rest = CapPress.invalidate(p.state, "rest")
            T.deepEqual(kinds(rest), ["disarm:dwell"])
            T.equal(CapPress.holdPending(rest.state), true)
        })

        // ---- press-to-chord dispatch & single-source classification ----

        T.test("actsOnClick agrees with keyActsOnPress across all cap kinds", function () {
            T.equal(CapPress.actsOnClick({ key: "close" }), true)
            for (var k in { page: 1, emoji: 1, fn: 1, caps: 1, shift: 1, BackSpace: 1 })
                T.equal(CapPress.actsOnClick({ key: k }), false, k)
            T.equal(CapPress.actsOnClick({ xkb: "AD01" }), false)
        })

        T.test("resolveTypeCap handles searchMode interception and dual &123 Shift-Layer chords", function () {
            var sr = CapPress.resolveTypeCap(letterCap(), {
                searchMode: true, searchChar: "Q", shiftActive: true,
                isAlphabetic: true, configureStamp: 3
            })
            T.deepEqual(sr, [
                { op: "sound" },
                { op: "searchChar" },
                { op: "searchInput", action: "char", text: "Q" }
            ])
            T.deepEqual(CapPress.resolveTypeCap(letterCap(), { searchMode: true, searchChar: "" }), [])

            var dual = {
                xkb: "AE01", baseLvl: 5, level3: false,
                xkbShift: "AE02", chrShift: "1", slvl: 7, shiftLevel3: true
            }
            var baseAct = CapPress.resolveTypeCap(dual, {
                searchMode: false, shiftActive: false, isAlphabetic: false, configureStamp: 4
            })
            T.equal(baseAct[1].event.position, "AE01")
            T.equal(baseAct[1].event.level5, true)
            T.equal(baseAct[1].event.level3Position, "")
            T.equal(baseAct[1].event.exact, true)

            var shiftAct = CapPress.resolveTypeCap(dual, {
                searchMode: false, shiftActive: true, isAlphabetic: false, configureStamp: 4
            })
            T.equal(shiftAct[1].event.position, "AE02")
            T.equal(shiftAct[1].event.level5, true)
            T.equal(shiftAct[1].event.altgr, true)
            T.equal(shiftAct[1].event.level3Position, "LVL3")
            T.equal(shiftAct[1].event.exact, true)

            var deadSearch = CapPress.resolveTypeCap({ xkb: "AE12", chr: "\u00b4", deadBaseSym: "dead_acute" }, {
                searchMode: true, searchChar: "\u00b4", searchDeadSym: "dead_acute",
                shiftActive: false, isAlphabetic: false, configureStamp: 4
            })
            T.deepEqual(deadSearch, [
                { op: "sound" },
                { op: "searchChar" },
                { op: "searchInput", action: "dead", text: "dead_acute" }
            ])
        })

        T.test("resolveHoldEntry builds exact press+release with LVL3 and guards readiness/search", function () {
            T.deepEqual(CapPress.resolveHoldEntry(columnCap(), { level: 3 }, {
                inputReady: false, searchMode: false, isAlphabetic: true, configureStamp: 2
            }), [])
            T.deepEqual(CapPress.resolveHoldEntry(columnCap(), { level: 3 }, {
                inputReady: true, searchMode: true, isAlphabetic: true, configureStamp: 2
            }), [])
            var act = CapPress.resolveHoldEntry(columnCap(), { level: 4 }, {
                inputReady: true, searchMode: false, isAlphabetic: true, configureStamp: 2
            })
            T.deepEqual(act.map(function (a) { return a.op }), ["sound", "modifierEvent", "modifierEvent"])
            T.equal(act[1].event.position, columnCap().xkb)
            T.equal(act[1].event.shift, true)
            T.equal(act[1].event.altgr, true)
            T.equal(act[1].event.level3Position, "LVL3")
            T.equal(act[1].event.exact, true)
            T.equal(act[2].event.type, "release")
            // Base entry (entry 0 on dwell-opened strips) resolves inside
            // resolveHoldEntry via resolveTypeCap + release (§121).
            var baseAct = CapPress.resolveHoldEntry(columnCap(),
                { level: 1, text: "3", isBase: true }, {
                inputReady: true, searchMode: false, shiftActive: false,
                isAlphabetic: false, configureStamp: 2
            })
            T.deepEqual(baseAct.map(function (a) { return a.op }), ["sound", "modifierEvent", "modifierEvent"])
            T.equal(baseAct[1].event.position, columnCap().xkb)
            T.equal(baseAct[1].event.altgr, false)
            T.equal(baseAct[2].event.type, "release")
        })

        T.test("resolveSpecial covers command caps, modifier double-click sound dedupe, and searchMode keys", function () {
            T.deepEqual(CapPress.resolveSpecial({ key: "close" }, false, { searchMode: false }),
                [{ op: "dismiss" }])
            T.deepEqual(CapPress.resolveSpecial({ key: "emoji" }, false, { searchMode: false }),
                [{ op: "toggleEmoji" }])
            T.deepEqual(CapPress.resolveSpecial({ key: "page" }, false, { searchMode: false }),
                [{ op: "togglePage" }])
            T.deepEqual(CapPress.resolveSpecial({ key: "fn" }, false, { searchMode: false }),
                [{ op: "modifierEvent", event: { type: "fnClick" } }, { op: "rebuildRows" }])
            T.deepEqual(CapPress.resolveSpecial({ key: "caps" }, false, { searchMode: false }),
                [{ op: "sound" }, { op: "modifierEvent", event: { type: "capsClick" } }])
            T.deepEqual(CapPress.resolveSpecial({ key: "shift" }, false, { searchMode: false }),
                [{ op: "sound" }, { op: "modifierEvent", event: { type: "click", modifier: "shift" } }])
            T.deepEqual(CapPress.resolveSpecial({ key: "shift" }, true, { searchMode: false }),
                [{ op: "modifierEvent", event: { type: "doubleClick", modifier: "shift" } }])
            T.deepEqual(CapPress.resolveSpecial({ key: "BackSpace" }, false, { searchMode: true }),
                [{ op: "sound" }, { op: "searchChar" }, { op: "searchInput", action: "backspace", text: "" }])
            T.deepEqual(CapPress.resolveSpecial({ key: "Escape" }, false, { searchMode: true }),
                [{ op: "searchInput", action: "escape", text: "" }])
            T.deepEqual(CapPress.resolveSpecial({ key: "Return" }, false, { searchMode: true }), [])
        })

        T.test("planModifierEvent enforces readiness, synchronous pastePacing abort, and dropRestore", function () {
            T.equal(CapPress.planModifierEvent({ type: "press" }, {
                inputReady: false, pastePacing: false, hasDrainAhead: false
            }).skip, true)
            T.equal(CapPress.planModifierEvent({ type: "capsClick" }, {
                inputReady: false, pastePacing: true, hasDrainAhead: false
            }).skip, false)
            T.equal(CapPress.planModifierEvent({ type: "capsClick" }, {
                inputReady: false, pastePacing: true, hasDrainAhead: false
            }).abortPaced, false)
            var pressUnderPaste = CapPress.planModifierEvent({ type: "press", position: "AD01" }, {
                inputReady: true, pastePacing: true, hasDrainAhead: false
            })
            T.equal(pressUnderPaste.skip, false)
            T.equal(pressUnderPaste.abortPaced, true)
            var releaseUnderDrain = CapPress.planModifierEvent({ type: "release" }, {
                inputReady: true, pastePacing: false, hasDrainAhead: true
            })
            T.deepEqual(releaseUnderDrain.event, { type: "release", dropRestore: true })
        })

        T.test("touch slow tap past hold threshold types base cap if finger never slid to a variant", function () {
            var touch = facts({ profile: "touch" })
            var p = CapPress.press(CapPress.initial(), columnCap(), capA, touch)
            T.equal(p.actions[1].ms, HoldColumn.HOLD_THRESHOLD_TOUCH_MS)
            var t = CapPress.tick(p.state, "hold", touch, HoldColumn.HOLD_THRESHOLD_TOUCH_MS)
            T.deepEqual(kinds(t), ["openMenu"])
            var menuTouch = menuFacts(capA, { profile: "touch" })
            // Lifting inside the base cap without sliding onto a strip entry
            // recovers as a base tap instead of leaving a dead strip.
            var liftIn = CapPress.release(t.state, columnCap(), capA, true, true,
                menuTouch, HoldColumn.HOLD_THRESHOLD_TOUCH_MS + 40)
            T.deepEqual(kinds(liftIn), ["closeMenu", "typeCap", "releaseKey"])
            T.equal(liftIn.consumed, true)
            // Sliding off the cap cancels without typing.
            var liftOut = CapPress.release(t.state, columnCap(), capA, false, false,
                menuTouch, HoldColumn.HOLD_THRESHOLD_TOUCH_MS + 40)
            T.deepEqual(kinds(liftOut), ["closeMenu"])
            T.equal(liftOut.consumed, true)
            // Drag release over a variant picks when ready and still closes the
            // menu if readiness dropped mid-drag (never stranding the catch area).
            var dragged = richColumn()[0]
            var pickOk = CapPress.release(t.state, columnCap(), capA, false, false,
                menuTouch, HoldColumn.HOLD_THRESHOLD_TOUCH_MS + 40, dragged)
            T.deepEqual(kinds(pickOk), ["pickEntry"])
            T.equal(pickOk.actions[0].entry, dragged)
            T.equal(pickOk.consumed, true)
            var pickUnready = CapPress.release(t.state, columnCap(), capA, false, false,
                menuFacts(capA, { profile: "touch", inputReady: false }),
                HoldColumn.HOLD_THRESHOLD_TOUCH_MS + 40, dragged)
            T.deepEqual(kinds(pickUnready), ["closeMenu"])
            T.equal(pickUnready.consumed, true)
            // Mouse still keeps its menu standing on release over the base cap.
            var mouseMenu = menuFacts(capA)
            var mouseLift = CapPress.release(t.state, columnCap(), capA, true, true,
                mouseMenu, HOLD + 40)
            T.deepEqual(kinds(mouseLift), [])
            T.equal(mouseLift.consumed, true)
        })

        Qt.exit(T.report("cap-press"))
    }
}
