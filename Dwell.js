.pragma library
.import "HoldColumn.js" as HoldColumn

// Dwell-to-type: hover a cap for D milliseconds and it types, press+release
// as one click. The rest's clock, pinned by tests/dwell.qml: CapPress.js
// drives it as one phase of a cap press and maps its crossings onto the
// SAME press paths a physical click takes. The clock owns every
// timing-shaped decision and reads no clock of its own: `now` is always
// injected, which is what makes the seam testable.
//
// Beside the clock:
//
//   eligible — which caps dwell at all. Dwell is an INPUT affordance:
//     character caps (Space included — its fixed label is the panel's own
//     drawing of a real character), the sticky modifiers (a dwell on Shift
//     latches Shift, exactly what a click does), and the keysym caps
//     (BackSpace, Enter, Tab, the arrows — the nav caps exist because they
//     are pointer-unreachable, and for a dwell user they are the point).
//     The panel's own chrome never dwells: the gear, the language chip,
//     the paste chip and the emoji page's cells are not caps and never
//     route through this rule, and the grid's own command caps (close,
//     page, emoji, fn, caps) are named excluded so that edge is a
//     decision, not an accident — resting the pointer while traversing the
//     board must never close the panel, flip the page, open a picker, or
//     toggle a semantic layer under the pointer's feet, because those
//     actions re-render or destroy the surface the pointer is resting on.
//     A gated keyboard dwells nothing (no press path), and the emoji
//     search arm never dwells — the page is excluded chrome, and its
//     search is immediate by contract.
//
//   the menu window — the span between the type and the menu is DERIVED
//     from HoldColumn.HOLD_THRESHOLD_MS, not copied: one hold vocabulary,
//     and the two numbers cannot drift.
//
// Whether a press defers in dwell mode, and the rest on a hold-menu
// entry, are CapPress.js's: they compose this clock with the press.

/// The delay's designed window, in milliseconds: 400 is faster than a
/// deliberate pause, 2000 slower than anyone would wait, ~800 reads as
/// "rest", not "brush". The setting is off by default; the delay only
/// matters to someone who turned it on.
var DELAY_MIN_MS = 400
var DELAY_MAX_MS = 2000
var DELAY_DEFAULT_MS = 800

/// How long the continued rest after a type keeps arming the column menu.
/// Read from HoldColumn so it stays that window by construction — see the
/// module header.
var MENU_WINDOW_MS = HoldColumn.HOLD_THRESHOLD_MS

/// The caps that are the panel's own commands rather than input. This
/// restates triggerSpecial's fixed cases (close, emoji, page, fn, caps),
/// the HoldColumn "restated, not re-derived, so the two cannot drift"
/// discipline; everything else carrying a `key` is a modifier or a keysym
/// cap, and both are input.
var COMMAND_CAPS = { close: true, page: true, emoji: true, fn: true, caps: true }

/// Clamp a delay into the designed window. Validation owns the file
/// (Config.js); this owns the timer, for whatever the QML boundary hands
/// over — the effectiveKeyRadius pattern.
function delayFor(value) {
    var n = Number(value)
    if (!isFinite(n)) n = DELAY_DEFAULT_MS
    if (n < DELAY_MIN_MS) n = DELAY_MIN_MS
    if (n > DELAY_MAX_MS) n = DELAY_MAX_MS
    return Math.round(n)
}

/// The menu deadline for a delay: the delay plus the hold window.
function menuDelayFor(delay) {
    return delayFor(delay) + MENU_WINDOW_MS
}

/// Whether a cap dwells at all — see the module header for the whole
/// rule. `capData` is the resolved cap, `searchMode` the keyboard's search
/// interception state, `inputReady` its typing gate.
function eligible(capData, searchMode, inputReady) {
    if (inputReady !== true) return false
    if (searchMode === true) return false
    if (!capData) return false
    if (capData.spacer === true) return false
    if (capData.unavailable === true) return false
    if (!capData.key) return true
    return COMMAND_CAPS[capData.key] !== true
}

