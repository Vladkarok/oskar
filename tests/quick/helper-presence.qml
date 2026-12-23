import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import "../.."

// The helper's presence under Qt Quick Test, offscreen, over fake
// processes: what each systemctl answer settles, that a probe overtaken by a
// connection is never heard, that no failure leaves the panel "starting",
// and that a start which did not work is always reported.
// Run: qmltestrunner -import tests/quick/stubs \
//        -import tests/quick/helper-presence-stubs -input tests/quick/helper-presence.qml
Item {
    id: root

    Component {
        id: factory
        HelperPresence {
            pollMs: 60
            probeTimeoutMs: 1000
        }
    }

    SignalSpy { id: failed; signalName: "retryFailed" }

    TestCase {
        id: test
        name: "HelperPresence"

        property var presence: null
        property var probe: null
        property var starter: null

        function init() {
            FakeProcesses.reset()
            Quickshell.detached = []
        }

        function make(options) {
            presence = createTemporaryObject(factory, root, options || {})
            failed.target = presence
            failed.clear()
            probe = FakeProcesses.named("systemctl")
            starter = FakeProcesses.named("oskar\" start")
        }

        function asked(times) { tryCompare(probe, "starts", times) }

        // ---- the unit ----

        function test_missing_unit_settles_missing_and_keeps_asking() {
            make()
            asked(1)
            verify(!presence.settled)
            verify(!presence.serviceMissing)
            probe.finish(0, "not-found\n")
            verify(presence.settled)
            verify(presence.serviceMissing)
            // Installed while the panel stands: the next poll sees it.
            asked(2)
            verify(presence.serviceMissing)
            probe.finish(0, "loaded\n")
            verify(!presence.serviceMissing)
        }

        function test_installed_unit_is_asked_about_once() {
            make()
            asked(1)
            probe.finish(0, "loaded\n")
            verify(presence.settled)
            verify(!presence.serviceMissing)
            wait(200)
            compare(probe.starts, 1)
        }

        function test_an_error_settles_but_is_not_an_answer_data() {
            return [
                { tag: "no user manager", code: 1, text: "" },
                { tag: "empty answer", code: 0, text: "\n" },
                { tag: "failed with output", code: 1, text: "not-found\n" }
            ]
        }
        function test_an_error_settles_but_is_not_an_answer(data) {
            make()
            asked(1)
            probe.finish(data.code, data.text)
            verify(presence.settled)
            verify(!presence.serviceMissing)
            asked(2)
        }

        function test_an_error_keeps_the_last_known_answer() {
            make()
            asked(1)
            probe.finish(0, "not-found\n")
            asked(2)
            probe.finish(1, "")
            verify(presence.serviceMissing)
        }

        function test_a_slow_probe_is_not_restarted_by_the_poll() {
            make()
            asked(1)
            wait(250)
            compare(probe.starts, 1)
            compare(Quickshell.detached.length, 0)
            verify(!presence.settled)
            probe.finish(0, "not-found\n")
            verify(presence.serviceMissing)
        }

        function test_nothing_is_asked_while_the_helper_is_there_data() {
            return [
                { tag: "connected", facts: { connected: true } },
                { tag: "ready", facts: { inputReady: true } },
                { tag: "incompatible", facts: { incompatible: true } }
            ]
        }
        function test_nothing_is_asked_while_the_helper_is_there(data) {
            make(data.facts)
            wait(150)
            compare(probe.starts, 0)
            compare(presence.settled, data.tag === "connected")
        }

        // ---- the connection ----

        function test_a_connection_overtakes_the_probe() {
            make()
            asked(1)
            presence.connected = true
            verify(presence.settled)
            compare(Quickshell.detached.length, 1)
            verify(Quickshell.detached[0].indexOf("kill -9") === 0)
            // The answer was already on its way.
            probe.finish(0, "not-found\n")
            verify(!presence.serviceMissing)
            presence.connected = false
            verify(!presence.serviceMissing)
        }

        function test_a_loss_in_the_kill_window_asks_again_on_the_exit() {
            make({ pollMs: 5000 })
            asked(1)
            presence.connected = true
            presence.connected = false
            wait(50)
            compare(probe.starts, 1)
            probe.finish(9, "")
            compare(probe.starts, 2)
            probe.finish(0, "not-found\n")
            verify(presence.serviceMissing)
        }

        function test_a_reconnect_in_the_kill_window_asks_nothing() {
            make({ pollMs: 5000 })
            asked(1)
            presence.connected = true
            presence.connected = false
            wait(50)
            presence.connected = true
            probe.finish(9, "")
            wait(50)
            compare(probe.starts, 1)
        }

        function test_a_connection_clears_missing_and_a_loss_asks_again() {
            make()
            asked(1)
            probe.finish(0, "not-found\n")
            verify(presence.serviceMissing)
            presence.connected = true
            verify(!presence.serviceMissing)
            presence.connected = false
            verify(presence.settled)
            asked(2)
        }

        // ---- probes that never answer ----

        function test_the_watchdog_settles_and_kills() {
            make({ probeTimeoutMs: 80, pollMs: 5000 })
            asked(1)
            verify(!presence.settled)
            tryCompare(presence, "settled", true)
            verify(!presence.serviceMissing)
            compare(Quickshell.detached.length, 1)
            // A late answer from the killed run is not heard.
            probe.finish(0, "not-found\n")
            verify(!presence.serviceMissing)
        }

        function test_a_timed_out_probe_is_asked_again() {
            make({ probeTimeoutMs: 80 })
            asked(1)
            tryCompare(presence, "settled", true)
            probe.finish(9, "")
            asked(2)
            probe.finish(0, "not-found\n")
            verify(presence.serviceMissing)
        }

        function test_a_refused_spawn_settles_and_is_retried() {
            FakeProcesses.refuse = "systemctl"
            make()
            tryCompare(presence, "settled", true)
            verify(!presence.serviceMissing)
            FakeProcesses.refuse = ""
            asked(1)
        }

        function test_a_late_spawn_failure_does_not_wedge_the_probe() {
            FakeProcesses.stillborn = "systemctl"
            make({ probeTimeoutMs: 80, pollMs: 200 })
            asked(1)
            probe.failStart()
            FakeProcesses.stillborn = ""
            tryCompare(presence, "settled", true)
            asked(2)
            probe.finish(0, "not-found\n")
            verify(presence.serviceMissing)
        }

        function test_a_superseded_stillborn_probe_still_redrives() {
            // Exercise BoundedRead directly with default killUnstarted=true:
            // request("a") while stillborn, supersede with request("b") so the
            // lane enters retiring with queued="b", then failStart() -> redrive("b").
            var comp = Qt.createComponent("../../BoundedRead.qml")
            compare(comp.status, Component.Ready)
            FakeProcesses.stillborn = "echo"
            var reader = createTemporaryObject(comp, root, { command: ["echo", "hi"], timeoutMs: 5000 })
            var redriven = []
            reader.redrive.connect(function (tag) { redriven.push(tag) })
            reader.request("a")
            var p = FakeProcesses.all[FakeProcesses.all.length - 1]
            verify(p.running)
            reader.request("b")
            verify(reader.retiring)
            FakeProcesses.stillborn = ""
            p.failStart()
            tryCompare(redriven, "length", 1, 500)
            compare(redriven[0], "b")
        }

        // ---- retry ----

        function test_retry_success_is_silent() {
            make()
            presence.retry()
            compare(starter.starts, 1)
            starter.finish(0)
            wait(20)
            compare(failed.count, 0)
        }

        function test_retry_failure_is_reported_once_data() {
            return [
                { tag: "nonzero exit", code: 1, status: 0 },
                { tag: "no oskar command", code: 127, status: 0 },
                { tag: "killed", code: 0, status: 1 }
            ]
        }
        function test_retry_failure_is_reported_once(data) {
            make()
            presence.retry()
            starter.finish(data.code, "", data.status)
            tryCompare(failed, "count", 1)
            wait(20)
            compare(failed.count, 1)
        }

        function test_retry_spawn_failure_is_reported() {
            make()
            FakeProcesses.refuse = "oskar\" start"
            presence.retry()
            tryCompare(failed, "count", 1)
            FakeProcesses.refuse = ""
            presence.retry()
            starter.failStart()
            tryCompare(failed, "count", 2)
        }

        function test_retry_runs_one_start_at_a_time() {
            make()
            presence.retry()
            presence.retry()
            compare(starter.starts, 1)
            starter.finish(1)
            tryCompare(failed, "count", 1)
            presence.retry()
            compare(starter.starts, 2)
            starter.finish(0)
            wait(20)
            compare(failed.count, 1)
        }

        // ---- the install command ----

        function test_install_command_names_what_exists() {
            make()
            compare(presence.installCommand, "bash '/home/o'\\''k/.config/omarchy/"
                + "plugins/io.github.vladkarok.oskar/install.sh'")
            FakeProcesses.named("test -x").finish(0)
            compare(presence.installCommand, "oskar setup")
        }
    }
}
