import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import QtQuick
import "CursorPolicy.js" as Machine

Item {
    id: policy

    // Thin Process + Timer adapter over `CursorPolicy.js`: owns only the two
    // Hyprland `hyprctl` processes and the 10 s watchdog timer; all logical
    // lifecycle, physical slot queueing, retired-generation pruning and
    // watchdog classification live in `CursorPolicy.js` (decisions §25).
    property bool targetOpened: false
    onTargetOpenedChanged: drive({ type: targetOpened ? "open" : "close" })

    Component.onDestruction: drive({ type: "destroyed" })

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (!event || String(event.name) !== "configreloaded") return
            policy.drive({ type: "configReloaded" })
        }
    }

    readonly property var hostState: Machine.hostCreate()

    Process {
        id: optionRead
        property int seq: 0
        property string kind: ""
        property bool didStart: false
        onStarted: {
            didStart = true
            policy.drive({ type: "readStarted" })
        }
        command: ["hyprctl", "getoption", "cursor:hide_on_key_press", "-j"]
        stdout: StdioCollector {
            id: readCollector
            property int rseq: 0
            property string rkind: ""
            waitForEnd: true
            onStreamFinished: policy.drive({
                type: "readStream", kind: rkind, seq: rseq, text: text
            })
        }
        onExited: {
            didStart = false
            policy.drive({
                type: "readExited", kind: readCollector.rkind, seq: readCollector.rseq
            })
        }
    }

    Process {
        id: optionWrite
        property int seq: 0
        property string value: "true"
        property bool didStart: false
        onStarted: {
            didStart = true
            policy.drive({ type: "writeStarted" })
        }
        command: ["hyprctl", "eval",
            "hl.config({ cursor = { hide_on_key_press = " + value + " } })"]
        onExited: function (exitCode) {
            didStart = false
            policy.drive({ type: "writeExited", seq: seq, exitCode: exitCode })
        }
    }

    Timer {
        id: settleWatchdog
        interval: 10000
        onTriggered: policy.drive({ type: "watchdog" })
    }

    function drive(event) {
        var actions = Machine.hostStep(policy.hostState, event)
        for (var i = 0; i < actions.length; i++) {
            var a = actions[i]
            if (a.op === "startRead") {
                optionRead.didStart = false
                optionRead.seq = a.seq
                optionRead.kind = a.kind
                readCollector.rseq = a.seq
                readCollector.rkind = a.kind
                optionRead.running = true
                if (!optionRead.running && !optionRead.didStart) {
                    drive({ type: "readSpawnFailed", kind: a.kind, seq: a.seq })
                    continue
                }
            } else if (a.op === "stopRead") {
                optionRead.running = false
                optionRead.didStart = false
            } else if (a.op === "startWrite") {
                optionWrite.didStart = false
                optionWrite.seq = a.seq
                optionWrite.value = a.value
                optionWrite.running = true
                if (!optionWrite.running && !optionWrite.didStart) {
                    drive({ type: "writeSpawnFailed", seq: a.seq })
                    continue
                }
            } else if (a.op === "stopWrite") {
                optionWrite.running = false
                optionWrite.didStart = false
            } else if (a.op === "detachWrite") {
                Quickshell.execDetached(["hyprctl", "eval",
                    "hl.config({ cursor = { hide_on_key_press = " + a.value + " } })"])
            } else if (a.op === "armWatchdog") {
                settleWatchdog.restart()
            } else if (a.op === "log") {
                console.log("[oskar] cursor policy:", a.text)
            }
        }
    }
}
