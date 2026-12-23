import QtQuick
import Quickshell
import Quickshell.Io
import "ReadLane.js" as ReadLane

// One bounded one-shot read: one Process, one watchdog, one run at a
// time. The retire/queue bookkeeping is ReadLane.js; this host only runs
// its actions on the Process.
//
//   request(tag)  start a run, or — during a run — kill it and wait for its
//                 exit; the newest request made in the kill window comes
//                 back through redrive(tag) on that exit.
//   retire()      kill the live run without queueing anything; its exit
//                 comes back through retired().
//   abort()       kill the live run but keep it live: its exit is still
//                 answered(), for a caller whose machine refuses that late
//                 answer by its tag.
//   answered(tag, exitCode, text)  the live run's output. A retired run's
//                 output is never delivered.
//   timedOut(tag) the live run outlived timeoutMs. The run is left alone:
//                 the caller's machine judges the timeout and calls
//                 retire() when it wants the run gone.
//
// The size bound is the command's own (`head -c` in every pipeline).
Item {
    id: host

    property var command: []
    // 0: no watchdog.
    property int timeoutMs: 0
    // A run whose Process has not reported started is killed and awaited
    // (true), or stopped and forgotten at once (false) — see ReadLane.retire.
    property bool killUnstarted: true

    readonly property bool busy: ReadLane.busy(lane, proc.running)
    readonly property bool retiring: lane.retiring

    signal answered(var tag, int exitCode, string text)
    signal timedOut(var tag)
    signal redrive(var tag)
    signal retired()

    property var lane: ReadLane.initial()
    property bool runExited: true

    function request(tag) {
        step(ReadLane.request(lane, tag, proc.running))
    }

    function retire() {
        step(ReadLane.retire(lane, killUnstarted))
    }

    function abort() {
        step(ReadLane.abort(lane))
    }

    function step(result) {
        lane = result.state
        for (var i = 0; i < result.actions.length; i++) {
            var action = result.actions[i]
            if (action.op === "start") {
                host.runExited = false
                if (host.timeoutMs > 0) {
                    watchdog.interval = host.timeoutMs
                    watchdog.restart()
                }
                proc.running = true
                if (!proc.running) {
                    host.runExited = true
                    proc.running = false
                    watchdog.stop()
                    var failedRun = action.run
                    Qt.callLater(function () {
                        host.step(ReadLane.spawnFailed(host.lane, failedRun))
                    })
                }
            } else if (action.op === "kill") {
                watchdog.stop()
                var kill = ReadLane.killCommand(proc.processId)
                if (kill) Quickshell.execDetached(kill)
                else proc.signal(9)
            } else if (action.op === "stop") {
                watchdog.stop()
                proc.running = false
            } else if (action.op === "answer") {
                host.answered(action.tag, action.exitCode, action.text)
            } else if (action.op === "redrive") {
                host.redrive(action.tag)
            } else if (action.op === "retired") {
                host.retired()
            } else if (action.op === "timedOut") {
                host.timedOut(action.tag)
            }
        }
    }

    // Clipboard text read by a Process lingers in its collector until the
    // next run. A collector's text cannot be cleared, so every run's
    // collector is replaced by an empty one as soon as its text is taken.
    Component {
        id: collectorFactory
        StdioCollector { waitForEnd: true }
    }

    Process {
        id: proc
        command: host.command
        stdout: StdioCollector { waitForEnd: true }
        onStarted: host.lane = ReadLane.started(host.lane, host.lane.run)
        // The collector's stream lands before exited, so its text is this
        // run's output.
        onExited: function (exitCode) {
            host.runExited = true
            watchdog.stop()
            var text = proc.stdout.text
            var old = proc.stdout
            proc.stdout = collectorFactory.createObject(proc)
            if (old) old.destroy()
            host.step(ReadLane.exited(host.lane, host.lane.run, exitCode, text))
        }
        // Asynchronous spawn failure (Process leaves running without exited):
        // settle the lane, including redrive when a newer request superseded it.
        onRunningChanged: {
            if (running || host.runExited || !host.lane.live) return
            host.runExited = true
            watchdog.stop()
            var failedRun = host.lane.run
            Qt.callLater(function () {
                host.step(ReadLane.spawnFailed(host.lane, failedRun))
            })
        }
    }

    Timer {
        id: watchdog
        repeat: false
        onTriggered: host.step(ReadLane.timedOut(host.lane, host.lane.run))
    }
}
