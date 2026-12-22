.pragma library
.import "Dwell.js" as Dwell
.import "HoldColumn.js" as HoldColumn
.import "InputProfile.js" as InputProfile
.import "KeyboardLayout.js" as Layout
.import "ModifierReducer.js" as Modifiers

// One press on a cap, from the pointer's arrival to its departure: the
// press (type now, or defer to the release so a hold can open the column
// menu), the hold threshold, the release (types the deferred cap or
// cancels it), the lost grab, the rest (dwell: type once at the delay,
// open the menu past it, or pick a menu entry), and every fold that ends
// any of these from outside. A pure reducer so tests/cap-press.qml can
// replay whole sequences: each event takes the state and the live facts
// and returns { state, actions }, and reads no clock (`now` is injected).
//
// The keyboard keeps what a pure module cannot hold — the delegate items,
// the two timers, the menu (HoldMenu.qml) — and runs the actions in order
// after committing the new state, so an action that re-enters the reducer
// (a typed key rebuilding the rows) reduces from the committed state.
//
// State: { hold, rest, latchedDelegate, latchedKey, postPickGuard, menuGraceUntil }.
//   hold — a deferred press waiting for its release or the threshold:
//     { cap, delegate }. Nothing was sent at the press.
//   rest — a dwell in progress: { clock, cap, entry, delegate }, where
//     `clock` is Dwell.js's machine and exactly one of cap/entry is set.
//   latchedDelegate / latchedKey — leave-before-rearm latch after a command
//     cap or modifier acts, by rest or by click (latchedKey survives row
//     rebuilds so &123/Fn never loop under a parked pointer).
//   postPickGuard — { active, x, y } stationary guard after any HoldMenu pick
//     until pointer motion reaches Dwell.POST_PICK_MOVE_PX.
//   menuGraceUntil — diagonal approach grace deadline (ms) after dwell opens
//     HoldMenu so clipping a neighbour cap en route does not fold the strip.
//
// Facts (read at the moment of each event, never cached):
//   { profile, dwellEnabled, searchMode, inputReady, delayMs,
//     columnFor(cap) -> entries, menuOpen, menuDelegate, modifierStateFor }
//
// Actions, run in order:
//   typeCap{cap} · releaseKey · special{cap, lockShift?} ·
//   openMenu{cap, delegate, includeBase?} · closeMenu · pickEntry{entry} ·
//   arm{timer: "hold"|"dwell", ms} · disarm{timer} ·
//   fill{delegate, ms} · fillReady{delegate} · stopFill{delegate}

function initial() {
    return {
        hold: null,
        rest: null,
        latchedDelegate: null,
        latchedKey: null,
        postPickGuard: null,
        menuGraceUntil: 0
    }
}

// ---- the one defer decision ----
//
// Which caps send nothing at the press and type at the release instead.
//
// Mouse: only a character cap whose position offers a hold column, so a
// hold can open the menu without having typed first — a deferred cap
// sends no press line, so the threshold strands no stray character and
// starts no compositor repeat (§51). Never in dwell mode: the dwell IS
// the click, a press types at once, and the menu is reached by resting
// past the type (§54); the raw setting vetoes, not the profile's dwell
// gate, because a mouse profile with dwell on is exactly that user.
//
// Touch: every character cap, column or not — a drifting finger must
// never strand a phantom character under press-typing (§57). The dwell
// setting does not enter: touch never dwells, so it has nothing to veto.
//
// Both keep press semantics where repeat is the point or the press is
// the routing: `key` caps (modifiers, commands, BackSpace, the arrows)
// and fixed-label caps (Space, the most-held key on the board — a
// `label` property is drawsFixedLabel's own test). The mouse rule also
// keeps the exact &123 glyph caps (an exact flag or a baseLvl: typeCap's
// own test) on press, since their press IS the level routing the menu
// offers, and needs a position with a column. The moment gates —
// readiness, the emoji search's press-fed query, availability, spacers —
// are the press path's own, restated so the two cannot drift.
function defers(cap, facts) {
    if (facts.inputReady !== true) return false
    if (facts.searchMode === true) return false
    if (!cap) return false
    if (cap.spacer === true) return false
    if (cap.unavailable === true) return false
    if (cap.key) return false
    if (Object.prototype.hasOwnProperty.call(cap, "label")) return false
    if (InputProfile.affordances(facts.profile).typesOnRelease === true)
        return true
    if (facts.dwellEnabled === true) return false
    if (cap.exact === true || cap.baseLvl !== undefined) return false
    if (!cap.xkb) return false
    var entries = facts.columnFor(cap)
    return Array.isArray(entries) && entries.length > 0
}

