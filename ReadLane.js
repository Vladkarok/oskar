.pragma library

// The bookkeeping of one bounded one-shot read: one Process, one run at a
// time. Pure: BoundedRead.qml hands in what the Process did and executes
// the actions returned; nothing here touches a Process.
//
// The rules:
//   - A request on an idle lane starts one run, numbered.
//   - A request during a live run kills it (the run RETIRES) and waits:
//     the Process is reusable only once the killed run's exit lands, and a
//     start issued before that exit races it — the restart can be consumed
//     as the dead run's exit, so a killed process is never re-armed inline
//     (decisions §107). Requests that arrive in the kill window replace the
//     waiting one: the newest wins.
//   - A retired run's output is never delivered: its bytes describe a
//     clipboard the caller has already moved past.
//   - The retired exit hands the waiting request back to the caller
//     ("redrive"), which issues it again as a fresh request; with nothing
//     waiting the exit is reported bare ("retired").
//   - The watchdog only reports a live run's expiry; whether it is killed
//     (retired, or aborted with its exit still answered) is the caller's
//     decision: its own machine judges the timeout.
//
// state: { run, live, started, retiring, tag, queued }
//   run       the number of the newest run started
//   live      a run is in flight on the Process (retiring or not)
//   started   that run's Process reported started
//   retiring  that run was killed; its exit is awaited and not delivered
//   tag       the caller's opaque tag for the live run
//   queued    { tag } of the request waiting for the retired exit, or null
//
// Every step returns { state, actions }; an action is one of
//   { op: "start", run, tag }           arm the Process for this run
//   { op: "kill" }                      kill the run's process group
//   { op: "stop" }                      stop a run that never started
//   { op: "answer", tag, exitCode, text } the live run's output
//   { op: "redrive", tag }              the waiting request, handed back
//   { op: "retired" }                   a retired exit with nothing waiting
//   { op: "timedOut", tag }             the live run outlived its window

function initial() {
    return { run: 0, live: false, started: false, retiring: false,
        tag: undefined, queued: null }
}

function withFields(state, fields) {
    var next = {}
    for (var k in state) next[k] = state[k]
    for (var f in fields) next[f] = fields[f]
    return next
}

// Whether a new run cannot start now. `alive` is the Process's own running
// fact: a live run whose Process stopped without an exit (a spawn that
// failed) does not block, but the kill window always does — the retired
// exit is what makes the Process reusable.
function busy(state, alive) {
    return state.retiring || (state.live && !!alive)
}

function request(state, tag, alive) {
    if (state.retiring)
        return { state: withFields(state, { queued: { tag: tag } }), actions: [] }
    if (state.live && alive)
        return {
            state: withFields(state, { retiring: true, queued: { tag: tag } }),
            actions: [{ op: "kill" }]
        }
    var run = state.run + 1
    return {
        state: { run: run, live: true, started: false, retiring: false,
            tag: tag, queued: null },
        actions: [{ op: "start", run: run, tag: tag }]
    }
}

function started(state, run) {
    if (!state.live || run !== state.run) return state
    return withFields(state, { started: true })
}

// Retire the live run without queueing anything. A run whose Process has
// not reported started is killed and awaited when `killUnstarted`, and
// otherwise stopped and abandoned at once: a Process that never started
// may never report an exit to wait for.
function retire(state, killUnstarted) {
    if (!state.live || state.retiring) return { state: state, actions: [] }
    if (state.started || killUnstarted)
        return { state: withFields(state, { retiring: true }), actions: [{ op: "kill" }] }
    return {
        state: withFields(state, { live: false, started: false, tag: undefined }),
        actions: [{ op: "stop" }]
    }
}

// Kill the live run without retiring it: the run stays live, nothing is
// queued behind it, and its exit is still delivered as its answer. For a
// caller whose own machine has already settled that run and refuses the
// late answer by its tag.
function abort(state) {
    if (!state.live || state.retiring) return { state: state, actions: [] }
    return { state: state, actions: [{ op: "kill" }] }
}

function exited(state, run, exitCode, text) {
    if (!state.live || run !== state.run) return { state: state, actions: [] }
    var idle = withFields(state, { live: false, started: false, retiring: false,
        tag: undefined, queued: null })
    if (state.retiring) {
        if (state.queued)
            return { state: idle, actions: [{ op: "redrive", tag: state.queued.tag }] }
        return { state: idle, actions: [{ op: "retired" }] }
    }
    return { state: idle,
        actions: [{ op: "answer", tag: state.tag, exitCode: exitCode, text: text }] }
}

function timedOut(state, run) {
    if (!state.live || state.retiring || run !== state.run)
        return { state: state, actions: [] }
    return { state: state, actions: [{ op: "timedOut", tag: state.tag }] }
}

// Synchronous spawn refusal (`proc.running` stayed false right after setting
// `running = true`): no exit signal will arrive, so settle the live run as
// exit -1 and free the lane immediately.
function spawnFailed(state, run) {
    if (!state.live || state.retiring || run !== state.run)
        return { state: state, actions: [] }
    var idle = withFields(state, { live: false, started: false, retiring: false,
        tag: undefined, queued: null })
    return { state: idle,
        actions: [{ op: "answer", tag: state.tag, exitCode: -1, text: "" }] }
}

// The R2 pipelines run as `setsid bash -c "..."`, so the direct child is a
// session and process-group LEADER and cancellation must kill the whole
// group: killing only the shell leaves wl-paste and head orphaned with
// stdout still open, one stalled reader accumulating per attempt. Null
// when there is no pid to name; the host then signals the Process itself.
function killCommand(pid) {
    var n = Number(pid)
    if (!(n > 0)) return null
    return ["kill", "-9", "--", "-" + String(n)]
}
