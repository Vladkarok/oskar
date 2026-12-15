.pragma library

// Pure dictation availability and toggle state machine (decisions §123).
//
// Follows Omarchy's own dictation contract (`/usr/bin/omarchy-dictation` and
// `/usr/share/omarchy/default/hypr/bindings/dictation.lua`): reads the default
// backend name from `$XDG_CONFIG_HOME/omarchy/defaults/dictation`, probes that
// `omarchy-dictation`, its adapter `omarchy-dictation-<backend>`, and the
// `<backend>` program itself are installed, and toggles via
// `omarchy-dictation toggle` under GNU `timeout`. No backend (superwhisper,
// voxtype, hex, or any future adapter) is hardcoded here.

var BACKEND_RE = /^[a-z0-9][a-z0-9-]*$/

// Quickshell's Process signals only the direct PID, and its destructor
// SIGKILLs it. `omarchy-dictation` is a bash wrapper that runs the backend
// adapter as a child, so the toggle runs under GNU `timeout` (no
// `--foreground`): it leads its own process group and forwards SIGTERM, from
// its own deadline or from Process.running = false, to that group, then
// SIGKILLs the group after the kill-after grace. That bounds a hung `flock` or
// adapter run. OSKar deliberately signals nothing beyond `timeout` itself (no
// `kill -- -pgid`, no cgroup teardown): adapters such as
// `omarchy-dictation-hex` start long-lived daemons (`hex start`) on first use
// that belong to Omarchy's dictation backend, not to OSKar. An adapter that
// ignores SIGTERM or outlives the shell stays under that backend's lifecycle.
// `hex` transcribes synchronously on stop, so the limit allows a full utterance.
var TOGGLE_LIMIT_S = 60
var TOGGLE_KILL_AFTER_S = 2
var TOGGLE_COMMAND = ["timeout", "-k", String(TOGGLE_KILL_AFTER_S),
    String(TOGGLE_LIMIT_S), "omarchy-dictation", "toggle"]
// The host's watchdog is only a backstop behind `timeout`'s own deadline and
// escalation, so it fires after both have had their turn.
var TOGGLE_WATCHDOG_MS = (TOGGLE_LIMIT_S + TOGGLE_KILL_AFTER_S + 3) * 1000
// After the host's own SIGTERM, wait past `timeout`'s kill-after before
// SIGKILLing `timeout` itself: a SIGKILLed `timeout` cannot pass anything on.
var TOGGLE_KILL_GRACE_MS = (TOGGLE_KILL_AFTER_S + 2) * 1000
var PROBE_SCRIPT =
    'command -v omarchy-dictation >/dev/null 2>&1 && ' +
    'command -v "omarchy-dictation-$1" >/dev/null 2>&1 && ' +
    'command -v "$1" >/dev/null 2>&1'

// Parse the first line of `omarchy/defaults/dictation` strictly to match
// `dictation.lua` (`file:read("*l")` + `^[a-z0-9][a-z0-9-]*$`) and
// `omarchy-default-dictation`: split on LF only so CRLF or extra whitespace
// that Omarchy's own reader rejects can never produce a broken visible chip.
function parseBackend(raw) {
    if (typeof raw !== "string") return ""
    var nl = raw.indexOf("\n")
    var first = nl === -1 ? raw : raw.slice(0, nl)
    return BACKEND_RE.test(first) ? first : ""
}

// Resolve `$XDG_CONFIG_HOME/omarchy/defaults/dictation`, ignoring a relative
// `XDG_CONFIG_HOME` per the XDG Base Directory Specification.
function configPath(xdgConfigHome, home) {
    var base = ""
    if (typeof xdgConfigHome === "string" && xdgConfigHome.charAt(0) === "/") {
        base = xdgConfigHome
    } else if (typeof home === "string" && home.charAt(0) === "/") {
        base = home.replace(/\/+$/, "") + "/.config"
    }
    if (base === "") return ""
    return base.replace(/\/+$/, "") + "/omarchy/defaults/dictation"
}

// Fixed-script argv probe; `backend` passes strictly as positional `$1`,
// never interpolated into shell text.
function probeCommand(backend) {
    var valid = parseBackend(backend)
    if (valid === "") return null
    return ["sh", "-c", PROBE_SCRIPT, "--", valid]
}

function initial() {
    return {
        backend: "",
        available: false,
        probed: false,
        ready: false,
        probeSeq: 0,
        probeRunSeq: 0,
        probing: false,
        probeDirty: false,
        toggleSeq: 0,
        toggleRunSeq: 0,
        toggling: false
    }
}

function clone(s) {
    return {
        backend: s.backend,
        available: s.available,
        probed: s.probed,
        ready: s.ready,
        probeSeq: s.probeSeq,
        probeRunSeq: s.probeRunSeq,
        probing: s.probing,
        probeDirty: s.probeDirty,
        toggleSeq: s.toggleSeq,
        toggleRunSeq: s.toggleRunSeq,
        toggling: s.toggling
    }
}

