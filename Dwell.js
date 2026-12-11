.pragma library
.import "HoldColumn.js" as HoldColumn

// Dwell-to-type (decisions §54 amended by §128): hover a cap for D milliseconds
// and it types, press+release as one click. On column caps, crossing D enters
// "pending" without emitting yet: leaving during [D, menuDelay) commits the
// base cap once, while continuing to menuDelay opens the hold strip with the
// base cap as entry 0 (eliminating "eé" double-output). Command caps and panel
// chrome dwell at 1.5x delay behind a leave-before-rearm latch; emoji search
// dwells locally. All timing and chrome-trigger state logic lives here as pure
// functions pinned by tests/dwell.qml.

/// The delay's designed window, in milliseconds: 400 is faster than a
/// deliberate pause, 2000 slower than anyone would wait, ~800 reads as
/// "rest", not "brush". The setting is off by default; the delay only
/// matters to someone who turned it on.
var DELAY_MIN_MS = 400
var DELAY_MAX_MS = 2000
var DELAY_DEFAULT_MS = 800

/// How long the continued rest after reaching the base delay keeps arming the
/// column menu: at least HoldColumn.HOLD_THRESHOLD_MS, scaling with delay
/// (60% of delay) so slow-dwell users have ample time to move off a column cap
/// before the hold strip pops open.
var MENU_WINDOW_MS = HoldColumn.HOLD_THRESHOLD_MS
var MENU_WINDOW_SCALE = 0.6
/// Chrome and command caps dwell at 1.5x the typing delay so brushing across
/// the panel never closes it, flips pages, or toggles settings by accident.
var CHROME_DELAY_SCALE = 1.5
/// Diagonal approach grace (ms) after dwell opens the hold strip: clipping a
/// neighbouring cap en route to the strip does not dismiss it.
var MENU_APPROACH_GRACE_MS = 350
/// Pointer movement threshold (px) after picking from a hold strip before a
/// newly revealed cap underneath can arm a fresh dwell.
var POST_PICK_MOVE_PX = 6

/// The caps that are the panel's own commands rather than input. This
/// restates triggerSpecial's fixed cases (close, emoji, page, fn, caps),
/// the HoldColumn "restated, not re-derived, so the two cannot drift"
/// discipline; everything else carrying a `key` is a modifier or a keysym
/// cap, and both are input.
var COMMAND_CAPS = { close: true, page: true, emoji: true, fn: true, caps: true }
var SEARCH_KEYS = { BackSpace: true, Escape: true }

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

function menuWindowFor(delay) {
    return Math.max(MENU_WINDOW_MS, Math.round(delayFor(delay) * MENU_WINDOW_SCALE))
}

/// The menu deadline for a delay: the delay plus the scaled menu window.
function menuDelayFor(delay) {
    return delayFor(delay) + menuWindowFor(delay)
}

/// Chrome and command-cap dwell delay (1.5x typing delay).
function chromeDelayFor(delay) {
    return Math.round(delayFor(delay) * CHROME_DELAY_SCALE)
}

function isCommandCap(capData) {
    return !!(capData && capData.key && COMMAND_CAPS[capData.key] === true)
}

function capDelayFor(capData, delay) {
    return isCommandCap(capData) ? chromeDelayFor(delay) : delayFor(delay)
}

