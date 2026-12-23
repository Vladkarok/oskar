.pragma library

// Private-save queue, retry-once policy, stand-off filtering, echo
// recognition, and atomic 0600 writer script. Pure state transitions over
// `{ inFlight, queue, failedPaths, views }` so `PrivateSaves.qml` stays a
// thin Process adapter over the two 0700 dir makers and the single
// umask-077 temp+rename writer.

// The private writer's temp-file template and its matching sweep pattern.
// Both live here as one pair so the stale-temp sweep can never drift out of
// step with mktemp, and neither can ever carry a user-supplied filename or
// match a user's own file (a backup beside a dotfile-managed target). The
// sweep's pattern is the template's exact shape: ten `?` for ten `X`.
var PRIVATE_TEMP_TEMPLATE = ".oskar-save.XXXXXXXXXX"
var PRIVATE_TEMP_PATTERN = ".oskar-save.??????????"

// The private writer. $1 is the path, $2 the payload's byte count; the
// payload arrives on stdin. The write lands on the file the path RESOLVES
// to — a symlinked config.json or state.json is written through and the
// link survives — via a temp file beside the target renamed over it, only
// when the temp file holds exactly $2 bytes (a stdin that ended early,
// the shell dying mid-write, leaves a short file, removed instead). A
// target directory that cannot be written fails the save with nothing
// touched. Before writing, this writer's own temp files older than a
// minute (a writer killed before its trap ran) are removed: that exact
// name shape, regular files only, that directory only, no symlink
// followed (find's default).
var PRIVATE_WRITE_SCRIPT = "umask 077; target=$(readlink -f -- \"$1\") || exit 5; "
    + "[[ -n \"$target\" && ! -d \"$target\" ]] || exit 5; "
    + "dir=$(dirname -- \"$target\"); "
    + "[[ -d \"$dir\" && -w \"$dir\" ]] || exit 5; "
    + "find \"$dir\" -maxdepth 1 -type f -name '" + PRIVATE_TEMP_PATTERN + "' -mmin +1 -delete 2>/dev/null; "
    + "t=$(mktemp \"$dir/" + PRIVATE_TEMP_TEMPLATE + "\") || exit 5; "
    + "trap 'rm -f -- \"$t\"' EXIT; "
    + "cat > \"$t\" || exit 6; "
    + "[[ $(wc -c < \"$t\") == \"$2\" ]] || exit 6; "
    + "chmod 600 -- \"$t\" && mv -fT -- \"$t\" \"$target\""

// A directory OSKar creates is made 0700 in one step (no world-readable
// window, umask notwithstanding); one that already exists is left as it is.
var MAKE_DIR_SCRIPT = "[[ -d \"$1\" ]] || mkdir -p -m 700 -- \"$1\""

// Every run is bounded by GNU `timeout` (the §123 idiom): SIGTERM to its
// process group after 10 s, SIGKILL 2 s later.
var BOUND = ["timeout", "-k", "2", "10"]

function makeDirCommand(kind, dir) {
    return BOUND.concat(["bash", "-c", MAKE_DIR_SCRIPT, "oskar-" + kind + "-dir", String(dir)])
}

function utf8Bytes(text) {
    var s = String(text)
    var n = 0
    for (var i = 0; i < s.length; i++) {
        var c = s.charCodeAt(i)
        if (c < 0x80) n += 1
        else if (c < 0x800) n += 2
        else if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
            n += 4
            i += 1
        } else n += 3
    }
    return n
}

/// The private writer's positional arguments: the path, and the byte count
/// the payload arriving on stdin must have. A writer whose stdin ended
/// early (the shell died mid-write) holds fewer bytes and must not rename
/// its partial file over the good one.
function privateWriteArgs(path, payload) {
    return [String(path), String(utf8Bytes(payload))]
}

function writeCommand(path, payload) {
    return BOUND.concat(["bash", "-c", PRIVATE_WRITE_SCRIPT, "oskar-private-write"],
        privateWriteArgs(path, payload))
}

/// The private writer's next job: the queue's head whose path is healthy
/// now. A path in `unhealthy` holds a file the panel could not parse (an
/// external edit), and the README promises that file is preserved, so a
/// write queued or retried before the file turned bad is dropped here
/// rather than run; the queue carries on with the next path. Returns
/// { next: entry or null, queue: what is left, dropped: paths skipped }.
function nextPrivateWrite(queue, unhealthy, busyPaths) {
    var bad = unhealthy || []
    var busy = busyPaths || []
    var rest = (queue || []).slice()
    var dropped = []
    var held = []
    while (rest.length > 0) {
        var head = rest.shift()
        if (bad.indexOf(head.path) !== -1) {
            dropped.push(head.path)
        } else if (busy.indexOf(head.path) !== -1) {
            held.push(head)
        } else {
            return { next: head, queue: held.concat(rest), dropped: dropped }
        }
    }
    return { next: null, queue: held, dropped: dropped }
}