function startProbe(next, actions) {
    var cmd = probeCommand(next.backend)
    if (!cmd) {
        next.available = false
        next.probed = false
        next.probeDirty = false
        return
    }
    next.probeSeq += 1
    next.probeRunSeq = next.probeSeq
    next.probing = true
    next.probeDirty = false
    actions.push({ op: "startProbe", seq: next.probeSeq, command: cmd })
}

// Pure transition: `(state, event) -> { state, actions }`.
//
// `probing` and `toggling` track the physical Process slots via `probeRunSeq`
// and `toggleRunSeq` so a second run never starts on top of a stopping Process.
// `probed` remembers that the current backend was already checked (available
// or not), keeping steady-state re-opens strictly zero-process even on stock
// Omarchy where `defaults/dictation` ships naming a backend not yet installed.
function step(state, event) {
    var next = clone(state || initial())
    var actions = []
    if (!event || typeof event.type !== "string") {
        return { state: next, actions: actions }
    }

    switch (event.type) {
    case "configLoaded": {
        var backend = parseBackend(event.text)
        if (backend === "") {
            next.backend = ""
            next.available = false
            next.probed = false
            next.probeDirty = false
            if (next.probing) {
                next.probeSeq += 1
                actions.push({ op: "stopProbe" })
            }
            break
        }
        var changed = backend !== next.backend
        var diskReprobe = event.changedOnDisk === true && !next.available
        if (changed) {
            next.backend = backend
            next.available = false
            next.probed = false
            next.probeDirty = true
            if (next.probing) {
                next.probeSeq += 1
                actions.push({ op: "stopProbe" })
            } else if (next.ready) {
                startProbe(next, actions)
            }
        } else if (!next.probed || next.probeDirty || diskReprobe) {
            // Probe on initial load, after a failed toggle, or when the
            // defaults file was rewritten on disk while unavailable (e.g.
            // `omarchy-dictation-use` after installing a backend). Steady-state
            // re-reads of an already probed backend spawn nothing.
            if (!next.probing) {
                if (next.ready) startProbe(next, actions)
                else next.probeDirty = true
            } else if (diskReprobe) {
                // An on-disk rewrite arrived while a pre-install probe was
                // already in flight: chain one fresh probe once it exits.
                next.probeDirty = true
            }
        }
        break
    }

    case "configMissing": {
        next.backend = ""
        next.available = false
        next.probed = false
        next.probeDirty = false
        if (next.probing) {
            next.probeSeq += 1
            actions.push({ op: "stopProbe" })
        }
        break
    }

    case "opened": {
        next.ready = true
        if (next.backend !== "" && (!next.probed || next.probeDirty) && !next.probing) {
            startProbe(next, actions)
        }
        break
    }

    case "probeExited": {
        if (!next.probing || event.seq !== next.probeRunSeq) break
        var current = event.seq === next.probeSeq
        next.probing = false
        next.probeRunSeq = 0
        if (current) {
            next.probed = true
            next.available = event.ok === true
        }
        if (next.ready && next.probeDirty && next.backend !== "") {
            startProbe(next, actions)
        }
        break
    }

    case "probeTimedOut": {
        if (!next.probing || event.seq !== next.probeSeq) break
        next.probeSeq += 1
        next.probed = true
        next.available = false
        next.probeDirty = false
        actions.push({ op: "stopProbe" })
        break
    }

    case "toggle": {
        if (!next.available || next.toggling) break
        next.toggleSeq += 1
        next.toggleRunSeq = next.toggleSeq
        next.toggling = true
        actions.push({ op: "startToggle", seq: next.toggleSeq, command: TOGGLE_COMMAND })
        break
    }

    case "toggleExited": {
        if (!next.toggling || event.seq !== next.toggleRunSeq) break
        var toggleCurrent = event.seq === next.toggleSeq
        next.toggling = false
        next.toggleRunSeq = 0
        if (toggleCurrent && event.ok !== true) {
            actions.push({ op: "notifyFailed" })
            if (next.backend !== "") {
                next.probeDirty = true
                if (!next.probing && next.ready) startProbe(next, actions)
            }
        }
        break
    }

    case "toggleTimedOut": {
        if (!next.toggling || event.seq !== next.toggleSeq) break
        next.toggleSeq += 1
        actions.push({ op: "stopToggle" })
        actions.push({ op: "notifyFailed" })
        if (next.backend !== "") {
            next.probeDirty = true
            if (!next.probing && next.ready) startProbe(next, actions)
        }
        break
    }

    case "destroyed": {
        next.ready = false
        next.probeDirty = false
        if (next.probing) {
            next.probeSeq += 1
            actions.push({ op: "stopProbe" })
        }
        if (next.toggling) {
            next.toggleSeq += 1
            actions.push({ op: "stopToggle" })
        }
        break
    }
    }

    return { state: next, actions: actions }
}
