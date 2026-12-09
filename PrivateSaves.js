.pragma library

// Private-save queue, retry-once policy, stand-off filtering, and atomic
// 0600 writer script. Pure state transitions over `{ inFlight, queue,
// failedPaths }` so `PrivateSaves.qml` stays a thin Process adapter over the
// two 0700 dir makers and the single umask-077 temp+rename writer.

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
    return ["bash", "-c", PRIVATE_WRITE_SCRIPT, "oskar-private-write"]
        .concat(privateWriteArgs(path, payload))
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
        failedPaths: []
    }
}

function markFailed(failedPaths, path) {
    var out = failedPaths.filter(function (p) { return p !== path })
    out.push(path)
    return out
}

function clearFailed(failedPaths, path) {
    if (failedPaths.indexOf(path) === -1) return failedPaths
    return failedPaths.filter(function (p) { return p !== path })
}

/// Enqueue a write for `path`, or launch it immediately if the writer is
/// idle. While a write is in flight, a later save for the same path
/// replaces its queued entry (newest wins per path) while keeping FIFO
/// ordering across distinct paths.
function enqueue(state, path, payload) {
    if (state.inFlight !== null) {
        var nextQueue = state.queue.filter(function (entry) {
            return entry.path !== path
        })
        nextQueue.push({ path: path, payload: payload, retried: false })
        return {
            state: {
                inFlight: state.inFlight,
                queue: nextQueue,
                failedPaths: state.failedPaths
            },
            actions: []
        }
    }
    var inFlight = { path: path, payload: payload, retried: false }
    return {
        state: {
            inFlight: inFlight,
            queue: state.queue,
            failedPaths: state.failedPaths
        },
        actions: [{
            op: "startWrite",
            path: path,
            payload: payload,
            command: writeCommand(path, payload)
        }]
    }
}

/// Handle a dir maker's exit. While `opts.error` stands, the bad file is
/// never overwritten; a failed dir creation marks `opts.path` failed; a
/// healthy exit enqueues `opts.payload`.
function dirExited(state, opts) {
    if (opts.error)
        return { state: state, actions: [] }
    if (opts.exitCode !== 0 || opts.exitStatus !== 0) {
        var label = opts.kind === "config" ? "configuration" : "state"
        return {
            state: {
                inFlight: state.inFlight,
                queue: state.queue,
                failedPaths: markFailed(state.failedPaths, opts.path)
            },
            actions: [{
                op: "warn",
                text: "[oskar] could not create " + opts.dir + " - " + label + " not saved"
            }]
        }
    }
    return enqueue(state, opts.path, opts.payload)
}

/// Record one write's verdict (`ok`: landed; `!ok`: failed with reason
/// `why`) and drain the next healthy entry from the queue. A first failure
/// retries once unless a newer save for the same path is already queued; a
/// second failure marks that path in `failedPaths` until a later write to
/// that same path lands.
function finished(state, ok, why, unhealthyPaths) {
    var actions = []
    var failedPaths = state.failedPaths
    var queue = state.queue.slice()

    if (state.inFlight !== null) {
        if (ok) {
            failedPaths = clearFailed(failedPaths, state.inFlight.path)
        } else {
            actions.push({
                op: "warn",
                text: "[oskar] private write failed (" + why + ")"
                    + (state.inFlight.retried ? " — again" : ", retrying")
            })
            if (!state.inFlight.retried) {
                var hasNewer = false
                for (var q = 0; q < queue.length; q++) {
                    if (queue[q].path === state.inFlight.path)
                        hasNewer = true
                }
                if (!hasNewer) {
                    queue.push({
                        path: state.inFlight.path,
                        payload: state.inFlight.payload,
                        retried: true
                    })
                }
            } else {
                failedPaths = markFailed(failedPaths, state.inFlight.path)
            }
        }
    }

    var pick = nextPrivateWrite(queue, unhealthyPaths)
    for (var d = 0; d < pick.dropped.length; d++) {
        actions.push({
            op: "warn",
            text: "[oskar] " + pick.dropped[d]
                + " is not valid; its pending save is dropped and the file kept"
        })
    }

    var nextInFlight = null
    if (pick.next) {
        nextInFlight = {
            path: pick.next.path,
            payload: pick.next.payload,
            retried: pick.next.retried === true
        }
        actions.push({
            op: "startWrite",
            path: nextInFlight.path,
            payload: nextInFlight.payload,
            command: writeCommand(nextInFlight.path, nextInFlight.payload)
        })
    }

    return {
        state: {
            inFlight: nextInFlight,
            queue: pick.queue,
            failedPaths: failedPaths
        },
        actions: actions
    }
}
