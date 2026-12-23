import QtQuick
import Quickshell.Io
import "GapsNudge.js" as GapsNudge

// Local workaround for a Hyprland limitation (measured at scale 2): the
// docked panel's exclusive zone registers and NEW tiled windows respect it,
// but Hyprland does not relayout the windows that were tiled while the panel
// was closed — their bottoms stay behind the strip until something else
// forces a layout. One config keyword write forces it. GapsNudge.js owns the
// values and the verdicts; this host owns the hyprctl processes, the timers
// and the queue.
//
// The zone arriving and the zone leaving are equally lazy, so every change
// of `reserved`, either way, nudges.
//
// One chain at a time: a change arriving while the chain is busy is QUEUED
// and re-runs from the chain's end (a rapid open-close-open must not leave
// tiled windows under the strip), never started in the +1 window, where its
// read would capture the nudged value as the original.
Item {
    id: relayout

    property bool reserved: false
    onReservedChanged: nudge()

    // Where the chain's verdicts are written.
    property var journal: console
    // Bounded wait for each hyprctl step so a hung child cannot wedge busy.
    property int processTimeoutMs: 3000

    property bool busy: false
    property bool pending: false
    property var chain: GapsNudge.initial()
    property bool readSettled: true
    property bool writeSettled: true
    property bool checkSettled: true

    function nudge() {
        if (busy) {
            pending = true
            return
        }
        busy = true
        kickoff.restart()
    }

    function startRead() {
        readSettled = false
        procTimeout.restart()
        gapsRead.running = true
        if (!gapsRead.running && !readSettled) {
            readSettled = true
            procTimeout.stop()
            Qt.callLater(function () { relayout.run(GapsNudge.start("")) })
        }
    }

    function startWrite(value) {
        writeSettled = false
        procTimeout.restart()
        gapsWrite.command = ["hyprctl", "keyword", "general:gaps_out", value]
        gapsWrite.running = true
        if (!gapsWrite.running && !writeSettled) {
            writeSettled = true
            procTimeout.stop()
            Qt.callLater(function () { relayout.run(GapsNudge.written(relayout.chain)) })
        }
    }

    function startCheck() {
        checkSettled = false
        procTimeout.restart()
        gapsCheck.running = true
        if (!gapsCheck.running && !checkSettled) {
            checkSettled = true
            procTimeout.stop()
            Qt.callLater(function () { relayout.run(GapsNudge.readBack(relayout.chain, "")) })
        }
    }

    function run(step) {
        chain = step.state
        if (step.log) {
            if (step.log.level === "error") journal.error(step.log.text)
            else if (step.log.level === "warn") journal.warn(step.log.text)
            else journal.log(step.log.text)
        }
        if (step.action === "write") {
            startWrite(step.value)
        } else if (step.action === "read") {
            startCheck()
        } else if (step.action === "wait") {
            restore.restart()
        } else {
            busy = false
            if (pending) {
                pending = false
                nudge()
            }
        }
    }

    Timer {
        id: kickoff
        interval: 150
        onTriggered: relayout.startRead()
    }

    Timer {
        id: procTimeout
        interval: relayout.processTimeoutMs
        onTriggered: {
            if (gapsRead.running) gapsRead.running = false
            if (gapsWrite.running) gapsWrite.running = false
            if (gapsCheck.running) gapsCheck.running = false
        }
    }

    Process {
        id: gapsRead
        command: ["hyprctl", "getoption", "-j", "general:gaps_out"]
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                if (relayout.readSettled) return
                relayout.readSettled = true
                procTimeout.stop()
                relayout.run(GapsNudge.start(this.text))
            }
        }
        onRunningChanged: {
            if (running || relayout.readSettled) return
            relayout.readSettled = true
            procTimeout.stop()
            relayout.run(GapsNudge.start(""))
        }
    }

    Process {
        id: gapsWrite
        // Whatever hyprctl answered, the chain reads the value back.
        onExited: {
            if (relayout.writeSettled) return
            relayout.writeSettled = true
            procTimeout.stop()
            relayout.run(GapsNudge.written(relayout.chain))
        }
        onRunningChanged: {
            if (running || relayout.writeSettled) return
            relayout.writeSettled = true
            procTimeout.stop()
            relayout.run(GapsNudge.written(relayout.chain))
        }
    }

    Process {
        id: gapsCheck
        command: ["hyprctl", "getoption", "-j", "general:gaps_out"]
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                if (relayout.checkSettled) return
                relayout.checkSettled = true
                procTimeout.stop()
                relayout.run(GapsNudge.readBack(relayout.chain, this.text))
            }
        }
        onRunningChanged: {
            if (running || relayout.checkSettled) return
            relayout.checkSettled = true
            procTimeout.stop()
            relayout.run(GapsNudge.readBack(relayout.chain, ""))
        }
    }

    Timer {
        id: restore
        interval: 60
        onTriggered: relayout.run(GapsNudge.restoreDue(relayout.chain))
    }
}
