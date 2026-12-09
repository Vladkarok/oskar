.pragma library
.import "ModifierReducer.js" as Modifiers

// Paste-chord lifecycle, Wine 35 ms pacer, lock-drift assumptions check,
// compensating releases and ack-guard orchestration — pure.
//
// PasteChords.qml keeps only the two timers (35 ms Wine pace tick, 12 s
// helper-silence guard) and executes the returned actions in order after
// committing the new state.
//
// State:
//   phase:    "idle" | "dispatching" | "paced" | "awaiting"
//   allLines: full chord lines for an active paced dispatch
//   sent:     how many lines of `allLines` were successfully written
//   locks:    locked modifier names when the paced chord was planned
//   done:     the verdict callback for an active paced dispatch

function initial() {
    return {
        phase: "idle",
        allLines: [],
        sent: 0,
        locks: [],
        done: null
    }
}

function isPacing(state) {
    return !!state && state.phase === "paced"
}

function lockedModifiers(modifierState) {
    var locks = []
    if (!modifierState) return locks
    for (var i = 0; i < Modifiers.ORDER.length; i++) {
        var name = Modifiers.ORDER[i]
        if (modifierState[name] === "locked") locks.push(name)
    }
    return locks
}

/// The chord's assumptions still hold while no key press interleaved and
/// the locked-modifier set is exactly the one its lines planned around.
function assumptionsHold(state, modifierState) {
    if (!modifierState || modifierState.pending) return false
    var planned = state && Array.isArray(state.locks) ? state.locks : []
    for (var i = 0; i < Modifiers.ORDER.length; i++) {
        var name = Modifiers.ORDER[i]
        var lockedNow = modifierState[name] === "locked"
        var lockedThen = planned.indexOf(name) !== -1
        if (lockedNow !== lockedThen) return false
    }
    return true
}

/// What an interrupted paced chord owes the device: an "up" for every
/// "down" the abort's prefix pressed without pairing, in reverse press
/// order. A prefix "up" whose restoring "down" never went out is owed
/// NOTHING here — an aborted transaction converges by lifting (the caller
/// follows with a releaseAll), never by re-pressing a lock whose state the
/// abort is about to reset anyway.
function compensatingReleases(lines, sentCount) {
    var chord = Array.isArray(lines) ? lines : []
    var sent = chord.slice(0, Math.max(0, Math.min(sentCount, chord.length)))
    var open = []
    var lifted = []
    for (var i = 0; i < sent.length; i++) {
        var line = String(sent[i])
        if (line.indexOf("down ") === 0) {
            var pressed = line.slice(5)
            if (lifted.indexOf(pressed) !== -1)
                lifted.splice(lifted.indexOf(pressed), 1)
            else
                open.push(pressed)
        } else if (line.indexOf("up ") === 0) {
            var rising = line.slice(3)
            if (open.indexOf(rising) !== -1)
                open.splice(open.indexOf(rising), 1)
            else
                lifted.push(rising)
        }
    }
    var releases = []
    for (var r = open.length - 1; r >= 0; r--)
        releases.push("up " + open[r])
    return releases
}

/// Begin a paste request. Refuses cleanly while any non-idle phase owns the
/// lane, without touching the running paste's tracking.
function begin(state, wmClass, done) {
    var callback = done || function () {}
    if (state.phase !== "idle") {
        return {
            state: state,
            refused: true,
            actions: [{ op: "report", done: callback, success: false }]
        }
    }
    var cls = String(wmClass || "")
    var chord = Modifiers.pasteChordForClass(cls)
    var wine = Modifiers.usesWinePasteChord(cls.toLowerCase())
    return {
        state: {
            phase: "dispatching",
            allLines: [],
            sent: 0,
            locks: [],
            done: null
        },
        refused: false,
        cls: cls,
        chord: chord,
        wine: wine,
        event: {
            type: "paste",
            ctrl: chord.ctrl === true,
            shift: chord.shift === true,
            position: chord.position
        },
        done: callback,
        actions: [{ op: "chordStart" }]
    }
}