/// Whether a cap dwells at all (decisions §54 amended by §128).
/// - Command caps (close, page, emoji, fn, caps) dwell at chromeDelayFor even
///   when the helper is disconnected, behind a leave-before-rearm latch.
/// - During emoji search, character caps plus BackSpace/Escape/space dwell
///   locally without requiring helper readiness.
/// - Normal input caps require inputReady.
function eligible(capData, searchMode, inputReady) {
    if (!capData) return false
    if (capData.spacer === true) return false
    if (capData.unavailable === true) return false
    if (isCommandCap(capData)) return true
    if (searchMode === true) {
        if (!capData.key) return true
        return SEARCH_KEYS[capData.key] === true
    }
    if (inputReady !== true) return false
    return true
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

/// One deadline crossing.
/// - Columnless cap at `delay`: emits "press" and enters "done".
/// - Column cap at `delay`: enters "pending" and emits "ready" WITHOUT typing
///   the base letter yet, preventing "eé" double-output when the user keeps
///   resting for a variant; leaving during [delay, menuDelay) commits the base
///   cap via leave() -> "commit".
/// - Column cap at `menuDelay`: emits "menu" and enters "done".
function tick(state, now) {
    if (!state) return { action: "none", state: state }
    var elapsed = now - state.t0
    if (state.phase === "armed" && elapsed >= state.delay) {
        if (state.hasColumn) {
            return {
                action: "ready",
                state: {
                    t0: state.t0, delay: state.delay, menuDelay: state.menuDelay,
                    hasColumn: true, phase: "pending"
                }
            }
        }
        return {
            action: "press",
            state: {
                t0: state.t0, delay: state.delay, menuDelay: state.menuDelay,
                hasColumn: false, phase: "done"
            }
        }
    }
    if (state.phase === "pending" && elapsed >= state.menuDelay) {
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
/// once "pending". null when dead or finished.
function nextArmMs(state, now) {
    if (!state) return null
    if (state.phase === "done") return null
    var deadline = state.phase === "pending"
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

/// The pointer left the cap.
/// - While "armed": "cancel" (left before the delay).
/// - While "pending" (column cap crossed `delay` and left before `menuDelay`):
///   "commit" so the base character types cleanly without opening the strip.
/// - Once "done" or null: "none".
function leave(state) {
    if (state && state.phase === "pending")
        return { action: "commit", state: null }
    if (state && state.phase === "armed")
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

// ---- Pure chrome-dwell trigger reducer (§121) ----
//
// Drives DwellTrigger.qml so arming, latching, physical-click suppression,
// active-while-hovered latching (prevents Dwell switch turning itself back off),
// and delegate-reuse resets live in one tested pure state machine.

function chromeInitial() {
    return { armed: false, latched: false }
}

function chromeStep(state, event, ctx) {
    var s = state || chromeInitial()
    var active = !!(ctx && ctx.active)
    var hovered = !!(ctx && ctx.hovered)
    var canTrigger = !!(ctx && ctx.canTrigger)
    var delayMs = ctx && isFinite(ctx.delayMs) ? Math.max(1, Math.round(ctx.delayMs)) : DELAY_DEFAULT_MS

    if (event === "press") {
        // Physical press/click cancels any countdown and latches until leave
        // so releasing the button never re-arms and double-fires.
        return { state: { armed: false, latched: hovered }, op: "cancel", ms: 0 }
    }
    if (event === "hover") {
        if (!hovered)
            return { state: { armed: false, latched: false }, op: "cancel", ms: 0 }
        if (active && canTrigger && !s.latched)
            return { state: { armed: true, latched: false }, op: "arm", ms: delayMs }
        return { state: { armed: false, latched: s.latched }, op: "none", ms: 0 }
    }
    if (event === "active") {
        if (!active)
            return { state: { armed: false, latched: false }, op: "cancel", ms: 0 }
        // Becoming active while pointer is ALREADY resting (e.g. clicking the
        // Dwell switch ON) latches until leave so the control never self-toggles.
        if (hovered)
            return { state: { armed: false, latched: true }, op: "cancel", ms: 0 }
        return { state: { armed: false, latched: false }, op: "none", ms: 0 }
    }
    if (event === "canTrigger") {
        if (!canTrigger)
            return { state: { armed: false, latched: s.latched }, op: "cancel", ms: 0 }
        if (active && hovered && !s.latched && !s.armed)
            return { state: { armed: true, latched: false }, op: "arm", ms: delayMs }
        return { state: s, op: "none", ms: 0 }
    }
    if (event === "reset") {
        // Recycled delegate under hover (e.g. EmojiPage grid entry changed):
        // clear stale latch/countdown and arm cleanly for the new item.
        if (active && hovered && canTrigger)
            return { state: { armed: true, latched: false }, op: "arm", ms: delayMs }
        return { state: { armed: false, latched: false }, op: "cancel", ms: 0 }
    }
    if (event === "delay") {
        if (s.armed && active && hovered && canTrigger)
            return { state: { armed: true, latched: false }, op: "arm", ms: delayMs }
        return { state: s, op: "none", ms: 0 }
    }
    if (event === "fire") {
        if (s.armed && active && hovered && canTrigger)
            return { state: { armed: false, latched: true }, op: "fire", ms: 0 }
        return { state: { armed: false, latched: s.latched }, op: "cancel", ms: 0 }
    }
    return { state: s, op: "none", ms: 0 }
}