/// Arm a rest. `now` is the caller's clock; `delay`/`menuDelay` come from
/// delayFor/menuDelayFor; `hasColumn` is whether the cap's position offers
/// a hold column (the only cap whose continued rest opens the menu). The
/// state is a plain object the caller holds and hands back — nothing
/// ambient is read, nothing is mutated in place.
function enter(now, delay, menuDelay, hasColumn) {
    return {
        t0: now,
        delay: delay,
        menuDelay: menuDelay,
        hasColumn: hasColumn === true,
        phase: "armed"
    }
}

/// One deadline crossing. Actions: "press" (the cap types — press+release
/// as one click), "menu" (the continued rest opens the hold column menu),
/// "none". Phases: "armed" (below the delay), "spent" (typed, menu arming
/// — only reachable for a column cap), "done" (nothing further will ever
/// fire; the wiring drops the state on leave).
function tick(state, now) {
    if (!state) return { action: "none", state: state }
    var elapsed = now - state.t0
    if (state.phase === "armed" && elapsed >= state.delay) {
        return {
            action: "press",
            state: {
                t0: state.t0, delay: state.delay, menuDelay: state.menuDelay,
                hasColumn: state.hasColumn,
                phase: state.hasColumn ? "spent" : "done"
            }
        }
    }
    if (state.phase === "spent" && elapsed >= state.menuDelay) {
        return {
            action: "menu",
            state: {
                t0: state.t0, delay: state.delay, menuDelay: state.menuDelay,
                hasColumn: state.hasColumn, phase: "done"
            }
        }
    }
    return { action: "none", state: state }
}

/// Milliseconds from `now` to the live state's NEXT deadline — the type
/// deadline (t0 + delay) while "armed", the menu deadline (t0 + menuDelay)
/// once "spent" — restating tick's own two comparisons so the wiring's
/// re-arm and the machine's crossing cannot drift. Floored at
/// 1 because the answer is a timer interval: a deadline already reached
/// or passed at the moment of asking — the wiring's one-delivery reality,
/// where a single late fire can cross a threshold nobody re-armed for —
/// still owes exactly one more tick to notice, and 1ms is the soonest
/// rest, never 0 or negative. null when nothing is live to arm: a dead
/// state or a finished one. The wiring owns delivery timing (restart);
/// this owns the phase-to-deadline arithmetic.
function nextArmMs(state, now) {
    if (!state) return null
    if (state.phase === "done") return null
    var deadline = state.phase === "spent"
        ? state.t0 + state.menuDelay
        : state.t0 + state.delay
    return Math.max(1, deadline - now)
}

/// Motion inside the cap. Deliberately inert: cancellation is on LEAVE,
/// not on move — a trembling pointer (the exact user dwell is for) must be
/// able to rest on a key while its hand shakes, and the deadline keeps
/// counting from the enter. The event exists in the API so the seam can
/// say that, and so a future jitter rule has one place to land.
function move(state, now) {
    return { action: "none", state: state }
}

/// The pointer left the cap. "cancel" while anything is still pending —
/// the rest below the delay, or the menu arm above it (the character a
/// spent rest already typed is out and stays out); "none" once nothing is
/// owed. A cancel carries a DEAD state (null): the machine owns the
/// transition, so a late timer tick after a leave cannot fire — the wiring
/// stops the timer, but the seam does not trust that.
function leave(state) {
    if (state && (state.phase === "armed" || state.phase === "spent"))
        return { action: "cancel", state: null }
    return { action: "none", state: state }
}

/// The affordance's fraction: 0 at enter, 1 at the deadline, clamped
/// beyond. This is PROGRESS, not state — the quiet underline it drives
/// must never read as a second unavailable/dim treatment, which is why it
/// only grows and only while a rest is live.
function progress(state, now) {
    if (!state) return 0
    var fraction = (now - state.t0) / state.delay
    if (!isFinite(fraction) || fraction < 0) return 0
    if (fraction > 1) return 1
    return fraction
}