/// Whether a rest may arm at all: the user's setting AND a profile that
/// has hover. A finger cannot rest without pressing, so touch never arms
/// one even with the setting left on.
function dwellArms(facts) {
    if (facts.dwellEnabled !== true) return false
    return InputProfile.affordances(facts.profile).dwellPossible === true
}

// The caps whose physical release lifts a key: a character, or a keysym
// with a position behind it. Modifiers and command caps are neither.
function liftsOnRelease(cap) {
    return !cap.key || !!Layout.positionForKeysym(cap.key)
}

// The `key` caps that act on the way down; the rest (`close`) act on click,
// which the delegate checks through `actsOnClick`. Command caps come from
// `Dwell.COMMAND_CAPS` so the two modules share one list.
function keyActsOnPress(key) {
    return !!Layout.positionForKeysym(key)
        || Modifiers.isModifier(key)
        || (Dwell.COMMAND_CAPS[key] === true && key !== "close")
}

/// Whether a cap acts on `clicked` rather than on `pressed` (`close`).
function actsOnClick(cap) {
    return !!(cap && cap.key && !keyActsOnPress(cap.key))
}

function withState(state, hold, rest, extra) {
    var base = state || initial()
    var next = {
        hold: hold,
        rest: rest,
        latchedDelegate: base.latchedDelegate || null,
        latchedKey: base.latchedKey || null,
        postPickGuard: base.postPickGuard || null,
        menuGraceUntil: base.menuGraceUntil || 0
    }
    if (extra) {
        if (Object.prototype.hasOwnProperty.call(extra, "latchedDelegate"))
            next.latchedDelegate = extra.latchedDelegate
        if (Object.prototype.hasOwnProperty.call(extra, "latchedKey"))
            next.latchedKey = extra.latchedKey
        if (Object.prototype.hasOwnProperty.call(extra, "postPickGuard"))
            next.postPickGuard = extra.postPickGuard
        if (Object.prototype.hasOwnProperty.call(extra, "menuGraceUntil"))
            next.menuGraceUntil = extra.menuGraceUntil
    }
    return next
}

// Ends the rest, whatever phase it is in: the underline stops with it (it
// IS the rest) and the deadline timer is stopped. The timer stop is
// unconditional, so a stray delivery after any fold finds nothing armed.
function dropRest(state, actions) {
    if (state.rest && state.rest.delegate)
        actions.push({ type: "stopFill", delegate: state.rest.delegate })
    actions.push({ type: "disarm", timer: "dwell" })
    return withState(state, state.hold, null)
}

function dropHold(state, actions) {
    actions.push({ type: "disarm", timer: "hold" })
    return withState(state, null, state.rest)
}

function armRest(state, rest, delay, actions) {
    actions.push({ type: "arm", timer: "dwell", ms: delay })
    actions.push({ type: "fill", delegate: rest.delegate, ms: delay })
    return withState(state, state.hold, rest)
}

// ---- events ----

// The caps that reach the protocol: a character or keysym, or a modifier
// latch (its click sends real down/up lines). Only these are gated while
// the helper is not ready; Caps and Fn are panel controls and page, emoji
// and Close are commands, so they stay live.
function producesInput(cap) {
    return liftsOnRelease(cap) || Modifiers.isModifier(cap.key)
}

// A command cap or a modifier undoes or escalates its first act with the
// second, so a click on one is the visit's one act: latched like a rest that
// fired, it arms nothing more until the pointer leaves. Both halves of the
// click latch — a press that rebuilds its own row (&123, Fn) destroys the
// delegate its release would arrive on, and a pointer that drifted off and
// back cleared the press's latch before the release.
function latchToggle(state, cap, delegate, facts) {
    if (!dwellArms(facts)) return state
    if (!Dwell.isCommandCap(cap) && !Modifiers.isModifier(cap.key)) return state
    return withState(state, state.hold, state.rest,
        { latchedDelegate: delegate, latchedKey: cap.key })
}

