import QtQuick
import Quickshell
import Quickshell.Io

// Whether the helper can be there at all, and the two ways to get it there:
// is oskar.service installed (asked while the helper is away), start it
// (`retry`), and the command that installs it (`installCommand`). The panel
// hands in the connection's facts and mirrors the answers into the
// lifecycle kind (KeyboardSession.lifecycleKind); it never sees a process.
Item {
    id: presence

    // ---- IN ----
    property bool connected: false
    property bool inputReady: false
    property bool incompatible: false
    property int pollMs: 5000
    property int probeTimeoutMs: 3000

    // ---- OUT ----
    // systemd says there is no such unit: nothing for retry() to start.
    readonly property bool serviceMissing: unit === "missing"
    // False until the first probe settles, whatever it said, or a helper
    // connects: a brief "not running" must not flash before "not installed".
    property bool settled: false
    // `oskar setup` converges registration, plugin enable and the unit, and
    // exists both for the package and after any source install.sh run. Only
    // a never-installed source checkout lacks it, and exactly there the
    // checkout's own install.sh is the honest command.
    readonly property string installCommand: lifecycleProbe.found
        ? "oskar setup"
        : "bash '" + (Quickshell.env("HOME") || "").replace(/'/g, "'\\''")
            + "/.config/omarchy/plugins/io.github.vladkarok.oskar/install.sh'"
    signal retryFailed()

    // Start the unit. The socket client's own repair path does the
    // reconnecting; a start that did not work comes back as retryFailed.
    function retry() {
        if (retryProcess.running) return
        retryProcess.ok = false
        retryProcess.running = true
    }

    // ---- is the unit installed ----

    // "installed", "missing", or "" while unknown. An installed unit is not
    // asked about again until the next connection; anything else is.
    property string unit: ""

    // A connected helper answers the question better than systemd, so a
    // probe still out when it connects is retired unheard: its "not-found"
    // would otherwise outlive the connection.
    onConnectedChanged: {
        if (!connected) return
        unitProbe.retire()
        unit = ""
        settled = true
    }

    function ask() {
        if (unit === "installed" || (unitProbe.busy && !unitProbe.retiring)) return
        unitProbe.request("unit")
    }

    // Asks at once and then every few seconds while the helper is away.
    // Driven by the connection, never by the lifecycle kind, so it runs
    // while that kind holds in "starting".
    Timer {
        id: poll
        interval: presence.pollMs
        repeat: true
        triggeredOnStart: true
        running: !presence.inputReady && !presence.connected && !presence.incompatible
        onTriggered: presence.ask()
    }

    BoundedRead {
        id: unitProbe
        command: ["setsid", "systemctl", "--user", "show", "oskar.service",
            "-p", "LoadState", "--value"]
        timeoutMs: presence.probeTimeoutMs
        // A spawn that failed late reports no exit to wait for.
        killUnstarted: false
        // An error (no user manager, a killed probe) is not an answer: the
        // last known state stands and the poll asks again.
        onAnswered: (tag, exitCode, text) => {
            var state = exitCode === 0 ? text.trim() : ""
            if (state !== "") presence.unit = state === "not-found" ? "missing" : "installed"
            presence.settled = true
        }
        onRedrive: if (poll.running) presence.ask()
        onTimedOut: {
            unitProbe.retire()
            presence.settled = true
        }
    }

    // ---- start it ----

    // `oskar start` starts oskar.service only when the unit systemd resolves
    // is OSKar's. A source checkout (or an `omarchy plugin add` clone)
    // carries bin/oskar in the plugin directory; the package installs it as
    // /usr/bin/oskar, named by full path because PATH may put another
    // program called oskar first.
    Process {
        id: retryProcess
        property bool ok: false
        command: ["bash", "-c",
            "d=\"$HOME/.config/omarchy/plugins/io.github.vladkarok.oskar\"; "
            + "if [ -f \"$d/bin/oskar\" ]; then exec bash \"$d/bin/oskar\" start; "
            + "elif [ -x /usr/bin/oskar ]; then exec /usr/bin/oskar start; "
            + "else exit 127; fi"]
        onExited: (exitCode, exitStatus) => { ok = exitCode === 0 && exitStatus === 0 }
        // Judged after both signals: a failed spawn stops without an exit.
        onRunningChanged: if (!running) Qt.callLater(presence.judgeRetry)
    }

    function judgeRetry() {
        if (!retryProcess.running && !retryProcess.ok) retryFailed()
    }

    // ---- what installs it ----

    // Asked once: installation paths do not appear mid-session.
    Process {
        id: lifecycleProbe
        property bool found: false
        running: true
        command: ["bash", "-c",
            "test -x /usr/bin/oskar || test -x \"$HOME/.local/bin/oskar\""]
        onExited: (exitCode, exitStatus) => { found = exitCode === 0 && exitStatus === 0 }
    }
}
