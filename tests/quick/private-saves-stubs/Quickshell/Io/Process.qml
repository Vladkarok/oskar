import QtQuick

// Runs nothing: the test decides when a run exits and with what. The order
// is Quickshell's own (io/process.cpp, onFinished): `exited` first, then
// `running` turns false; a spawn that fails turns `running` false and never
// emits `exited`. `running = false` only sends SIGTERM. One thing QML cannot
// imitate: during `exited` the real `running` already reads false.
QtObject {
    id: proc
    property var command: []
    property bool running: false
    property bool stdinEnabled: false
    property var processId: null
    property int starts: 0
    property string stdin: ""           // what this run was written
    property bool ignoreTerm: false     // SIGTERM ends nothing
    property bool deferKillExit: false  // SIGKILL's exit waits for finish()
    property var signals: []            // every signal sent, in order
    property bool ending: false
    signal started()
    signal exited(int exitCode, int exitStatus)

    function line() { return command.join(" ") }

    function write(data) {
        if (!running || !stdinEnabled) throw new Error("write to a closed stdin")
        stdin += data
    }

    function signal(sig) {
        if (!running) return
        signals = signals.concat([sig])
        if (sig === 9 && !deferKillExit) finish(9, 1)
    }

    function finish(exitCode, exitStatus) {
        exited(exitCode, exitStatus || 0)
        end()
    }

    // The spawn failed after all: no `started`, no `exited`.
    function failStart() { end() }

    function end() {
        processId = null
        ending = true
        running = false
        ending = false
    }

    onRunningChanged: {
        if (running) {
            if (processId !== null) return
            if (FakeProcesses.refuse !== "" && line().indexOf(FakeProcesses.refuse) >= 0) {
                ending = true
                running = false
                ending = false
                return
            }
            starts++
            stdin = ""
            processId = ++FakeProcesses.lastPid
            if (FakeProcesses.stillborn === "" || line().indexOf(FakeProcesses.stillborn) < 0)
                started()
        } else if (!ending && processId !== null) {
            running = true
            signals = signals.concat([15])
            if (!ignoreTerm) finish(15, 1)
        }
    }

    Component.onCompleted: FakeProcesses.all = FakeProcesses.all.concat([proc])
}