/// A physical press on a cap. It supersedes any rest first, so dwell and
/// click never double-type; a cap that could not type (an input cap while
/// the helper is not ready, an unavailable mark) starts nothing more.
function press(state, cap, delegate, facts) {
    var actions = []
    var next = withState(dropRest(state, actions), state ? state.hold : null, null,
        { postPickGuard: null, menuGraceUntil: 0 })
    if (!cap || cap.unavailable === true
            || (facts.inputReady !== true && producesInput(cap)))
        return { state: next, actions: actions }
    if (!cap.key) {
        if (defers(cap, facts)) {
            next = withState(next, { cap: cap, delegate: delegate }, next.rest)
            actions.push({ type: "arm", timer: "hold",
                ms: HoldColumn.thresholdFor(facts.profile) })
            return { state: next, actions: actions }
        }
        actions.push({ type: "typeCap", cap: cap })
        return { state: next, actions: actions }
    }
    if (keyActsOnPress(cap.key)) {
        next = latchToggle(next, cap, delegate, facts)
        actions.push({ type: "special", cap: cap })
    }
    return { state: next, actions: actions }
}

/// The release on a cap. `inside` is whether the pointer lifted inside
/// the cap's hit area, `hovering` whether it is still on the cap.
///
/// The delegate's own deferred hold consumes it: the press+release pair
/// goes out NOW — one character, the current chord rules and latches —
/// unless readiness dropped meanwhile, or the touch profile's slide-off
/// rule applies (a lift outside the cap cancels; the mouse types wherever
/// the button comes up). After the threshold opened the menu, a release
/// over a dragged variant picks it (or closes if readiness dropped); without
/// a variant, mouse keeps the menu standing for a click while touch folds
/// the menu and types the base cap if lifted inside (slow-tap recovery).
///
/// Otherwise the release lifts what the press sent, and a pointer still
/// on the cap re-arms the rest — a click ends where it began, and a
/// click-and-rest user must not need to leave the key first. A toggle is
/// the exception (latchToggle): its rest waits for the pointer to leave.
///
/// `consumed` says whether the hold took the release.
function release(state, cap, delegate, inside, hovering, facts, now, draggedEntry) {
    var actions = []
    var hold = state.hold
    if (hold && hold.delegate === delegate) {
        var next = dropHold(state, actions)
        var slidOff = InputProfile.affordances(facts.profile).slideOffCancels
            === true && inside === false
        if (!slidOff && facts.inputReady === true) {
            actions.push({ type: "typeCap", cap: hold.cap })
            actions.push({ type: "releaseKey" })
        }
        return { state: next, actions: actions, consumed: true }
    }
    if (!hold && facts.menuOpen === true && facts.menuDelegate === delegate) {
        // Unified hold-strip release disposition: a slide release over a
        // variant entry picks it when input is ready (and always folds the
        // strip if readiness dropped mid-drag so the catch area never strands).
        if (draggedEntry) {
            if (facts.inputReady === true && facts.searchMode !== true)
                actions.push({ type: "pickEntry", entry: draggedEntry })
            else
                actions.push({ type: "closeMenu" })
            return { state: state, actions: actions, consumed: true }
        }
        // Under touch, lifting without landing on a variant always folds the
        // strip; lifting inside the held cap recovers a slow tap as the base
        // letter, while lifting outside cancels (slideOffCancels).
        if (InputProfile.affordances(facts.profile).typesOnRelease === true) {
            actions.push({ type: "closeMenu" })
            if (inside === true && facts.inputReady === true) {
                actions.push({ type: "typeCap", cap: cap })
                actions.push({ type: "releaseKey" })
            }
        }
        return { state: state, actions: actions, consumed: true }
    }
    // A release is never gated: a key pressed before the keyboard went
    // not-ready must still lift, or the compositor repeats it.
    if (liftsOnRelease(cap)) actions.push({ type: "releaseKey" })
    var result = { state: state, actions: actions, consumed: false }
    if (dwellArms(facts) && hovering === true) {
        var entered = enter(latchToggle(state, cap, delegate, facts), cap,
            delegate, facts, now)
        result.state = entered.state
        result.actions = actions.concat(entered.actions)
    }
    return result
}

