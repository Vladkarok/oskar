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
function nextPrivateWrite(queue, unhealthy) {
    var bad = unhealthy || []
    var rest = (queue || []).slice()
    var dropped = []
    while (rest.length > 0) {
        var head = rest.shift()
        if (bad.indexOf(head.path) === -1)
            return { next: head, queue: rest, dropped: dropped }
        dropped.push(head.path)
    }
    return { next: null, queue: rest, dropped: dropped }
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
        // FileView reads once at creation, and reload() does nothing while
        // a read is live: a change during one is queued, not dropped.
        reading: true,
        queued: false,
        stale: false,           // a write of ours overlapped the live read
        confirming: false,      // the live read began with nothing pending
        deferred: false,        // a read landed under a pending save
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

/// Whether a save for `path` has not settled: its dir maker runs, its write
/// is in flight, or it waits in the queue.
function savePending(state, path) {
    return viewOf(state, path).making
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
    var pending = savePending(state, path)
    var latest = view.written.length > 0 ? view.written[view.written.length - 1] : undefined
    var own = text !== null && view.written.indexOf(text) >= 0

    function verdict(accept, patch, reread) {
        var next = withView(state, path, Object.assign({
            reading: false, queued: false, stale: false, confirming: false,
            deferred: view.deferred || (view.queued && pending)
        }, patch))
        var step = reread || (view.queued && !pending)
            ? reloadRequested(next, path, reread) : { state: next, actions: [] }
        return { state: step.state, actions: step.actions, accept: accept }
    }
    function take(written) {
        return verdict(true, { written: written, known: text, unsaved: false }, false)
    }

    // A file that does not parse stands off every pending save at once
    // (decisions §114), and whatever replaces it is an external edit.
    if (error)
        return verdict(true, { written: [], known: text, unsaved: false,
            deferred: pending }, view.stale && !pending)
    // The first read of an existing file is always taken: holding it back
    // would let the pending save write the defaults over it.
    if (view.known === undefined && text !== null)
        return take(view.written)
    if (pending)
        return verdict(false, { deferred: true,
            known: view.known === undefined ? null : view.known }, false)
    // Nothing is pending, but one of our writes overlapped this read, so
    // only the latest payload is known to be what the file holds now.
    if (view.stale && text !== latest)
        return verdict(false, {}, true)
    // The live value could not be saved and the file has not changed
    // since: nobody else's edit is here to replace it.
    if (view.unsaved && (own || text === view.known))
        return verdict(false, {}, false)
    // An older save's echo; one fresh read says what the file holds now.
    if (own && text !== latest && !view.confirming)
        return verdict(false, {}, true)
    return take(text === latest ? [text] : [])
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
    var view = viewOf(state, entry.path)
    var written = view.written.filter(function (text) { return text !== entry.payload })
    written.push(entry.payload)
    return {
        state: Object.assign(withView(state, entry.path, {
            written: written.slice(-MAX_WRITTEN),
            stale: view.reading
        }), { inFlight: entry }),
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
    if (viewOf(state, opts.path).making)
        return { state: withView(state, opts.path, { again: true }), actions: [] }
    return makeDir(state, opts)
}

/// Enqueue a write for `path`, or launch it immediately if the writer is
/// idle. While a write is in flight, a later save for the same path
/// replaces its queued entry (newest wins per path) while keeping FIFO
/// ordering across distinct paths.
function enqueue(state, path, payload) {
    var entry = { path: path, payload: payload, retried: false }
    var next = withView(state, path, { unsaved: false })
    if (state.inFlight === null) return startWrite(next, entry)
    return {
        state: Object.assign(next, {
            queue: state.queue.filter(function (queued) {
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
    var again = viewOf(state, opts.path).again
    var next = withView(state, opts.path, { making: false, again: false })
    if (opts.error)
        return settleReloads({ state: next, actions: [] })
    if (opts.exitCode === 0 && opts.exitStatus === 0)
        return settleReloads(enqueue(next, opts.path, opts.payload))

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
    return settleReloads({
        state: Object.assign(withView(next, opts.path, { unsaved: true }), {
            failedPaths: markFailed(state.failedPaths, opts.path)
        }),
        actions: [warning]
    })
}

/// Record one write's verdict (`ok`: landed; `!ok`: failed with reason
/// `why`) and drain the next healthy entry from the queue. A first failure
/// retries once unless a newer save for the same path is already queued; a
/// second failure marks that path in `failedPaths` until a later write to
/// that same path lands.
function finished(state, ok, why, unhealthyPaths) {
    var actions = []
    var next = Object.assign({}, state, { inFlight: null })
    var done = state.inFlight

    if (done !== null && ok) {
        next = withView(next, done.path, { known: done.payload })
        // A newer save that already failed is not made good by an older one.
        if (!viewOf(next, done.path).unsaved)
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
            if (!hasNewer) next = withView(next, done.path, { unsaved: true })
            next.failedPaths = markFailed(state.failedPaths, done.path)
        } else if (!hasNewer) {
            next.queue = state.queue.concat([{
                path: done.path, payload: done.payload, retried: true
            }])
        }
    }

    var pick = nextPrivateWrite(next.queue, unhealthyPaths)
    next.queue = pick.queue
    pick.dropped.forEach(function (path) {
        actions.push({
            op: "warn",
            text: "[oskar] " + path
                + " is not valid; its pending save is dropped and the file kept"
        })
    })
    if (pick.next === null)
        return settleReloads({ state: next, actions: actions })

    var write = startWrite(next, {
        path: pick.next.path,
        payload: pick.next.payload,
        retried: pick.next.retried === true
    })
    return settleReloads({ state: write.state, actions: actions.concat(write.actions) })
}
