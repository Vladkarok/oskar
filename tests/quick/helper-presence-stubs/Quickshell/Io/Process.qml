import QtQuick

// Runs nothing: the test decides when the run exits and with what. As with
// Quickshell's own, a killed run stays `running` until its exit lands, and
// the output lands before the exit.
QtObject {
    id: proc
    property var command: []
    property bool running: false
    property QtObject stdout: null
    property var processId: null
    property int starts: 0
    property var ran: []            // the command of every run, in order
    property var signals: []
    signal started()
    signal exited(int exitCode, int exitStatus)

    function line() { return command.join(" ") }
    function signal(sig) { signals = signals.concat([sig]) }

    function finish(exitCode, text, exitStatus) {
        if (stdout) {
            stdout.text = text || ""
            stdout.streamFinished()
        }
        processId = null
        running = false
        exited(exitCode, exitStatus || 0)
    }

    // A stillborn spawn failed after `running` was set: no output, no exit.
    function failStart() {
        processId = null
        running = false
    }

    onRunningChanged: {
        if (!running) return
        if (FakeProcesses.refuse !== "" && line().indexOf(FakeProcesses.refuse) >= 0) {
            running = false
            return
        }
        starts++
        ran = ran.concat([line()])
        processId = ++FakeProcesses.lastPid
        if (FakeProcesses.stillborn === "" || line().indexOf(FakeProcesses.stillborn) < 0)
            started()
    }

    Component.onCompleted: FakeProcesses.all = FakeProcesses.all.concat([proc])
}
