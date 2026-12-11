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
// State: { hold, rest }.
//   hold — a deferred press waiting for its release or the threshold:
//     { cap, delegate }. Nothing was sent at the press.
//   rest — a dwell in progress: { clock, cap, entry, delegate }, where
//     `clock` is Dwell.js's machine and exactly one of cap/entry is set
//     (a cap rest, or a rest on a hold-menu entry).
//   Delegates are opaque handles compared by identity; the reducer never
//   calls them, it names them in fill/stopFill/openMenu actions.
//
// Facts (read at the moment of each event, never cached):
//   { profile, dwellEnabled, searchMode, inputReady, delayMs,
//     columnFor(cap) -> entries, menuOpen, menuDelegate }
//   menuDelegate is the standing menu's held delegate, null when no menu
//   stands.
//
// Actions, run in order:
//   typeCap{cap} · releaseKey · special{cap} (triggerSpecial, no lock) ·
//   openMenu{cap, delegate} · closeMenu · pickEntry{entry} ·
//   arm{timer: "hold"|"dwell", ms} · disarm{timer} ·
//   fill{delegate, ms} · stopFill{delegate}

function initial() {
    return { hold: null, rest: null }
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

function withState(state, hold, rest) {
    return { hold: hold, rest: rest }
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

/// A physical press on a cap. It supersedes any rest first, so dwell and
/// click never double-type; a cap that could not type (an input cap while
/// the helper is not ready, an unavailable mark) starts nothing more.
function press(state, cap, delegate, facts) {
    var actions = []
    var next = dropRest(state, actions)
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
    if (keyActsOnPress(cap.key))
        actions.push({ type: "special", cap: cap })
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
/// click-and-rest user must not need to leave the key first.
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
        var entered = enter(state, cap, delegate, facts, now)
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

/// The pointer entered a cap's hit area. A previous rest dies (a new
/// enter always supersedes). A standing menu folds when a rest arms
/// anywhere — its other dismissals are all clicks, and a lingering rest
/// is this audience's cadence. Then eligibility is Dwell's, and the rest
/// arms with the live column, the one the hold menu would read.
function enter(state, cap, delegate, facts, now) {
    var actions = []
    var next = dropRest(state, actions)
    if (!dwellArms(facts)) return { state: next, actions: actions }
    if (facts.menuOpen === true) actions.push({ type: "closeMenu" })
    if (!Dwell.eligible(cap, facts.searchMode, facts.inputReady))
        return { state: next, actions: actions }
    var delay = Dwell.delayFor(facts.delayMs)
    var entries = facts.columnFor(cap)
    var clock = Dwell.enter(now, delay, Dwell.menuDelayFor(delay),
        HoldColumn.marksVariant(cap, entries))
    next = armRest(next, { clock: clock, cap: cap, entry: null,
        delegate: delegate }, delay, actions)
    return { state: next, actions: actions }
}

/// The pointer entered a hold-menu entry. A pure-dwell user opened the
/// menu by resting, and needing a click to pick would break the
/// click-free promise, so entries are rest targets too. An entry is not
/// a cap: its rule is the dwell gate plus the pick's own gate (a gated
/// entry refuses its click, and its rest refuses identically), and its
/// rest has no second threshold — the pick is the destination. The menu
/// itself never folds here: this rest lives on it.
function enterEntry(state, entry, delegate, facts, now) {
    var actions = []
    var next = dropRest(state, actions)
    if (!entry || !dwellArms(facts)) return { state: next, actions: actions }
    if (facts.searchMode === true || facts.inputReady !== true)
        return { state: next, actions: actions }
    var delay = Dwell.delayFor(facts.delayMs)
    var clock = Dwell.enter(now, delay, Dwell.menuDelayFor(delay), false)
    next = armRest(next, { clock: clock, cap: null, entry: entry,
        delegate: delegate }, delay, actions)
    return { state: next, actions: actions }
}

/// The pointer left a cap or an entry: its rest dies, menu arm included.
/// A leave from a delegate that is not the rested one is a rebuild's
/// stray signal and changes nothing.
function leave(state, delegate) {
    if (!state.rest || state.rest.delegate !== delegate)
        return { state: state, actions: [] }
    var actions = []
    return { state: dropRest(state, actions), actions: actions }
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
    if (crossed.action === "press")
        return restFire(next, actions, facts)
    if (crossed.action === "menu")
        return restMenu(next, actions, facts)
    return { state: next, actions: actions }
}

// The type deadline. Readiness, search and availability are re-checked
// because they can drop while the pointer rests: a rest that cannot type
// sends nothing and sounds nothing, and ends. An entry rest is spent by
// its pick. A cap rest stays (its menu arm, or a finished rest that only
// a leave ends), but the underline stops: it is progress, never state,
// on every cap alike.
function restFire(state, actions, facts) {
    var rest = state.rest
    var gated = facts.inputReady !== true || facts.searchMode === true
    if (rest.entry) {
        var entry = rest.entry
        var dropped = dropRest(state, actions)
        if (!gated) actions.push({ type: "pickEntry", entry: entry })
        return { state: dropped, actions: actions }
    }
    var cap = rest.cap
    if (!cap || gated || cap.unavailable === true)
        return { state: dropRest(state, actions), actions: actions }
    actions.push({ type: "stopFill", delegate: rest.delegate })
    if (!cap.key) {
        actions.push({ type: "typeCap", cap: cap })
        actions.push({ type: "releaseKey" })
        return { state: state, actions: actions }
    }
    // The release half goes to exactly the caps whose physical release
    // sends one: a keysym cap lifts, a modifier's click is self-contained.
    actions.push({ type: "special", cap: cap })
    if (Layout.positionForKeysym(cap.key)) actions.push({ type: "releaseKey" })
    return { state: state, actions: actions }
}

// The menu deadline: the continued rest opens the hold menu over the
// rested cap. The column is re-read from the live facts: a keymap that
// stopped carrying one mid-rest ends the rest quietly and leaves no
// phantom hold behind (whose release would type on the next click).
function restMenu(state, actions, facts) {
    var rest = state.rest
    var next = dropRest(state, actions)
    if (!rest.cap || !rest.delegate) return { state: next, actions: actions }
    var entries = facts.columnFor(rest.cap)
    if (!HoldColumn.marksVariant(rest.cap, entries))
        return { state: next, actions: actions }
    next = dropHold(next, actions)
    actions.push({ type: "openMenu", cap: rest.cap, delegate: rest.delegate })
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
    next = dropRest(next, actions)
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

/// Translate one hold-column menu entry pick into an exact-level press+release.
function resolveHoldEntry(cap, entry, ctx) {
    if (!cap || !entry || !ctx.inputReady || ctx.searchMode) return []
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
function resolveSpecial(capData, doubleClick, ctx) {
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