/// The grab was lost (a popup, the panel closing). The delegate's
/// deferred hold types NOTHING — no press line was ever sent — and a menu
/// it opened folds with it. Anything else lifts what its press sent.
function cancel(state, cap, delegate, facts) {
    var actions = []
    var next = dropRest(state, actions)
    var mine = (next.hold && next.hold.delegate === delegate)
        || (facts.menuDelegate !== null && facts.menuDelegate !== undefined
            && facts.menuDelegate === delegate)
    if (mine) {
        next = dropHold(next, actions)
        actions.push({ type: "closeMenu" })
        return { state: next, actions: actions, consumed: true }
    }
    if (liftsOnRelease(cap)) actions.push({ type: "releaseKey" })
    return { state: next, actions: actions, consumed: false }
}

// Commit a column cap whose rest crossed `delay` ("pending") when the pointer
// departs — either via leave(A) OR via enter(B) arriving before leave(A)
// (Qt delivers hover enter on the new sibling before exit on the old sibling).
function commitPendingRest(rest, facts, actions) {
    if (!rest || !rest.cap || !rest.clock || rest.clock.phase !== "pending")
        return
    if (!facts || facts.inputReady !== true || facts.searchMode === true
            || rest.cap.unavailable === true)
        return
    actions.push({ type: "typeCap", cap: rest.cap })
    actions.push({ type: "releaseKey" })
}

/// The pointer entered a cap's hit area. A previous rest dies (committing a
/// pending column cap first so enter-before-exit order never loses the base
/// letter). Respects D10 approach grace, D6 post-pick stationary guard, and
/// leave-before-rearm latching (surviving row rebuilds by latchedKey).
function enter(state, cap, delegate, facts, now, pointerPos) {
    var actions = []
    var s = state || initial()
    if (!dwellArms(facts)) return { state: dropRest(s, actions), actions: actions }
    if (facts.menuOpen === true && s.menuGraceUntil > 0 && now < s.menuGraceUntil)
        return { state: s, actions: actions }
    // Commit any pending column cap on the previous delegate BEFORE dropRest,
    // because Qt delivers capB.onEntered before capA.onExited on touching caps.
    if (s.rest && s.rest.delegate !== delegate)
        commitPendingRest(s.rest, facts, actions)
    var next = withState(dropRest(s, actions), s.hold, null, { menuGraceUntil: 0 })
    // If postPickGuard is active and we have fresh pointer coordinates that
    // already moved >= POST_PICK_MOVE_PX from the pick origin, clear it now so
    // fast jumps onto another cap never stall.
    if (next.postPickGuard && next.postPickGuard.active) {
        if (pointerPos && isFinite(pointerPos.x) && isFinite(pointerPos.y)
                && next.postPickGuard.x !== null && next.postPickGuard.y !== null) {
            var dx = pointerPos.x - next.postPickGuard.x
            var dy = pointerPos.y - next.postPickGuard.y
            if (Math.sqrt(dx * dx + dy * dy) >= Dwell.POST_PICK_MOVE_PX)
                next = withState(next, next.hold, next.rest, { postPickGuard: null })
            else
                return { state: next, actions: actions }
        } else {
            return { state: next, actions: actions }
        }
    }
    var capKey = cap && cap.key ? cap.key : null
    var sameLatched = (next.latchedDelegate && next.latchedDelegate === delegate)
        || (next.latchedKey && capKey && next.latchedKey === capKey)
    if (sameLatched) {
        // Bind the latch to the current delegate so leaving a recreated
        // delegate after a row rebuild clears it cleanly.
        if (next.latchedDelegate !== delegate)
            next = withState(next, next.hold, next.rest, { latchedDelegate: delegate })
        return { state: next, actions: actions }
    }
    // Moving onto a different cap releases any stale latch left across a rebuild.
    if (next.latchedDelegate || next.latchedKey)
        next = withState(next, next.hold, next.rest,
            { latchedDelegate: null, latchedKey: null })
    if (facts.menuOpen === true) actions.push({ type: "closeMenu" })
    if (!Dwell.eligible(cap, facts.searchMode, facts.inputReady))
        return { state: next, actions: actions }
    var delay = Dwell.capDelayFor(cap, facts.delayMs)
    var hasColumn = facts.searchMode !== true && !Dwell.isCommandCap(cap)
        && HoldColumn.marksVariant(cap, facts.columnFor(cap))
    var clock = Dwell.enter(now, delay, Dwell.menuDelayFor(delay), hasColumn)
    next = armRest(next, { clock: clock, cap: cap, entry: null,
        delegate: delegate }, delay, actions)
    return { state: next, actions: actions }
}

