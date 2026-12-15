import QtQuick
import Quickshell
import Quickshell.Io
import "Dictation.js" as Dictation

// Thin QML host adapter over `Dictation.js` (decisions §123): watches
// Omarchy's default dictation config file, runs a bounded probe to confirm
// the configured backend is installed, and invokes `omarchy-dictation toggle`
// (under GNU `timeout`, which bounds the run and signals its process group)
// on click. Activated only after `panelPainted` so panel load and open latency
// stay untouched.
Item {
    id: host

    property bool active: false

    // Named `machine` rather than `state` to avoid shadowing `QQuickItem::state`.
    property var machine: Dictation.initial()
    readonly property bool available: machine.available
    readonly property bool busy: machine.toggling
    readonly property string backend: machine.backend
    property bool shuttingDown: false

    // Queue same-path reloads arriving while FileView already has a read in
    // flight so rapid rewrites are never coalesced away with stale content.
    // FileView.reload() is a no-op while a read of the same path is live, and
    // that includes the initial preload started by binding `path`.
    property bool configLoading: false
    property bool configReloadQueued: false
    property bool configDiskChange: false
    property bool configQueuedDiskChange: false

    signal failed()

    readonly property string defaultsPath: Dictation.configPath(
        Quickshell.env("XDG_CONFIG_HOME"), Quickshell.env("HOME"))
    // Bound lazily once the panel has painted at least once; stays watched
    // afterwards until the shell exits so switching backends updates live.
    readonly property string configPath: host.active || host.machine.ready
        ? host.defaultsPath : ""

    // Binding a non-empty path starts FileView's async preload. FileView's own
    // pathChanged only fires once that read finishes, so mark the read in
    // flight here: a fileChanged arriving before it lands is queued, not
    // dropped by a no-op reload().
    onConfigPathChanged: {
        if (configPath === "" || shuttingDown) return
        configLoading = true
        configDiskChange = false
    }

    function toggle() {
        dispatch({ type: "toggle" })
    }

    function requestConfigReload(fromDiskChange) {
        if (shuttingDown || host.defaultsPath === "" || !(host.active || host.machine.ready)) return
        if (configLoading) {
            configReloadQueued = true
            if (fromDiskChange) configQueuedDiskChange = true
            return
        }
        configLoading = true
        configDiskChange = fromDiskChange === true
        configFile.reload()
    }

    function drainQueuedReload() {
        if (shuttingDown) return
        configLoading = false
        if (!configReloadQueued) return
        var disk = configQueuedDiskChange
        configReloadQueued = false
        configQueuedDiskChange = false
        requestConfigReload(disk)
    }

    onActiveChanged: {
        if (!active) return
        var wasReady = host.machine.ready
        dispatch({ type: "opened" })
        // When the file already existed, FileView's `watchChanges` notifies live.
        // Only reload on re-open when no backend was loaded yet (a nonexistent
        // file cannot be watched by QFileSystemWatcher until it is created).
        if (wasReady && host.defaultsPath !== "" && host.machine.backend === "") {
            requestConfigReload(false)
        }
    }

    Component.onDestruction: {
        shuttingDown = true
        // `destroyed` stops the toggle (SIGTERM to `timeout`, which forwards it
        // to its group). Quickshell's destructor may SIGKILL `timeout` before it
        // forwards; an adapter left running then stays under Omarchy's
        // dictation backend lifecycle (Dictation.js, decisions §123).
        dispatch({ type: "destroyed" })
    }

    FileView {
        id: configFile
        path: host.configPath
        watchChanges: true
        printErrors: false
        onLoaded: {
            var disk = host.configDiskChange
            host.configDiskChange = false
            host.dispatch({ type: "configLoaded", text: text(), changedOnDisk: disk })
            // Drain asynchronously: Quickshell keeps the previous FileView
            // operation active until `loaded` returns and drops synchronous reloads.
            Qt.callLater(host.drainQueuedReload)
        }
        onFileChanged: host.requestConfigReload(true)
        onLoadFailed: {
            host.configDiskChange = false
            host.dispatch({ type: "configMissing" })
            Qt.callLater(host.drainQueuedReload)
        }
    }

    Process {
        id: probeProc
        property int seq: 0
        property bool didStart: false
        property bool killEscalated: false
        onStarted: didStart = true
        onRunningChanged: {
            // Asynchronous FailedToStart resets `running` without emitting `exited`.
            if (!running && !didStart && host.machine.probing && seq === host.machine.probeRunSeq) {
                probeWatchdog.stop()
                probeKillTimer.stop()
                var failedSeq = seq
                Qt.callLater(function () {
                    if (!host.shuttingDown) {
                        host.dispatch({ type: "probeExited", seq: failedSeq, ok: false })
                    }
                })
            }
        }
        onExited: function (exitCode, exitStatus) {
            probeWatchdog.stop()
            probeKillTimer.stop()
            didStart = false
            killEscalated = false
            host.dispatch({
                type: "probeExited",
                seq: seq,
                ok: exitCode === 0 && exitStatus === 0
            })
        }
    }

    Timer {
        id: probeWatchdog
        interval: 4000
        onTriggered: host.dispatch({ type: "probeTimedOut", seq: probeProc.seq })
    }

    Timer {
        id: probeKillTimer
        interval: 2000
        onTriggered: {
            if (!host.machine.probing) return
            if (probeProc.running) {
                if (!probeProc.killEscalated) {
                    probeProc.killEscalated = true
                    probeProc.signal(9)
                }
                // Never free the logical slot while QProcess still holds the
                // old child, or a new start would queue onto the same Process.
                return
            }
            probeProc.didStart = false
            probeProc.killEscalated = false
            host.dispatch({ type: "probeExited", seq: probeProc.seq, ok: false })
        }
    }

    Process {
        id: toggleProc
        property int seq: 0
        property bool didStart: false
        property bool killEscalated: false
        onStarted: didStart = true
        onRunningChanged: {
            // Asynchronous FailedToStart resets `running` without emitting `exited`.
            if (!running && !didStart && host.machine.toggling && seq === host.machine.toggleRunSeq) {
                toggleWatchdog.stop()
                toggleKillTimer.stop()
                var failedSeq = seq
                Qt.callLater(function () {
                    if (!host.shuttingDown) {
                        host.dispatch({ type: "toggleExited", seq: failedSeq, ok: false })
                    }
                })
            }
        }
        onExited: function (exitCode, exitStatus) {
            toggleWatchdog.stop()
            toggleKillTimer.stop()
            didStart = false
            killEscalated = false
            host.dispatch({
                type: "toggleExited",
                seq: seq,
                ok: exitCode === 0 && exitStatus === 0
            })
        }
    }

    Timer {
        id: toggleWatchdog
        // Backstop only: `timeout` bounds the toggle first (Dictation.js
        // TOGGLE_LIMIT_S, sized so `hex`'s synchronous transcription on stop
        // is never cut short) and escalates on its own.
        interval: Dictation.TOGGLE_WATCHDOG_MS
        onTriggered: host.dispatch({ type: "toggleTimedOut", seq: toggleProc.seq })
    }

    Timer {
        id: toggleKillTimer
        // Longer than `timeout`'s kill-after, so the group gets `timeout`'s own
        // SIGKILL before this one reaches `timeout` itself.
        interval: Dictation.TOGGLE_KILL_GRACE_MS
        onTriggered: {
            if (!host.machine.toggling) return
            if (toggleProc.running) {
                if (!toggleProc.killEscalated) {
                    toggleProc.killEscalated = true
                    toggleProc.signal(9)
                }
                // Never free the logical slot while QProcess still holds the
                // old child, or a new start would queue onto the same Process.
                return
            }
            toggleProc.didStart = false
            toggleProc.killEscalated = false
            host.dispatch({ type: "toggleExited", seq: toggleProc.seq, ok: false })
        }
    }

    function dispatch(event) {
        var res = Dictation.step(host.machine, event)
        host.machine = res.state
        var actions = res.actions
        for (var i = 0; i < actions.length; i++) {
            var a = actions[i]
            if (a.op === "startProbe") {
                if (probeProc.running) {
                    var busyPSeq = a.seq
                    Qt.callLater(function () {
                        if (!host.shuttingDown) {
                            host.dispatch({ type: "probeExited", seq: busyPSeq, ok: false })
                        }
                    })
                    continue
                }
                probeProc.didStart = false
                probeProc.killEscalated = false
                probeProc.seq = a.seq
                probeProc.command = a.command
                probeWatchdog.restart()
                probeProc.running = true
                if (!probeProc.running && !probeProc.didStart) {
                    probeWatchdog.stop()
                    var pSeq = a.seq
                    Qt.callLater(function () {
                        if (!host.shuttingDown) {
                            host.dispatch({ type: "probeExited", seq: pSeq, ok: false })
                        }
                    })
                }
            } else if (a.op === "stopProbe") {
                probeWatchdog.stop()
                if (probeProc.running) {
                    probeProc.killEscalated = false
                    probeProc.running = false
                    if (!probeProc.running) {
                        var spSeq = probeProc.seq
                        Qt.callLater(function () {
                            if (!host.shuttingDown) {
                                host.dispatch({ type: "probeExited", seq: spSeq, ok: false })
                            }
                        })
                    } else {
                        probeKillTimer.restart()
                    }
                } else if (host.machine.probing) {
                    var spIdleSeq = probeProc.seq
                    Qt.callLater(function () {
                        if (!host.shuttingDown) {
                            host.dispatch({ type: "probeExited", seq: spIdleSeq, ok: false })
                        }
                    })
                }
            } else if (a.op === "startToggle") {
                if (toggleProc.running) {
                    var busyTSeq = a.seq
                    Qt.callLater(function () {
                        if (!host.shuttingDown) {
                            host.dispatch({ type: "toggleExited", seq: busyTSeq, ok: false })
                        }
                    })
                    continue
                }
                toggleProc.didStart = false
                toggleProc.killEscalated = false
                toggleProc.seq = a.seq
                toggleProc.command = a.command
                toggleWatchdog.restart()
                toggleProc.running = true
                if (!toggleProc.running && !toggleProc.didStart) {
                    toggleWatchdog.stop()
                    var tSeq = a.seq
                    Qt.callLater(function () {
                        if (!host.shuttingDown) {
                            host.dispatch({ type: "toggleExited", seq: tSeq, ok: false })
                        }
                    })
                }
            } else if (a.op === "stopToggle") {
                toggleWatchdog.stop()
                if (toggleProc.running) {
                    toggleProc.killEscalated = false
                    toggleProc.running = false
                    if (!toggleProc.running) {
                        var stSeq = toggleProc.seq
                        Qt.callLater(function () {
                            if (!host.shuttingDown) {
                                host.dispatch({ type: "toggleExited", seq: stSeq, ok: false })
                            }
                        })
                    } else {
                        toggleKillTimer.restart()
                    }
                } else if (host.machine.toggling) {
                    var stIdleSeq = toggleProc.seq
                    Qt.callLater(function () {
                        if (!host.shuttingDown) {
                            host.dispatch({ type: "toggleExited", seq: stIdleSeq, ok: false })
                        }
                    })
                }
            } else if (a.op === "notifyFailed") {
                host.failed()
            }
        }
    }
}
