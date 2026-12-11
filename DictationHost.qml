import QtQuick
import Quickshell
import Quickshell.Io
import "Dictation.js" as Dictation

// Thin QML host adapter over `Dictation.js` (decisions §123): watches
// Omarchy's default dictation config file, runs a bounded probe to confirm
// the configured backend is installed, and invokes `omarchy-dictation toggle`
// on click. Activated only after `panelPainted` so panel load and open latency
// stay untouched.
Item {
    id: host

    property bool active: false

    property var state: Dictation.initial()
    readonly property bool available: state.available
    readonly property bool busy: state.toggling
    readonly property string backend: state.backend

    signal failed()

    readonly property string defaultsPath: Dictation.configPath(
        Quickshell.env("XDG_CONFIG_HOME"), Quickshell.env("HOME"))

    function toggle() {
        dispatch({ type: "toggle" })
    }

    onActiveChanged: {
        if (!active) return
        var wasReady = host.state.ready
        dispatch({ type: "opened" })
        if (wasReady && configFile.path !== "") configFile.reload()
    }

    Component.onDestruction: dispatch({ type: "destroyed" })

    FileView {
        id: configFile
        // Bound lazily once the panel has painted at least once; stays
        // watched afterwards so switching backends updates live.
        path: host.active || host.state.ready ? host.defaultsPath : ""
        watchChanges: true
        printErrors: false
        onLoaded: host.dispatch({ type: "configLoaded", text: text() })
        onFileChanged: reload()
        onLoadFailed: host.dispatch({ type: "configMissing" })
    }

    Process {
        id: probeProc
        property int seq: 0
        property bool didStart: false
        onStarted: didStart = true
        onExited: function (exitCode) {
            probeWatchdog.stop()
            didStart = false
            host.dispatch({ type: "probeExited", seq: seq, exitCode: exitCode })
        }
    }

    Timer {
        id: probeWatchdog
        interval: 4000
        onTriggered: host.dispatch({ type: "probeTimedOut", seq: probeProc.seq })
    }

    Process {
        id: toggleProc
        property int seq: 0
        property bool didStart: false
        onStarted: didStart = true
        onExited: function (exitCode) {
            toggleWatchdog.stop()
            didStart = false
            host.dispatch({ type: "toggleExited", seq: seq, exitCode: exitCode })
        }
    }

    Timer {
        id: toggleWatchdog
        // `hex` runs offline transcription synchronously on stop; allow 60 s
        // so a normal utterance is never killed mid-transcription while still
        // bounding a hung adapter.
        interval: 60000
        onTriggered: host.dispatch({ type: "toggleTimedOut", seq: toggleProc.seq })
    }

    function dispatch(event) {
        var res = Dictation.step(host.state, event)
        host.state = res.state
        var actions = res.actions
        for (var i = 0; i < actions.length; i++) {
            var a = actions[i]
            if (a.op === "startProbe") {
                probeProc.didStart = false
                probeProc.seq = a.seq
                probeProc.command = a.command
                probeWatchdog.restart()
                probeProc.running = true
                if (!probeProc.running && !probeProc.didStart) {
                    probeWatchdog.stop()
                    host.dispatch({ type: "probeExited", seq: a.seq, exitCode: 1 })
                }
            } else if (a.op === "stopProbe") {
                probeWatchdog.stop()
                if (probeProc.running) {
                    probeProc.running = false
                } else if (host.state.probing) {
                    host.dispatch({ type: "probeExited", seq: probeProc.seq, exitCode: 1 })
                }
            } else if (a.op === "startToggle") {
                toggleProc.didStart = false
                toggleProc.seq = a.seq
                toggleProc.command = a.command
                toggleWatchdog.restart()
                toggleProc.running = true
                if (!toggleProc.running && !toggleProc.didStart) {
                    toggleWatchdog.stop()
                    host.dispatch({ type: "toggleExited", seq: a.seq, exitCode: 1 })
                }
            } else if (a.op === "stopToggle") {
                toggleWatchdog.stop()
                if (toggleProc.running) {
                    toggleProc.running = false
                } else if (host.state.toggling) {
                    host.dispatch({ type: "toggleExited", seq: toggleProc.seq, exitCode: 1 })
                }
            } else if (a.op === "notifyFailed") {
                host.failed()
            }
        }
    }
}