/// Arm the post-pick stationary guard after ANY HoldMenu pick (click or dwell)
/// at keyboard coordinates (x, y) so a newly revealed cap underneath will not
/// immediately dwell-type while the pointer is still parked.
function notePickAt(state, x, y, facts) {
    var s = state || initial()
    if (!dwellArms(facts)) return s
    var px = isFinite(x) ? x : null
    var py = isFinite(y) ? y : null
    return withState(s, s.hold, s.rest,
        { postPickGuard: { active: true, x: px, y: py }, menuGraceUntil: 0 })
}

/// Pointer motion in keyboard coordinates: clears the post-pick stationary
/// guard once the pointer moves at least Dwell.POST_PICK_MOVE_PX px from its
/// pick origin (or first post-pick sample if unseeded).
function pointerMoved(state, x, y) {
    var s = state || initial()
    var g = s.postPickGuard
    if (!g || !g.active) return { state: s, cleared: false }
    if (g.x === null || g.y === null) {
        return {
            state: withState(s, s.hold, s.rest, { postPickGuard: { active: true, x: x, y: y } }),
            cleared: false
        }
    }
    var dx = x - g.x
    var dy = y - g.y
    if (Math.sqrt(dx * dx + dy * dy) >= Dwell.POST_PICK_MOVE_PX) {
        return {
            state: withState(s, s.hold, s.rest, { postPickGuard: null }),
            cleared: true
        }
    }
    return { state: s, cleared: false }
}

/// The pointer entered a hold-menu entry. Clears diagonal approach grace and
/// any post-pick guard immediately so the entry arms without delay.
function enterEntry(state, entry, delegate, facts, now) {
    var actions = []
    var s = state || initial()
    var next = withState(dropRest(s, actions), s.hold, null,
        { menuGraceUntil: 0, postPickGuard: null })
    if (!entry || !dwellArms(facts)) return { state: next, actions: actions }
    if (facts.searchMode === true || facts.inputReady !== true)
        return { state: next, actions: actions }
    var delay = Dwell.delayFor(facts.delayMs)
    var clock = Dwell.enter(now, delay, Dwell.menuDelayFor(delay), false)
    next = armRest(next, { clock: clock, cap: null, entry: entry,
        delegate: delegate }, delay, actions)
    return { state: next, actions: actions }
}

/// The pointer left a cap or an entry: clears any leave-before-rearm latch on
/// that delegate, cancels an armed rest, or commits a column cap whose rest
/// reached `delay` ("pending") and departed before `menuDelay`.
function leave(state, delegate, facts) {
    var s = state || initial()
    var actions = []
    var next = s
    if (s.latchedDelegate && s.latchedDelegate === delegate)
        next = withState(next, next.hold, next.rest,
            { latchedDelegate: null, latchedKey: null })
    if (!next.rest || next.rest.delegate !== delegate)
        return { state: next, actions: actions }
    var rest = next.rest
    var left = Dwell.leave(rest.clock)
    next = dropRest(next, actions)
    if (left.action === "commit")
        commitPendingRest(rest, facts, actions)
    return { state: next, actions: actions }
}

/// A timer fired: "hold" (the hold threshold) or "dwell" (a rest's
/// deadline).
function tick(state, timer, facts, now) {
    if (timer === "hold") return holdThreshold(state, facts)
    return restDeadline(state, facts, now)
}