function create() {
    return {
        inFlight: null,
        queue: [],
        failedPaths: [],
        views: {}               // path -> what viewOf() describes
    }
}

// ---- one file's view: its saves, its reads, and what both have shown ----
//
// Every write comes back as a FileView reload, and reads are asynchronous:
// an echo of save 1 may land while save 2 is pending, or after it settled.
// Applying it would take 2 out of memory and then off the disk.

// Own payloads remembered per path. An echo older than this many saves is
// still caught by `stale` below.
var MAX_WRITTEN = 8

function viewOf(state, path) {
    return state.views[path] || {
        making: false,          // the dir maker is running for this path
        again: false,           // a newer save was asked for meanwhile
        initSave: null,         // { kind, dir } waiting for the initial read
        // FileView reads once at creation, and reload() does nothing while
        // a read is live: a change during one is queued, not dropped.
        reading: true,
        queued: false,
        stale: false,           // a write of ours overlapped the live read
        confirming: false,      // the live read began with nothing pending
        deferred: false,        // a read landed under a pending save
        broken: false,          // last read failed to load or parse (§114)
        written: [],            // own payloads launched, latest last
        known: undefined,       // the file as last seen; null: missing
        unsaved: false          // the live value's own save has failed
    }
}

function withView(state, path, patch) {
    var views = Object.assign({}, state.views)
    views[path] = Object.assign({}, viewOf(state, path), patch)
    return Object.assign({}, state, { views: views })
}

/// Whether a save for `path` has not settled: waiting for initial load,
/// its dir maker runs, its write is in flight, or it waits in the queue.
function savePending(state, path) {
    var view = viewOf(state, path)
    return view.making || view.initSave !== null
        || (state.inFlight !== null && state.inFlight.path === path)
        || state.queue.some(function (entry) { return entry.path === path })
}

/// The file changed (or `confirming`: must be looked at again now that
/// nothing is pending): one read at a time, a later one queued behind it.
function reloadRequested(state, path, confirming) {
    if (viewOf(state, path).reading)
        return { state: withView(state, path, { queued: true }), actions: [] }
    return {
        state: withView(state, path, {
            reading: true,
            stale: state.inFlight !== null && state.inFlight.path === path,
            confirming: confirming === true
        }),
        actions: [{ op: "reload", path: path }]
    }
}

/// Run the reloads that waited for their path's last pending save.
function settleReloads(step) {
    var state = step.state
    var actions = step.actions
    Object.keys(state.views).forEach(function (path) {
        if (!viewOf(state, path).deferred || savePending(state, path)) return
        var next = reloadRequested(withView(state, path, { deferred: false }), path)
        state = next.state
        actions = actions.concat(next.actions)
    })
    return { state: state, actions: actions }
}

function drain(state, actions, unhealthyPaths) {
    var bad = (unhealthyPaths || []).slice()
    var busy = []
    Object.keys(state.views).forEach(function (path) {
        var v = state.views[path]
        if (v.broken && bad.indexOf(path) === -1) bad.push(path)
        if (v.reading) busy.push(path)
    })

    var next = Object.assign({}, state)
    var out = actions.slice()

    if (next.inFlight !== null) {
        if (bad.length > 0 && next.queue.length > 0) {
            var kept = []
            next.queue.forEach(function (entry) {
                if (bad.indexOf(entry.path) !== -1) {
                    out.push({
                        op: "warn",
                        text: "[oskar] " + entry.path
                            + " is not valid; its pending save is dropped and the file kept"
                    })
                } else {
                    kept.push(entry)
                }
            })
            next.queue = kept
        }
        return settleReloads({ state: next, actions: out })
    }

    var pick = nextPrivateWrite(next.queue, bad, busy)
    next.queue = pick.queue
    pick.dropped.forEach(function (path) {
        out.push({
            op: "warn",
            text: "[oskar] " + path
                + " is not valid; its pending save is dropped and the file kept"
        })
    })
    if (pick.next === null)
        return settleReloads({ state: next, actions: out })

    var write = startWrite(next, {
        path: pick.next.path,
        payload: pick.next.payload,
        retried: pick.next.retried === true
    })
    return settleReloads({ state: write.state, actions: out.concat(write.actions) })
}

/// A read of `path` landed: `text` as read, `error` why it cannot be used
/// ("" when it can). `accept` says whether the panel takes the result, its
/// error included; false leaves the live value alone.
function loaded(state, path, text, error) {
    return landed(state, path, String(text), error || "")
}

/// A read of `path` found no file: `accept` is whether defaults stand now.
function missing(state, path) {
    return landed(state, path, null, "")
}

