import QtQuick

// Runs nothing: the test decides when the run exits and with what. As with
// Quickshell's own, a killed run stays `running` until its exit lands, and
// the output lands before the exit.
//
// `running` is a Timer's, because what is under test is whether the
// caller's binding on it survives. A Timer clears its own `running` from
// C++, as Quickshell's Process does, and that keeps the binding; a plain QML
// property assigned from here would drop it. The caller's own assignment
// drops it in both.
QtObject {
    id: proc
    property var command: []
    property alias running: life.running
    property QtObject stdout: null
    property bool stdinEnabled: false
    property var processId: null
    property int starts: 0
    property string written: ""
    signal started()
    signal exited(int exitCode, int exitStatus)

    readonly property Timer life: Timer {
        id: life
        interval: 2000000000
        onRunningChanged: {
            if (!running) return
            proc.starts++
            proc.processId = ++FakeProcesses.lastPid
            proc.started()
        }
    }

    function line() { return command.join(" ") }
    function signal(sig) {}
    function write(text) { written += text }

    function finish(exitCode, text) {
        if (stdout && stdout.streamFinished) {
            stdout.text = text || ""
            stdout.streamFinished()
        }
        processId = null
        life.stop()
        exited(exitCode, 0)
    }

    Component.onCompleted: FakeProcesses.all = FakeProcesses.all.concat([proc])
}
