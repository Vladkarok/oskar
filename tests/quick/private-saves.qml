import QtQuick
import QtTest
import Quickshell.Io
import "../.."
import "../../Config.js" as Config

// The private saves under Qt Quick Test, offscreen, over fake processes and
// a fake disk: every save settles however its processes end, a failure is
// noticed and the next save recovers, and no save's echo takes a newer value
// out of memory or off the disk. The decisions are tests/private-saves.qml's.
// Run: qmltestrunner -import tests/quick/stubs \
//        -import tests/quick/private-saves-stubs -input tests/quick/private-saves.qml
Item {
    id: root

    // Quickshell's FileView as far as this race goes: a read takes the bytes
    // when it starts and lands when the test says; reload() is dropped while
    // one is live, the landing's own signal included.
    component FakeFile: QtObject {
        property var disk: null         // null: missing
        property bool live: false
        property var read: null
        property int reads: 0
        signal fileChanged()
        signal loaded(string text)
        signal loadFailed()

        function reload() {
            if (live) return
            live = true
            read = disk
            reads++
        }
        function land() {
            if (read === null) loadFailed()
            else loaded(read)
            live = false
        }
        // Somebody else writes (or, with null, removes) the file.
        function edit(text) {
            disk = text
            fileChanged()
        }
    }

    // What Panel.qml keeps and how it wires the FileViews to PrivateSaves.
    component Host: Item {
        id: host
        property alias saves: saves
        property alias configFile: configFile
        property alias stateFile: stateFile
        property var userOverrides: ({})
        property var geometryState: Config.stateDefaults()
        property string configurationError: ""
        property string stateError: ""

        function commit(patch) {
            userOverrides = Object.assign({}, userOverrides, patch)
            if (!configurationError) saves.makeConfigDir()
        }
        function record(patch) {
            geometryState = Object.assign({}, geometryState, patch)
            if (!stateError) saves.makeStateDir()
        }

        FakeFile {
            id: configFile
            onFileChanged: host.saves.fileChanged(saves.configPath)
            onLoaded: (text) => {
                var result = Config.reloadOverrides(host.userOverrides, text)
                if (!saves.loaded(saves.configPath, text, result.error)) return
                host.configurationError = result.error
                if (!result.error) host.userOverrides = result.value
            }
            onLoadFailed: {
                if (!saves.missing(saves.configPath)) return
                host.configurationError = ""
                host.userOverrides = {}
            }
        }
        FakeFile {
            id: stateFile
            onFileChanged: host.saves.fileChanged(saves.statePath)
            onLoaded: (text) => {
                var result = Config.reloadState(host.geometryState, text)
                if (!saves.loaded(saves.statePath, text, result.error)) return
                host.stateError = result.error
                if (!result.error) host.geometryState = result.value
            }
            onLoadFailed: {
                if (!saves.missing(saves.statePath)) return
                host.stateError = ""
                host.geometryState = Config.stateDefaults()
            }
        }
        PrivateSaves {
            id: saves
            configDir: "/cfg"
            configPath: "/cfg/config.json"
            stateDir: "/st"
            statePath: "/st/state.json"
            configError: host.configurationError
            stateError: host.stateError
            userOverrides: host.userOverrides
            geometryState: host.geometryState
            onReloadRequested: (path) =>
                (path === configPath ? configFile : stateFile).reload()
        }
    }

    Component { id: factory; Host {} }

    TestCase {
        name: "PrivateSaves"

        property var host: null
        property var saves: null
        property var configDir: null
        property var stateDir: null
        property var writer: null

        function init() { make({}) }

        // A panel whose two files have been read once.
        function make(files) {
            FakeProcesses.reset()
            host = createTemporaryObject(factory, root)
            saves = host.saves
            var made = processes(saves)
            compare(made.length, 3)
            configDir = made[0]
            stateDir = made[1]
            writer = made[2]
            host.configFile.disk = files.config === undefined ? null : files.config
            host.stateFile.disk = files.state === undefined ? null : files.state
            host.configFile.reload(); host.configFile.land()
            host.stateFile.reload(); host.stateFile.land()
            host.configFile.reads = host.stateFile.reads = 0
        }

        // Its processes in the order PrivateSaves.qml declares them.
        function processes(item) {
            return Array.from(item.resources).filter(function (object) {
                return object.starts !== undefined
            })
        }

        function impatient() {
            saves.processTimeoutMs = 60
            saves.killGraceMs = 60
        }

        // The write in flight renames its file into place and exits.
        function land() {
            verify(writer.running, "a write in flight")
            verify(!writer.stdinEnabled, "stdin closed after the payload")
            var file = writer.command.indexOf("/cfg/config.json") >= 0
                ? host.configFile : host.stateFile
            file.edit(writer.stdin)
            writer.finish(0)
        }
        // Every read asked for so far, landed.
        function settleReads() {
            for (var i = 0; i < 6; i++) {
                wait(5)
                if (host.configFile.live) host.configFile.land()
                if (host.stateFile.live) host.stateFile.land()
            }
            verify(!host.configFile.live && !host.stateFile.live, "reads settle")
        }
        function onDisk(file) { return file.disk === null ? null : JSON.parse(file.disk) }
        function idle() { return !configDir.running && !stateDir.running && !writer.running }

        // ---- saving ----

        function test_a_save_runs_bounded_and_lands() {
            host.commit({ capCorner: 3 })
            compare(configDir.command.slice(0, 6), ["timeout", "-k", "2", "10", "bash", "-c"])
            compare(configDir.command[configDir.command.length - 1], "/cfg")
            configDir.finish(0)
            compare(writer.command.slice(0, 6), ["timeout", "-k", "2", "10", "bash", "-c"])
            compare(writer.stdin, Config.serializeOverrides({ capCorner: 3 }))
            verify(writer.line().indexOf(writer.stdin) < 0, "the payload is not in argv")
            land()
            settleReads()
            verify(idle())
            compare(saves.saveFailedPaths, [])
            compare(host.userOverrides.capCorner, 3)
        }

        function test_rapid_saves_coalesce_to_the_newest() {
            host.commit({ capCorner: 1 })
            host.commit({ capCorner: 2 })
            compare(configDir.starts, 1)
            configDir.finish(0)
            for (var radius = 3; radius <= 5; radius++) {
                host.commit({ capCorner: radius })
                configDir.finish(0)
            }
            compare(writer.starts, 1)
            land()
            // Write 2 waits while write 1's echo read inspects the file, then runs.
            tryCompare(host.configFile, "live", true)
            host.configFile.land()
            compare(writer.starts, 2)
            compare(JSON.parse(writer.stdin).key_radius, 5)
            land()
            settleReads()
            verify(idle())
            compare(writer.starts, 2)
        }

        function test_a_save_asked_for_while_loading_runs_once_loaded() {
            FakeProcesses.reset()
            var early = createTemporaryObject(earlyFactory, root)
            verify(early.askedEarly, "asked before the component was complete")
            // Still gated until the initial FileView read settles.
            compare(processes(early)[1].starts, 0)
            verify(!early.missing(early.statePath), "missing keeps the early edit")
            compare(processes(early)[1].starts, 1)
            compare(processes(early)[1].command[8], "/early")
        }
        Component {
            id: earlyFactory
            PrivateSaves {
                id: early
                property bool askedEarly: false
                stateDir: "/early"
                geometryState: Config.stateDefaults()
                // Completed before the component it sits in.
                Item {
                    Component.onCompleted: {
                        early.askedEarly = !early.completed
                        early.makeStateDir()
                    }
                }
            }
        }

        // ---- spawns that fail ----

        function test_a_dir_maker_that_cannot_start_data() {
            return [
                { tag: "config, at once", kind: "config", sync: true },
                { tag: "config, later", kind: "config", sync: false },
                { tag: "state, at once", kind: "state", sync: true },
                { tag: "state, later", kind: "state", sync: false }
            ]
        }
        function test_a_dir_maker_that_cannot_start(data) {
            var config = data.kind === "config"
            var maker = config ? configDir : stateDir
            var path = config ? "/cfg/config.json" : "/st/state.json"
            function save(n) {
                if (config) host.commit({ capCorner: n })
                else host.record({ layoutGroup: n })
            }
            FakeProcesses[data.sync ? "refuse" : "stillborn"] = "oskar-" + data.kind + "-dir"
            save(1)
            if (!data.sync) maker.failStart()
            tryCompare(saves, "saveFailedPaths", [path])
            compare(writer.starts, 0)
            // The next save recovers.
            FakeProcesses.refuse = FakeProcesses.stillborn = ""
            save(2)
            maker.finish(0)
            land()
            compare(saves.saveFailedPaths, [])
            verify(idle())
        }

        function test_a_writer_that_cannot_start_data() {
            return [{ tag: "at once", sync: true }, { tag: "later", sync: false }]
        }
        function test_a_writer_that_cannot_start(data) {
            FakeProcesses[data.sync ? "refuse" : "stillborn"] = "oskar-private-write"
            host.commit({ capCorner: 1 })
            configDir.finish(0)
            if (!data.sync) {
                writer.failStart()
                compare(saves.saveFailedPaths, [], "retried first")
                compare(writer.starts, 2)
                writer.failStart()
            }
            tryCompare(saves, "saveFailedPaths", ["/cfg/config.json"])
            // Neither file is held up.
            FakeProcesses.refuse = FakeProcesses.stillborn = ""
            host.record({ layoutGroup: 1 })
            stateDir.finish(0)
            land()
            compare(saves.saveFailedPaths, ["/cfg/config.json"])
            host.commit({ capCorner: 2 })
            configDir.finish(0)
            land()
            compare(saves.saveFailedPaths, [])
        }

        function test_a_writer_refused_once_is_retried() {
            FakeProcesses.refuse = "oskar-private-write"
            host.commit({ capCorner: 1 })
            configDir.finish(0)
            compare(writer.starts, 0)
            FakeProcesses.refuse = ""
            tryCompare(writer, "starts", 1)
            land()
            compare(saves.saveFailedPaths, [])
        }

        // ---- runs that hang ----

        function test_a_hung_writer_is_killed_then_retried_data() {
            return [{ tag: "the retry lands", recovers: true },
                    { tag: "the retry hangs too", recovers: false }]
        }
        function test_a_hung_writer_is_killed_then_retried(data) {
            impatient()
            writer.ignoreTerm = true
            writer.deferKillExit = true
            host.commit({ capCorner: 1 })
            configDir.finish(0)
            host.record({ layoutGroup: 1 })
            stateDir.finish(0)
            tryCompare(writer, "signals", [15, 9])
            // Its exit is still to come: nothing may reuse the process.
            wait(100)
            compare(writer.starts, 1)
            verify(writer.running)
            compare(saves.saveFailedPaths, [])
            writer.signals = []
            writer.finish(9, 1)
            // The state file's save was queued first; the retry follows it.
            compare(writer.starts, 2)
            land()
            compare(writer.starts, 3)
            compare(JSON.parse(writer.stdin).key_radius, 1)
            if (data.recovers) {
                land()
                compare(saves.saveFailedPaths, [])
            } else {
                tryCompare(writer, "signals", [15, 9])
                writer.finish(9, 1)
                compare(saves.saveFailedPaths, ["/cfg/config.json"])
                writer.ignoreTerm = writer.deferKillExit = false
                host.commit({ capCorner: 2 })
                configDir.finish(0)
                land()
                compare(saves.saveFailedPaths, [])
            }
            settleReads()
            verify(idle())
        }

        function test_a_hung_dir_maker_gives_way_to_the_newer_save_data() {
            return [{ tag: "config" }, { tag: "state" }]
        }
        function test_a_hung_dir_maker_gives_way_to_the_newer_save(data) {
            var config = data.tag === "config"
            var maker = config ? configDir : stateDir
            function save(n) {
                if (config) host.commit({ capCorner: n })
                else host.record({ layoutGroup: n })
            }
            impatient()
            maker.ignoreTerm = maker.deferKillExit = true
            save(1)
            tryCompare(maker, "signals", [15, 9])
            save(2)
            compare(maker.starts, 1)
            maker.ignoreTerm = maker.deferKillExit = false
            maker.finish(9, 1)
            compare(maker.starts, 2)
            compare(saves.saveFailedPaths, [])
            maker.finish(0)
            var value = JSON.parse(writer.stdin)
            compare(config ? value.key_radius : value.layout_group, 2)
            // Alone, a hung one ends as a failure.
            land()
            save(3)
            tryVerify(function () { return saves.saveFailedPaths.length === 1 }, 1000)
        }

        // ---- echoes ----

        function test_an_echo_never_undoes_a_newer_edit() {
            // Save 1 lands; before its echo does, the user sets 2.
            host.commit({ capCorner: 1 })
            configDir.finish(0)
            land()
            tryCompare(host.configFile, "live", true)
            host.commit({ capCorner: 2 })
            host.configFile.land()              // "1"
            compare(host.userOverrides.capCorner, 2)
            configDir.finish(0)
            compare(JSON.parse(writer.stdin).key_radius, 2)
            land()
            settleReads()
            compare(host.userOverrides.capCorner, 2)
            compare(onDisk(host.configFile).key_radius, 2)
        }

        function test_two_state_fields_recorded_back_to_back_both_survive() {
            // recordLayoutDevice, then recordLayoutGroup.
            host.record({ layoutDevice: "kbd" })
            stateDir.finish(0)
            land()
            tryCompare(host.stateFile, "live", true)
            host.record({ layoutGroup: 2 })
            host.stateFile.land()
            stateDir.finish(0)
            land()
            settleReads()
            compare(host.geometryState.layoutDevice, "kbd")
            compare(host.geometryState.layoutGroup, 2)
            compare(onDisk(host.stateFile).layout_group, 2)
        }

        function test_an_echo_later_than_the_last_save_is_read_again() {
            host.commit({ capCorner: 1 })
            configDir.finish(0)
            land()
            tryCompare(host.configFile, "live", true)   // holds "1"
            host.commit({ capCorner: 2 })
            // Save 2 is held while read 1 is live; once read 1 lands, save 2
            // launches and writes 2 without reverting memory.
            configDir.finish(0)
            host.configFile.land()
            compare(host.userOverrides.capCorner, 2)
            land()
            settleReads()
            compare(host.userOverrides.capCorner, 2)
            compare(onDisk(host.configFile).key_radius, 2)
            // The history ends there: an external revert to 1 is an edit.
            host.configFile.edit(Config.serializeOverrides({ capCorner: 1 }))
            settleReads()
            compare(host.userOverrides.capCorner, 1)
        }

        function test_every_edit_of_a_long_burst_survives_its_echoes() {
            for (var radius = 1; radius <= 20; radius++) {
                host.commit({ capCorner: radius })
                configDir.finish(0)
                wait(1)
                if (host.configFile.live && radius % 3 === 0) host.configFile.land()
                compare(host.userOverrides.capCorner, radius)
                if (radius % 2 === 0 && writer.running) land()
                compare(host.userOverrides.capCorner, radius)
            }
            for (var step = 0; step < 40; step++) {
                wait(5)
                if (!host.configFile.live && !writer.running) break
                if (host.configFile.live) host.configFile.land()
                if (writer.running) land()
            }
            settleReads()
            verify(idle())
            compare(host.userOverrides.capCorner, 20)
            compare(onDisk(host.configFile).key_radius, 20)
        }

        function test_an_external_edit_after_the_save_is_applied() {
            host.commit({ capCorner: 1 })
            configDir.finish(0)
            land()
            host.configFile.edit('{"key_radius": 7}')
            settleReads()
            compare(host.userOverrides.capCorner, 7)
        }

        function test_an_external_edit_behind_a_failing_save_is_applied() {
            host.commit({ capCorner: 1 })
            configDir.finish(0)
            host.configFile.edit('{"key_radius": 7}')
            settleReads()
            compare(host.userOverrides.capCorner, 1)
            writer.finish(6)
            writer.finish(6)
            compare(saves.saveFailedPaths, ["/cfg/config.json"])
            settleReads()
            compare(host.userOverrides.capCorner, 7)
            compare(saves.saveFailedPaths, [])
        }

        function test_an_external_revert_to_earlier_save_after_failure_is_applied() {
            host.commit({ capCorner: 1 })
            configDir.finish(0)
            land()
            settleReads()
            host.commit({ capCorner: 2 })
            configDir.finish(0)
            land()
            settleReads()
            host.commit({ capCorner: 3 })
            configDir.finish(0)
            writer.finish(6)
            writer.finish(6)
            compare(saves.saveFailedPaths, ["/cfg/config.json"])
            // External revert back to 1 (an earlier own write).
            host.configFile.edit(Config.serializeOverrides({ capCorner: 1 }))
            settleReads()
            compare(host.userOverrides.capCorner, 1)
            compare(saves.saveFailedPaths, [])
        }

        function test_a_malformed_change_queued_during_read_prevents_overwrite() {
            host.configFile.edit('{"key_radius": 1}')
            tryCompare(host.configFile, "live", true)
            host.commit({ capCorner: 2 })
            host.configFile.edit('{"key_radius":')
            host.configFile.land()                      // read 1 lands valid; queues read 2 at once
            configDir.finish(0)                         // dir maker exits while read 2 is live
            verify(!writer.running, "write waits for read 2 to inspect the file")
            tryCompare(host.configFile, "live", true)
            host.configFile.land()                      // read 2 sees malformed JSON
            verify(host.configurationError !== "")
            verify(idle())
            compare(host.configFile.disk, '{"key_radius":')
        }

        function test_a_malformed_edit_stops_the_pending_save_data() {
            return [{ tag: "before the dir maker exits", early: true },
                    { tag: "while the write is queued", early: false }]
        }
        function test_a_malformed_edit_stops_the_pending_save(data) {
            if (!data.early) {
                host.record({ layoutGroup: 1 })
                stateDir.finish(0)
            }
            host.commit({ capCorner: 1 })
            if (!data.early) configDir.finish(0)
            host.configFile.edit('{"key_radius":')
            tryCompare(host.configFile, "live", true)
            host.configFile.land()
            verify(host.configurationError !== "")
            if (data.early) configDir.finish(0)
            else land()
            settleReads()
            verify(idle())
            compare(host.configFile.disk, '{"key_radius":')
            verify(host.configurationError !== "")
            // Fixed by hand: applied, and saves work again.
            host.configFile.edit('{"key_radius": 7}')
            settleReads()
            compare(host.configurationError, "")
            compare(host.userOverrides.capCorner, 7)
            host.commit({ capCorner: 8 })
            configDir.finish(0)
            land()
            compare(onDisk(host.configFile).key_radius, 8)
        }

        function test_a_missing_file_does_not_wipe_the_first_edit() {
            host.commit({ capCorner: 1 })
            host.configFile.edit(null)
            settleReads()
            compare(host.userOverrides.capCorner, 1)
            configDir.finish(0)
            land()
            settleReads()
            compare(host.userOverrides.capCorner, 1)
            compare(onDisk(host.configFile).key_radius, 1)
        }
    }
}
