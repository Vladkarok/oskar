.pragma library

// The keymap-share scheduler, pure: one share run is in flight at a
// time, launched FOR a generation; a newer generation arriving mid-run
// only updates the wish. The run's success records the generation IT
// launched — an old run's exit must never mark a newer map shared — and
// a pending wish is CONSUMED on success: the next run is scheduled
// immediately, so the newest map cannot sit unshared with nothing
// running and nothing retrying.
//
// Failures do not consume the wish. An ordinary failure is retried for
// the same generation in the same run, up to RETRY_LIMIT times spaced
// RETRY_DELAY_MS apart; then the run is given up loudly, and that
// self-heals on the next generation change — the guard relaunches
// because the shared generation no longer matches. Two refusals hold
// the run instead, and one gives it up at once (see `verdict`).
//
// The caller owns the retry timer and the socket; it executes the
// action a verdict names and assigns the returned state back.

var RETRY_LIMIT = 5
var RETRY_DELAY_MS = 400

function make(running, launched, wished, shared, attempts) {
    return { running: running, launched: launched, wished: wished,
             shared: shared, attempts: attempts }
}

/// `attempts` counts the consecutive failed runs of the current share:
/// the ladder's rung, reset by a success, by giving up and by a reset.
function initial() {
    return make(false, 0, 0, 0, 0)
}

/// A keymap was acknowledged: share it. Returns the next state plus
/// `start`, true when the caller must launch a run NOW (the run is for
/// `state.launched`). An ack at or below what is already shared — the
/// equal case, or a stale ack replayed by a fallback path — is no work
/// at all: it launches nothing and touches nothing.
function acked(state, generation) {
    if (generation <= 0 || generation <= state.shared) return { state: state, start: false }
    var wished = Math.max(state.wished, generation)
    if (state.running)
        return { state: make(true, state.launched, wished, state.shared, state.attempts), start: false }
    return { state: make(true, wished, wished, state.shared, state.attempts), start: true }
}

/// The run's verdict, from the helper's reply. Returns the next state,
/// the `action` the caller executes, and `log` ({level, text} or null),
/// the journal line the outcome owes:
///   "none"   nothing to do;
///   "start"  launch the run for `state.launched` now;
///   "retry"  launch the same run again after RETRY_DELAY_MS;
///   "hold"   the run stays owned and unretried until a connection reset;
///   "giveUp" the run ended unshared: say so where the user sees it.
///
/// The generation is only recorded as shared once the helper read it
/// back — marking it before would let any failure (a refusal, a
/// compositor that reads back something else) go unnoticed and
/// unretried, leaving the seat carrying two keymaps for the session.
function verdict(state, ok, reply) {
    // A verdict for a run the scheduler no longer owns (a connection
    // reset ended it) is a no-op, not a failed attempt restarting
    // retries the reset already cancelled.
    if (!state.running)
        return outcome(make(false, state.launched, state.wished, state.shared, 0), "none", null)
    if (ok) {
        // A pending newer generation is scheduled NOW: the newest map
        // must never sit unshared with nothing running.
        var shared = state.launched
        var pending = state.wished > shared
        return outcome(make(pending, pending ? state.wished : 0, state.wished, shared, 0),
                       pending ? "start" : "none", null)
    }
    var held = make(true, state.launched, state.wished, state.shared, 0)
    if (reply === "err no seat backend") {
        // No retry can grow a backend, and this helper keeps the one it
        // started with: the run stays owned — no later generation
        // launches another — until the connection reset clears the
        // scheduler for a helper that may have one. No hint either: it
        // is about a compositor that refuses, not one the helper cannot
        // reach.
        return outcome(held, "hold", line("warn", "[oskar] the published keymap is not shared: the"
            + " helper has no seat backend"))
    }
    if (reply === "err shutting down") {
        // The helper is on its way out and has put the user's kb_file
        // back itself; the connection reset that follows clears the
        // scheduler for the helper that replaces it. No retry, no hint.
        return outcome(held, "hold", line("log",
            "[oskar] the helper is shutting down; the share waits for the next one"))
    }
    if (reply === "err user keymap not restorable") {
        // The compositor carries a kb_file the helper could not put
        // back, so it will not take it over: retrying cannot change
        // that, and typing is unaffected (the helper's own device
        // types). Said at once, where the user sees it.
        return outcome(abandon(state, 0), "giveUp", line("warn",
            "[oskar] the published keymap is not shared: the"
            + " compositor's kb_file is not an absolute path, and the helper"
            + " would not be able to put it back"))
    }
    // Retried, then said out loud, because a seat left with two keymaps
    // is a defect the user will otherwise report as the layout switch
    // being broken.
    var attempts = state.attempts + 1
    if (attempts <= RETRY_LIMIT) {
        return outcome(make(true, state.launched, state.wished, state.shared, attempts),
                       "retry", null)
    }
    // The run is given up: release the scheduler's slot so the next
    // acknowledged generation can launch (a fresh map may succeed
    // where this one could not; the wish stays). The journal line is
    // for us; the user's symptom (layouts flipping on focus change) is
    // one of the most visible misbehaviors the panel has, so the
    // give-up is also said where the user can see it.
    return outcome(abandon(state, 0), "giveUp", line("error",
        "[oskar] could not give the compositor the published"
        + " keymap (" + reply + ", five attempts): the seat is"
        + " carrying two keymaps and a client's layout group will"
        + " reset on every focus change (decisions §35)."))
}

function outcome(state, action, log) {
    return { state: state, action: action, log: log }
}

function line(level, text) {
    return { level: level, text: text }
}

function abandon(state, attempts) {
    return make(false, 0, state.wished, state.shared, attempts)
}

/// The caller could not launch the run at all (no runtime directory, a
/// socket that would not take the line): the run ends unshared, the wish
/// stays, and the next ack launches for the newest generation — a fresh
/// map may succeed where the old one could not. The ladder is left as it
/// stands.
function runAbandoned(state) {
    return abandon(state, state.attempts)
}

/// The helper connection ended (a disconnect, or the watchdog's rebuild
/// of a socket that still reports itself connected): the scheduler's
/// world died with it. A restarted helper counts its installs from one
/// again, so the generation this panel last shared can come round a
/// second time and the once-per-generation guard would skip a keymap the
/// compositor has never seen from it; the path does not change, so
/// nothing else would make the compositor re-read the file either. A
/// stale run's verdict must not read as the next run's either: the reset
/// state owns no run, so that verdict is a no-op.
function connectionReset(state) {
    return initial()
}

/// The compositor was seen carrying something other than the published
/// map (the user's own kb_file, an explicit clear): the panel's record
/// of what is shared is void — everything else about a run in flight
/// stays, and the caller immediately asks to share again.
function displaced(state) {
    return make(state.running, state.launched, state.wished, 0, state.attempts)
}
