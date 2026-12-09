import QtQuick
import Quickshell.Io
import "Config.js" as ConfigFile
import "PrivateSaves.js" as Queue

Item {
    id: root

    // Thin Process adapter over `PrivateSaves.js`: owns the two 0700 dir
    // makers and the one umask-077 temp+rename writer; queue coalescing,
    // retry-once-unless-newer, stand-off filtering, and per-path failure
    // tracking live in `PrivateSaves.js`.

    // ---- IN from the panel ----
    property string configDir: ""
    property string configPath: ""
    property string stateDir: ""
    property string statePath: ""
    // Stand-off guards: while one stands, the matching dir maker's exit
    // writes nothing and queued writes for that path are dropped.
    property string configError: ""
    property string stateError: ""
    // Live maps: serialized on dir-maker exit rather than at trigger time.
    property var userOverrides: ({})
    property var geometryState: null

    // ---- OUT to the panel ----
    property var saveFailedPaths: []
    property var _queueState: Queue.create()

    function unhealthyPaths() {
        var paths = []
        if (root.configError) paths.push(root.configPath)
        if (root.stateError) paths.push(root.statePath)
        return paths
    }

    function applyStep(step) {
        root._queueState = step.state
        if (root.saveFailedPaths !== step.state.failedPaths)
            root.saveFailedPaths = step.state.failedPaths
        for (var i = 0; i < step.actions.length; i++) {
            var a = step.actions[i]
            if (a.op === "warn") {
                console.warn(a.text)
            } else if (a.op === "startWrite") {
                privateWriter.didStart = false
                privateWriter.payload = a.payload
                privateWriter.stdinEnabled = true
                privateWriter.command = a.command
                privateWriter.running = true
                if (!privateWriter.running && !privateWriter.didStart)
                    Qt.callLater(root.finishWrite, false, "could not start")
            }
        }
    }

    function finishWrite(ok, why) {
        applyStep(Queue.finished(root._queueState, ok, why, root.unhealthyPaths()))
    }

    // Private at creation, never re-moded after: a directory OSKar creates
    // is made 0700 in one step (no world-readable window, umask
    // notwithstanding), and one that already exists is left as it is.
    Process {
        id: configDirMaker
        command: ["bash", "-c",
            "[[ -d \"$1\" ]] || mkdir -p -m 700 -- \"$1\"", "oskar-config-dir",
            root.configDir]
        onExited: (exitCode, exitStatus) => {
            if (root.configError) return
            root.applyStep(Queue.dirExited(root._queueState, {
                kind: "config",
                dir: root.configDir,
                path: root.configPath,
                error: root.configError,
                exitCode: exitCode,
                exitStatus: exitStatus,
                payload: exitCode === 0 && exitStatus === 0
                    ? ConfigFile.serializeOverrides(root.userOverrides)
                    : ""
            }))
        }
    }

    Process {
        id: stateDirMaker
        command: ["bash", "-c",
            "[[ -d \"$1\" ]] || mkdir -p -m 700 -- \"$1\"", "oskar-state-dir",
            root.stateDir]
        onExited: (exitCode, exitStatus) => {
            if (root.stateError) return
            root.applyStep(Queue.dirExited(root._queueState, {
                kind: "state",
                dir: root.stateDir,
                path: root.statePath,
                error: root.stateError,
                exitCode: exitCode,
                exitStatus: exitStatus,
                payload: exitCode === 0 && exitStatus === 0
                    ? ConfigFile.serializeState(root.geometryState)
                    : ""
            }))
        }
    }

    function makeConfigDir() {
        configDirMaker.running = true
    }

    function makeStateDir() {
        stateDirMaker.running = true
    }

    Process {
        id: privateWriter
        command: []
        // The payload rides stdin, never argv: argv is visible to every
        // local user and capped per argument, where stdin is neither.
        stdinEnabled: true
        property string payload: ""
        property bool didStart: false
        onStarted: {
            didStart = true
            write(payload)
            stdinEnabled = false
        }
        onExited: (exitCode, exitStatus) => {
            didStart = false
            root.finishWrite(exitCode === 0 && exitStatus === 0,
                "exit " + exitCode)
        }
    }
}