// The threshold opens the menu over the held cap — or leaves the hold
// pending when the position offers nothing (facts changed under the
// hold, or a columnless touch hold): the release then still types.
function holdThreshold(state, facts) {
    var hold = state.hold
    if (!hold) return { state: state, actions: [] }
    var entries = facts.columnFor(hold.cap)
    if (!HoldColumn.marksVariant(hold.cap, entries))
        return { state: state, actions: [] }
    return {
        state: withState(state, null, state.rest),
        actions: [{ type: "openMenu", cap: hold.cap, delegate: hold.delegate }]
    }
}

// One deadline delivery. The type deadline types the cap (or picks the
// entry); a column cap's continued rest then re-arms for the menu
// deadline, which opens the menu. Qt's timers carry coarse slack and can
// deliver a few percent EARLY (measured live: 782ms into an 800ms rest);
// the clock answers "none" below a deadline, and since the timer is
// single-shot that early delivery was its only one, so every live phase
// re-arms for the time remaining to its absolute, enter-anchored
// deadline — repeated early deliveries converge on the crossing.
function restDeadline(state, facts, now) {
    var rest = state.rest
    if (!rest || !rest.clock) return { state: state, actions: [] }
    var crossed = Dwell.tick(rest.clock, now)
    var clock = crossed.state
    var next = withState(state, state.hold, {
        clock: clock, cap: rest.cap, entry: rest.entry, delegate: rest.delegate
    })
    var actions = []
    if (clock && clock.phase !== "done") {
        actions.push({ type: "arm", timer: "dwell",
            ms: Dwell.nextArmMs(clock, now) })
    }
    if (crossed.action === "ready") {
        actions.push({ type: "fillReady", delegate: rest.delegate })
        return { state: next, actions: actions }
    }
    if (crossed.action === "press")
        return restFire(next, actions, facts)
    if (crossed.action === "menu")
        return restMenu(next, actions, facts, now)
    return { state: next, actions: actions }
}

// The type deadline. Re-checks eligibility against live facts:
// - Entry rest: picks the entry and arms the post-pick stationary guard (D6).
// - Command cap: acts even when !inputReady, latches delegate until leave.
// - Shift modifier while already latched: promotes to explicit lock (D2).
// - Search mode: character caps + BackSpace/Escape type locally (D5).
function restFire(state, actions, facts) {
    var rest = state.rest
    if (rest.entry) {
        var entry = rest.entry
        var dropped = withState(dropRest(state, actions), state.hold, null,
            { postPickGuard: { active: true, x: null, y: null }, menuGraceUntil: 0 })
        if (facts.inputReady === true && facts.searchMode !== true)
            actions.push({ type: "pickEntry", entry: entry })
        return { state: dropped, actions: actions }
    }
    var cap = rest.cap
    if (!cap || !Dwell.eligible(cap, facts.searchMode, facts.inputReady))
        return { state: dropRest(state, actions), actions: actions }
    actions.push({ type: "stopFill", delegate: rest.delegate })
    var next = state
    if (Dwell.isCommandCap(cap)) {
        next = withState(state, state.hold, state.rest,
            { latchedDelegate: rest.delegate, latchedKey: cap.key })
        actions.push({ type: "special", cap: cap })
        return { state: next, actions: actions }
    }
    if (!cap.key) {
        actions.push({ type: "typeCap", cap: cap })
        if (facts.searchMode !== true) actions.push({ type: "releaseKey" })
        return { state: next, actions: actions }
    }
    if (cap.key === "shift" && typeof facts.modifierStateFor === "function"
            && facts.modifierStateFor(cap) === "latched") {
        next = withState(state, state.hold, state.rest,
            { latchedDelegate: rest.delegate, latchedKey: cap.key })
        actions.push({ type: "special", cap: cap, lockShift: true })
        return { state: next, actions: actions }
    }
    if (Modifiers.isModifier(cap.key)) {
        next = withState(state, state.hold, state.rest,
            { latchedDelegate: rest.delegate, latchedKey: cap.key })
    }
    actions.push({ type: "special", cap: cap })
    if (facts.searchMode !== true && Layout.positionForKeysym(cap.key))
        actions.push({ type: "releaseKey" })
    return { state: next, actions: actions }
}

