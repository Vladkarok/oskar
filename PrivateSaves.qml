import QtQuick
import Quickshell.Io
import "Config.js" as ConfigFile
import "PrivateSaves.js" as Queue

Item {
    id: root

    // Thin Process adapter over `PrivateSaves.js`: owns the two 0700 dir
    // makers and the one umask-077 temp+rename writer; queue coalescing,
    // retry-once-unless-newer, stand-off filtering, per-path failure
    // tracking and the reading of our own writes' echoes live in
    // `PrivateSaves.js`.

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
    // The backstop on a run GNU `timeout` (10 s, SIGKILL 2 s later) failed
    // to end: SIGTERM, then SIGKILL after the grace.
    property int processTimeoutMs: 15000
    property int killGraceMs: 500

    // ---- OUT to the panel ----
    property var saveFailedPaths: []
    // Null until the first step: the panel is incubated asynchronously, and
    // a FileView may report before a binding here would have been evaluated.
    property var _queueState: null
    // The panel's FileView of `path` must read again.
    signal reloadRequested(string path)

    function queue() {
        return root._queueState || Queue.create()
    }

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
            } else if (a.op === "makeDir") {
                (a.kind === "config" ? configDirMaker : stateDirMaker).launch(a.command)
            } else if (a.op === "startWrite") {
                privateWriter.payload = a.payload
                privateWriter.stdinEnabled = true
                privateWriter.launch(a.command)
            } else if (a.op === "reload") {
                reloads.paths = reloads.paths.concat([a.path])
                reloads.start()
            }
        }
    }

    // ---- the panel's FileViews report here ----
    //
    // `loaded` and `missing` answer whether the panel takes what was read.

    function fileChanged(path) {
        applyStep(Queue.reloadRequested(root.queue(), path))
    }

    function loaded(path, text, error) {
        var step = Queue.loaded(root.queue(), path, text, error)
        applyStep(step)
        return step.accept
    }

    function missing(path) {
        var step = Queue.missing(root.queue(), path)
        applyStep(step)
        return step.accept
    }

    // Never from inside a FileView's own signal: it drops a reload() asked
    // for before that signal has returned.
    Timer {
        id: reloads
        property var paths: []
        interval: 0
        onTriggered: {
            var due = paths
            paths = []
            for (var i = 0; i < due.length; i++) root.reloadRequested(due[i])
        }
    }

    // A Process starts nothing before it is complete: a save asked for while
    // the panel still loads runs once it has.
    property bool completed: false
    property bool configAsked: false
    property bool stateAsked: false
    Component.onCompleted: {
        completed = true
        if (configAsked) makeConfigDir()
        if (stateAsked) makeStateDir()
    }

    function makeConfigDir() {
        if (root.configError) return
        if (!completed) {
            configAsked = true
            return
        }
        applyStep(Queue.saveRequested(root.queue(),
            { kind: "config", dir: root.configDir, path: root.configPath }))
    }

    function makeStateDir() {
        if (root.stateError) return
        if (!completed) {
            stateAsked = true
            return
        }
        applyStep(Queue.saveRequested(root.queue(),
            { kind: "state", dir: root.stateDir, path: root.statePath }))
    }

    // One bounded run at a time; `settled` fires exactly once per launch(),
    // and only when the process is gone and may be launched again.
    //
    // Quickshell emits `exited`, then `runningChanged`; a spawn that fails
    // emits only the latter, at once or later. So the exit is noted when it
    // comes and the run settles when `running` turns false.
    component BoundedProcess: Process {
        id: bounded

        property int timeoutMs: 0
        property int graceMs: 0
        property bool busy: false
        property bool launching: false
        property bool expired: false
        property var exit: null
        signal settled(int exitCode, int exitStatus, string why)

        function launch(argv) {
            command = argv
            busy = true
            expired = false
            exit = null
            watchdog.restart()
            launching = true
            running = true
            launching = false
        }

        function settle() {
            if (!busy || running) return
            busy = false
            watchdog.stop()
            killer.stop()
            refused.stop()
            var end = exit || { code: -1, status: 0 }
            var why = expired ? "timed out"
                : exit ? "exit " + end.code : "could not start"
            settled(end.code, end.status, why)
        }

        onExited: (exitCode, exitStatus) => {
            exit = { code: exitCode, status: exitStatus }
        }
        onRunningChanged: {
            if (running) return
            // Refused on the spot: settle outside the caller's own step.
            if (launching) refused.restart()
            else settle()
        }

        property Timer refused: Timer {
            interval: 0
            onTriggered: bounded.settle()
        }

        // `running = false` sends SIGTERM only, and the process stays
        // `running` until its exit lands.
        property Timer watchdog: Timer {
            interval: bounded.timeoutMs
            onTriggered: {
                bounded.expired = true
                bounded.killer.restart()
                bounded.running = false
                bounded.settle()
            }
        }

        property Timer killer: Timer {
            interval: bounded.graceMs
            onTriggered: {
                if (bounded.running) bounded.signal(9)
                else bounded.settle()
            }
        }
    }

    BoundedProcess {
        id: configDirMaker
        timeoutMs: root.processTimeoutMs
        graceMs: root.killGraceMs
        onSettled: (exitCode, exitStatus, why) => {
            root.applyStep(Queue.dirExited(root.queue(), {
                kind: "config",
                dir: root.configDir,
                path: root.configPath,
                error: root.configError,
                exitCode: exitCode,
                exitStatus: exitStatus,
                why: why,
                payload: exitCode === 0 && exitStatus === 0
                    ? ConfigFile.serializeOverrides(root.userOverrides)
                    : ""
            }))
        }
    }

    BoundedProcess {
        id: stateDirMaker
        timeoutMs: root.processTimeoutMs
        graceMs: root.killGraceMs
        onSettled: (exitCode, exitStatus, why) => {
            root.applyStep(Queue.dirExited(root.queue(), {
                kind: "state",
                dir: root.stateDir,
                path: root.statePath,
                error: root.stateError,
                exitCode: exitCode,
                exitStatus: exitStatus,
                why: why,
                payload: exitCode === 0 && exitStatus === 0
                    ? ConfigFile.serializeState(root.geometryState)
                    : ""
            }))
        }
    }

    BoundedProcess {
        id: privateWriter
        timeoutMs: root.processTimeoutMs
        graceMs: root.killGraceMs
        // The payload rides stdin, never argv: argv is visible to every
        // local user and capped per argument, where stdin is neither.
        stdinEnabled: true
        property string payload: ""
        onStarted: {
            write(payload)
            stdinEnabled = false
        }
        onSettled: (exitCode, exitStatus, why) => {
            root.applyStep(Queue.finished(root.queue(),
                exitCode === 0 && exitStatus === 0, why, root.unhealthyPaths()))
        }
    }
}