/// Commit a Wine paced chord after collecting the reducer's lines. Zero
/// lines means the reducer refused (pending key or input not ready).
function commitPaced(state, lines, modifierState, done) {
    var all = Array.isArray(lines) ? lines.slice() : []
    if (state.phase !== "dispatching" || all.length === 0) {
        return {
            state: initial(),
            accepted: false,
            actions: [{ op: "report", done: done, success: false }]
        }
    }
    return {
        state: {
            phase: "paced",
            allLines: all,
            sent: 0,
            locks: lockedModifiers(modifierState),
            done: done
        },
        accepted: true,
        actions: [{ op: "armPace" }]
    }
}

/// Commit an immediate (non-Wine) chord after writing its lines.
function commitImmediate(state, sentCount, wroteAll, done) {
    if (state.phase !== "dispatching" || sentCount <= 0 || !wroteAll) {
        return {
            state: initial(),
            accepted: false,
            actions: [{ op: "report", done: done, success: false }]
        }
    }
    return {
        state: {
            phase: "awaiting",
            allLines: [],
            sent: 0,
            locks: [],
            done: null
        },
        accepted: true,
        actions: [
            { op: "armChord", done: done },
            { op: "armGuard" }
        ]
    }
}

/// Abort an active paced chord: stop the pacer, emit compensating releases
/// for the sent prefix, releaseAll to converge modifier state, and report
/// cancellation.
function abortPaced(state) {
    var owed = compensatingReleases(state.allLines, state.sent)
    var actions = [{ op: "stopPace" }]
    for (var i = 0; i < owed.length; i++)
        actions.push({ op: "sendChoked", line: owed[i] })
    actions.push({ op: "releaseAll" })
    if (state.done)
        actions.push({ op: "report", done: state.done, success: false })
    return {
        state: initial(),
        actions: actions
    }
}

/// One 35 ms Wine pace tick. Returns either the next line to write or an
/// abort program if readiness or lock assumptions no longer hold.
function paceTick(state, inputReady, modifierState) {
    if (state.phase !== "paced")
        return { state: state, actions: [] }
    if (state.sent >= state.allLines.length) {
        var failActions = [{ op: "stopPace" }]
        if (state.done)
            failActions.push({ op: "report", done: state.done, success: false })
        return { state: initial(), actions: failActions }
    }
    if (!inputReady || !assumptionsHold(state, modifierState))
        return abortPaced(state)
    return {
        state: state,
        actions: [{ op: "sendPaceLine", line: state.allLines[state.sent] }]
    }
}

/// Outcome of writing the paced tick's line. A failed write leaves `sent`
/// untouched and aborts (compensating only the previously sent prefix).
function paceLineResult(state, wrote) {
    if (state.phase !== "paced")
        return { state: state, actions: [] }
    if (!wrote)
        return abortPaced(state)
    var nextSent = state.sent + 1
    if (nextSent < state.allLines.length) {
        return {
            state: {
                phase: "paced",
                allLines: state.allLines,
                sent: nextSent,
                locks: state.locks,
                done: state.done
            },
            actions: [{ op: "armPace" }]
        }
    }
    var done = state.done
    return {
        state: {
            phase: "awaiting",
            allLines: [],
            sent: 0,
            locks: [],
            done: null
        },
        actions: [
            { op: "armChord", done: done },
            { op: "armGuard" }
        ]
    }
}

/// Arm the helper-ack wait directly (used by tests and commitImmediate).
function armAwaiting(state, done) {
    if (!done) return { state: state, actions: [] }
    return {
        state: {
            phase: "awaiting",
            allLines: [],
            sent: 0,
            locks: [],
            done: null
        },
        actions: [
            { op: "armChord", done: done },
            { op: "armGuard" }
        ]
    }
}

/// The helper answered the chord's final line.
function ackCompleted(state, done, success) {
    var actions = [{ op: "stopGuard" }]
    if (done) actions.push({ op: "report", done: done, success: success })
    return { state: initial(), actions: actions }
}

/// A command ahead of the chord's final line was answered: reset the silence guard.
function laneAdvanced(hasChordDone) {
    return { actions: hasChordDone ? [{ op: "armGuard" }] : [] }
}

/// The connection died or the silence guard fell back: settle failed.
function ackTimedOut(state, done) {
    var actions = [{ op: "settleChord" }, { op: "stopGuard" }]
    if (done) actions.push({ op: "report", done: done, success: false })
    return { state: initial(), actions: actions }
}