// The menu deadline: continued rest opens the hold strip with the base letter
// as entry 0 (so the user never gets "eé" and is never trapped) and arms the
// diagonal approach grace window (D10).
function restMenu(state, actions, facts, now) {
    var rest = state.rest
    var next = dropRest(state, actions)
    if (!rest.cap || !rest.delegate || facts.searchMode === true
            || facts.inputReady !== true)
        return { state: next, actions: actions }
    var entries = facts.columnFor(rest.cap)
    if (!HoldColumn.marksVariant(rest.cap, entries))
        return { state: next, actions: actions }
    next = dropHold(next, actions)
    next = withState(next, next.hold, next.rest,
        { menuGraceUntil: (isFinite(now) ? now : 0) + Dwell.MENU_APPROACH_GRACE_MS })
    actions.push({ type: "openMenu", cap: rest.cap, delegate: rest.delegate,
        includeBase: true })
    return { state: next, actions: actions }
}

/// A fold from outside the press. Reasons:
///   "rest"    — the rest alone ends: the dwell setting or delay changed,
///               the profile changed, a press or a lost grab on a menu
///               entry superseded it.
///   "search"  — the emoji page opened: its search is immediate by
///               contract, so a pending hold must not grow a menu over
///               it (its release can only lift what its press sent,
///               which for a deferred hold is nothing), a standing menu
///               folds, and a rest dies (the page is excluded chrome).
///   "closing" — the panel is closing: a pending hold can never reach
///               its release, a menu has no panel left to stand on, and a
///               rest must not type into whatever opens next.
///   "facts"   — the caps facts changed: a standing menu offers the OLD
///               levels and folds rather than type a column the keymap no
///               longer carries, and a rest armed its menu window against
///               the old column. A pending hold stays: the threshold
///               re-reads its column and a release types the pressed cap.
///   "rows"    — the rows rebuilt, destroying every cap delegate: a rest
///               dies with its delegate, a pending hold loses the only
///               handler its release could arrive in, and any held key is
///               released — otherwise a rebuild under a held key never
///               sends `up` and the key repeats into the focused window.
///               The release is a no-op with nothing held. A standing
///               menu stays: it baked what its pick needs at open.
function invalidate(state, reason) {
    var actions = []
    var next = state
    if (reason === "search" || reason === "closing" || reason === "rows")
        next = dropHold(next, actions)
    if (reason === "search" || reason === "closing" || reason === "facts")
        actions.push({ type: "closeMenu" })
    next = withState(dropRest(next, actions), next.hold, null,
        { menuGraceUntil: 0,
          postPickGuard: (reason === "closing" || reason === "search" || reason === "rest")
              ? null : next.postPickGuard,
          latchedDelegate: reason === "closing" ? null : next.latchedDelegate,
          latchedKey: reason === "closing" ? null : next.latchedKey })
    if (reason === "rows") actions.push({ type: "releaseKey" })
    return { state: next, actions: actions }
}

/// Whether a deferred press is waiting for its release or threshold.
function holdPending(state) {
    return !!(state && state.hold)
}

// ---- Press-to-chord & special-cap dispatch ----

/// Decide whether a modifier-reducer event passes the readiness gate, aborts
/// an active Wine paste pacer synchronously, or carries `dropRestore` for an
/// outstanding configure drain.
function planModifierEvent(event, ctx) {
    var alwaysLive = !!(event && (event.type === "capsClick"
        || event.type === "fnClick"
        || event.type === "release"
        || event.type === "releaseAll"))
    if (!ctx.inputReady && !alwaysLive)
        return { skip: true, abortPaced: false, event: null }
    var abortPaced = !!(ctx.pastePacing && !alwaysLive)
    var effective = (event.type === "release" && ctx.hasDrainAhead)
        ? { type: "release", dropRestore: true }
        : event
    return { skip: false, abortPaced: abortPaced, event: effective }
}