function landed(state, path, text, error) {
    var view = viewOf(state, path)
    var wasInitial = view.known === undefined
    var initSave = view.initSave
    var pending = savePending(state, path)
    var latest = view.written.length > 0 ? view.written[view.written.length - 1] : undefined
    var own = text !== null && view.written.indexOf(text) >= 0

    function finish(accept, patch, reread, launchInit, clearFail) {
        var next = withView(state, path, Object.assign({
            reading: false, queued: false, stale: false, confirming: false,
            deferred: view.deferred
        }, patch))
        if (clearFail) {
            next = Object.assign({}, next, {
                failedPaths: clearFailed(next.failedPaths, path)
            })
        }
        var actions = []
        if (launchInit) {
            var started = makeDir(next, {
                kind: launchInit.kind, dir: launchInit.dir, path: path
            })
            next = started.state
            actions = actions.concat(started.actions)
        }
        // Always honour a queued fileChanged immediately — even while a save
        // is pending — so a malformed external edit is read before any queued
        // write can launch (§114).
        if (reread || view.queued) {
            var rel = reloadRequested(next, path, reread)
            next = rel.state
            actions = actions.concat(rel.actions)
        }
        var drained = drain(next, actions, [])
        return { state: drained.state, actions: drained.actions, accept: accept }
    }

    // A file that does not parse or cannot be read stands off every pending
    // save at once (decisions §114), and whatever replaces it is external.
    if (error) {
        var writingThis = state.inFlight !== null && state.inFlight.path === path
        return finish(true, {
            broken: true, initSave: null, written: [], known: text,
            unsaved: false, deferred: writingThis
        }, view.stale && !writingThis, null, false)
    }
    // The first read of an existing file always wins: any save asked for
    // before it settled was held back so defaults could never overwrite it.
    if (wasInitial && text !== null)
        return finish(true, {
            broken: false, initSave: null, written: view.written,
            known: text, unsaved: false
        }, false, null, true)
    // First read found no file: if a change is already queued behind this
    // read, inspect it before releasing any held pre-load save so an
    // existing file created during startup is never overwritten.
    if (wasInitial && text === null) {
        if (view.queued)
            return finish(false, { broken: false }, false, null, false)
        if (initSave !== null)
            return finish(false, {
                broken: false, initSave: null, known: null
            }, false, initSave, false)
        return finish(true, {
            broken: false, initSave: null, known: null, written: [], unsaved: false
        }, false, null, true)
    }
    if (pending)
        return finish(false, { broken: false, deferred: true }, false, null, false)
    // Nothing is pending, but one of our writes overlapped this read, so
    // only the latest payload is known to be what the file holds now.
    if (view.stale && text !== latest)
        return finish(false, { broken: false }, true, null, false)
    // The live value could not be saved: ignore disk only while it still
    // matches what was last known on disk; confirm once if it matches an
    // earlier own write (could be a stale read or a genuine external revert).
    if (view.unsaved) {
        if (text === view.known)
            return finish(false, { broken: false }, false, null, false)
        if (own && !view.confirming)
            return finish(false, { broken: false }, true, null, false)
        return finish(true, {
            broken: false, written: [], known: text, unsaved: false
        }, false, null, true)
    }
    // An older save's echo; one fresh read says what the file holds now.
    if (own && text !== latest && !view.confirming)
        return finish(false, { broken: false }, true, null, false)
    return finish(true, {
        broken: false, written: text === latest ? [text] : [],
        known: text, unsaved: false
    }, false, null, true)
}

// ---- saves ----

function markFailed(failedPaths, path) {
    var out = failedPaths.filter(function (p) { return p !== path })
    out.push(path)
    return out
}

function clearFailed(failedPaths, path) {
    if (failedPaths.indexOf(path) === -1) return failedPaths
    return failedPaths.filter(function (p) { return p !== path })
}

/// Put `entry` in flight, remembering its payload as this path's latest.
function startWrite(state, entry) {
    var existing = state.views[entry.path]
    var nextState
    if (existing) {
        var written = existing.written.filter(function (text) { return text !== entry.payload })
        written.push(entry.payload)
        nextState = Object.assign(withView(state, entry.path, {
            written: written.slice(-MAX_WRITTEN),
            stale: existing.reading
        }), { inFlight: entry })
    } else {
        nextState = Object.assign({}, state, { inFlight: entry })
    }
    return {
        state: nextState,
        actions: [{
            op: "startWrite",
            path: entry.path,
            payload: entry.payload,
            command: writeCommand(entry.path, entry.payload)
        }]
    }
}

function makeDir(state, opts) {
    return {
        state: withView(state, opts.path, { making: true, again: false }),
        actions: [{
            op: "makeDir",
            kind: opts.kind,
            command: makeDirCommand(opts.kind, opts.dir)
        }]
    }
}