/// Translate one character or glyph cap press into ordered actions for
/// Keyboard.qml (`sound`, `searchChar`, `searchInput`, `modifierEvent`).
function resolveTypeCap(capData, ctx) {
    if (!capData) return []
    if (ctx.searchMode) {
        if (ctx.searchDeadSym) {
            return [
                { op: "sound" },
                { op: "searchChar" },
                { op: "searchInput", action: "dead", text: ctx.searchDeadSym }
            ]
        }
        if (!ctx.searchChar) return []
        return [
            { op: "sound" },
            { op: "searchChar" },
            { op: "searchInput", action: "char", text: ctx.searchChar }
        ]
    }
    var wantShiftLayer = !!capData.chrShift && !!ctx.shiftActive && !!capData.xkbShift
    var position = wantShiftLayer ? capData.xkbShift : capData.xkb
    if (!position) return []
    var level = wantShiftLayer
        ? (capData.slvl || 1)
        : (capData.baseLvl !== undefined ? capData.baseLvl : 1)
    var chord = Layout.levelChord(level)
    var level3Position = (wantShiftLayer ? capData.shiftLevel3 : capData.level3) === true
        ? "LVL3" : ""
    return [
        { op: "sound" },
        {
            op: "modifierEvent",
            event: {
                type: "press",
                position: position,
                letter: !!ctx.isAlphabetic,
                shift: chord.shift,
                altgr: chord.level3,
                level5: chord.level5,
                level3Position: level3Position,
                exact: capData.exact === true || capData.baseLvl !== undefined,
                configureStamp: ctx.configureStamp
            }
        }
    ]
}

/// Translate one hold-column menu entry pick into ordered actions for
/// Keyboard.qml. Entry 0 on dwell-opened strips carries `isBase: true` and
/// routes through `resolveTypeCap` + release so all pick logic lives here (§121).
function resolveHoldEntry(cap, entry, ctx) {
    if (!cap || !entry || !ctx.inputReady || ctx.searchMode) return []
    if (entry.isBase === true) {
        var base = resolveTypeCap(cap, ctx)
        if (base.length === 0) return []
        base.push({ op: "modifierEvent", event: { type: "release" } })
        return base
    }
    var chord = Layout.levelChord(entry.level)
    return [
        { op: "sound" },
        {
            op: "modifierEvent",
            event: {
                type: "press",
                position: cap.xkb,
                letter: !!ctx.isAlphabetic,
                shift: chord.shift,
                altgr: chord.level3,
                level5: chord.level5,
                level3Position: chord.level3 ? "LVL3" : "",
                exact: true,
                configureStamp: ctx.configureStamp
            }
        },
        { op: "modifierEvent", event: { type: "release" } }
    ]
}

/// Translate a non-character `key` cap (command, semantic toggle, modifier,
/// or keysym) into ordered actions for Keyboard.qml.
function resolveSpecial(capData, doubleClick, ctx, lockShift) {
    if (!capData || !capData.key) return []
    switch (capData.key) {
    case "close": return [{ op: "dismiss" }]
    case "emoji": return [{ op: "toggleEmoji" }]
    case "page": return [{ op: "togglePage" }]
    case "fn":
        return [
            { op: "modifierEvent", event: { type: "fnClick" } },
            { op: "rebuildRows" }
        ]
    case "caps":
        return [
            { op: "sound" },
            { op: "modifierEvent", event: { type: "capsClick" } }
        ]
    }
    if (Modifiers.isModifier(capData.key)) {
        if (lockShift && capData.key === "shift") {
            return [
                { op: "sound" },
                { op: "modifierEvent", event: { type: "lock", modifier: "shift" } }
            ]
        }
        var actions = []
        if (!doubleClick) actions.push({ op: "sound" })
        actions.push({
            op: "modifierEvent",
            event: {
                type: doubleClick ? "doubleClick" : "click",
                modifier: capData.key
            }
        })
        return actions
    }
    if (ctx.searchMode) {
        if (capData.key === "BackSpace") {
            return [
                { op: "sound" },
                { op: "searchChar" },
                { op: "searchInput", action: "backspace", text: "" }
            ]
        }
        if (capData.key === "Escape")
            return [{ op: "searchInput", action: "escape", text: "" }]
        return []
    }
    var position = Layout.positionForKeysym(capData.key)
    if (!position) return []
    return [
        { op: "sound" },
        {
            op: "modifierEvent",
            event: {
                type: "press",
                position: position,
                configureStamp: ctx.configureStamp
            }
        }
    ]
}