/// A save of `opts.path` was asked for: `opts.kind`'s dir maker runs first.
/// One already running serializes the newest value when it exits, so the
/// request only matters to it if it fails.
function saveRequested(state, opts) {
    var view = viewOf(state, opts.path)
    // Gate serialization on the initial read settling so pre-load defaults
    // can never be serialized over an existing file on disk.
    if (view.known === undefined) {
        return {
            state: withView(state, opts.path, {
                initSave: { kind: opts.kind, dir: opts.dir }
            }),
            actions: []
        }
    }
    if (view.making)
        return { state: withView(state, opts.path, { again: true }), actions: [] }
    return makeDir(state, opts)
}

/// Enqueue a write for `path`, or launch it immediately if the writer is
/// idle and no read of `path` is in flight. While a write is in flight (or
/// a read of `path` is checking for external/malformed changes), a later
/// save for the same path replaces its queued entry (newest wins per path)
/// while keeping FIFO ordering across distinct paths.
function enqueue(state, path, payload) {
    var entry = { path: path, payload: payload, retried: false }
    var existing = state.views[path]
    var next = existing ? withView(state, path, { unsaved: false }) : state
    var readingNow = existing ? existing.reading : false
    var brokenNow = existing ? existing.broken : false
    if (brokenNow) {
        return {
            state: next,
            actions: [{
                op: "warn",
                text: "[oskar] " + path
                    + " is not valid; its pending save is dropped and the file kept"
            }]
        }
    }
    if (state.inFlight === null && !readingNow) return startWrite(next, entry)
    return {
        state: Object.assign({}, next, {
            queue: next.queue.filter(function (queued) {
                return queued.path !== path
            }).concat([entry])
        }),
        actions: []
    }
}

/// Handle a dir maker's exit. While `opts.error` stands, the bad file is
/// never overwritten; a failed dir creation marks `opts.path` failed,
/// unless a newer save was asked for meanwhile, which then has its own
/// try; a healthy exit enqueues `opts.payload`.
function dirExited(state, opts) {
    var existing = state.views[opts.path]
    var again = existing ? existing.again : false
    var next = existing ? withView(state, opts.path, { making: false, again: false }) : state
    if (opts.error)
        return drain(next, [], [opts.path])
    if (opts.exitCode === 0 && opts.exitStatus === 0) {
        var step = enqueue(next, opts.path, opts.payload)
        return drain(step.state, step.actions, [])
    }

    var label = opts.kind === "config" ? "configuration" : "state"
    var warning = {
        op: "warn",
        text: "[oskar] could not create " + opts.dir + " - " + label + " not saved"
            + (opts.why ? " (" + opts.why + ")" : "")
    }
    if (again) {
        var retry = makeDir(next, opts)
        return { state: retry.state, actions: [warning].concat(retry.actions) }
    }
    var failedState = existing
        ? withView(next, opts.path, { unsaved: true })
        : next
    return drain(
        Object.assign({}, failedState, {
            failedPaths: markFailed(state.failedPaths, opts.path)
        }),
        [warning],
        []
    )
}

/// Record one write's verdict (`ok`: landed; `!ok`: failed with reason
/// `why`) and drain the next healthy entry from the queue. A first failure
/// retries once unless a newer save for the same path is already queued; a
/// second failure marks that path in `failedPaths` until a later write to
/// that same path lands (or an external edit is accepted).
function finished(state, ok, why, unhealthyPaths) {
    var actions = []
    var next = Object.assign({}, state, { inFlight: null })
    var done = state.inFlight

    if (done !== null && ok) {
        var existing = next.views[done.path]
        if (existing) {
            var wasMissing = existing.known === null
            next = withView(next, done.path, { known: done.payload })
            // Re-attach FileView's watcher immediately once a previously
            // missing file has been created (before draining any queued save),
            // so an intervening malformed external edit is caught first.
            if (wasMissing && !existing.reading) {
                var reattach = reloadRequested(next, done.path, false)
                next = reattach.state
                actions = actions.concat(reattach.actions)
            }
        }
        // A newer save that already failed is not made good by an older one.
        if (!existing || !viewOf(next, done.path).unsaved)
            next.failedPaths = clearFailed(state.failedPaths, done.path)
    } else if (done !== null) {
        actions.push({
            op: "warn",
            text: "[oskar] private write failed (" + why + ")"
                + (done.retried ? " — again" : ", retrying")
        })
        var hasNewer = state.queue.some(function (entry) {
            return entry.path === done.path
        })
        if (done.retried) {
            if (!hasNewer && next.views[done.path])
                next = withView(next, done.path, { unsaved: true })
            next.failedPaths = markFailed(state.failedPaths, done.path)
        } else if (!hasNewer) {
            next.queue = state.queue.concat([{
                path: done.path, payload: done.payload, retried: true
            }])
        }
    }

    return drain(next, actions, unhealthyPaths)
}
