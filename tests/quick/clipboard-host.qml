import QtQuick
import QtTest
import Quickshell.Io
import "../.."
import "../../ClipboardPaste.js" as ClipboardPaste

// The clipboard adapter under Qt Quick Test, offscreen, over fake processes:
// the watch lives exactly as long as the panel is open, a recovery from a
// missing wl-paste included, and a read whose type listing failed gives no
// caller any text. The decisions are tests/clipboard-paste.qml's.
// Run: qmltestrunner -import tests/quick/stubs \
//        -import tests/quick/clipboard-host-stubs -input tests/quick/clipboard-host.qml
Item {
    id: root

    Component {
        id: factory
        ClipboardHost {
            property var refused: []
            property var inserted: []
            property var chords: []
            property string target: "external-client"
            pasteEnabled: true
            currentPasteTarget: () => target
            focusedClientClass: () => "foot"
            flashRefused: (text) => { refused = refused.concat([text]) }
            insertLocalText: (text) => { inserted = inserted.concat([text]) }
            pasteChordStart: (wmClass, done) => { chords = chords.concat([done]) }
        }
    }

    TestCase {
        id: test
        name: "ClipboardHost"

        // A listing that failed: nothing read, nothing printed.
        readonly property int unlisted: 4

        property var host: null
        property var watch: null
        property var types: null

        function init() {
            FakeProcesses.reset()
            host = createTemporaryObject(factory, root)
            watch = FakeProcesses.named("--watch")
            types = FakeProcesses.named("__OSKAR_NO_WLCOPY__")
            verify(watch && types)
        }

        // The panel open over a text clipboard, its size counted.
        function openOverText() {
            host.opened = true
            watch.stdout.read(".")
            types.finish(0, "text/plain\n")
            FakeProcesses.live(ClipboardPaste.COUNT_SCRIPT).finish(0, "7 7")
            compare(host.clipboardKind, "text")
        }

        function reader() { return FakeProcesses.live(ClipboardPaste.READ_SCRIPT) }

        // ---- the watch ----

        function test_watch_runs_only_while_the_panel_is_open() {
            verify(!watch.running)
            host.opened = true
            verify(watch.running)
            host.opened = false
            verify(!watch.running)
            host.opened = true
            verify(watch.running)
            compare(watch.starts, 2)
        }

        function loseWlPaste() {
            host.opened = true
            watch.finish(127)
            verify(!watch.running)
            host.refreshPreview()
            types.finish(127, "")
            verify(host.wlPasteMissing)
        }

        function test_recovered_watch_restarts_and_still_stops_with_the_panel() {
            loseWlPaste()
            host.refreshPreview()
            types.finish(0, "text/plain\n")
            verify(!host.wlPasteMissing)
            tryVerify(() => watch.running)
            compare(watch.starts, 2)
            host.opened = false
            verify(!watch.running, "the recovered watch outlived the panel")
            host.opened = true
            verify(watch.running)
            compare(watch.starts, 3)
        }

        function test_panel_closed_during_the_recovery_leaves_no_watch() {
            loseWlPaste()
            host.refreshPreview()
            types.finish(0, "text/plain\n")
            host.opened = false
            wait(50)
            verify(!watch.running)
            host.opened = true
            verify(watch.running)
        }

        function test_recovery_leaves_a_running_watch_alone() {
            loseWlPaste()
            // Installed while the panel was closed: opening starts the watch.
            host.opened = false
            host.opened = true
            compare(watch.starts, 2)
            host.refreshPreview()
            types.finish(0, "text/plain\n")
            wait(50)
            verify(watch.running)
            compare(watch.starts, 2)
        }

        // ---- a type listing that failed ----

        function test_emptied_clipboard_hides_the_chip() {
            openOverText()
            watch.stdout.read(".")
            types.finish(1, "")
            compare(host.clipboardKind, "empty")
            compare(FakeProcesses.live(ClipboardPaste.COUNT_SCRIPT), null)
        }

        function test_unlisted_count_hides_the_chip() {
            host.opened = true
            host.refreshPreview()
            types.finish(0, "text/plain\n")
            FakeProcesses.live(ClipboardPaste.COUNT_SCRIPT).finish(unlisted, "")
            compare(host.clipboardKind, "empty")
        }

        function test_unlisted_peek_shows_nothing() {
            openOverText()
            host.startPeek()
            reader().finish(unlisted, "")
            compare(host.chip.peek, "")
            compare(host.clipboardKind, "text")
        }

        function test_unlisted_local_paste_is_refused() {
            openOverText()
            host.target = "emoji-search"
            host.pasteCurrentContent()
            reader().finish(unlisted, "")
            compare(host.inserted.length, 0)
            compare(host.refused.length, 1)
        }

        function test_unlisted_snapshot_is_never_put_back() {
            openOverText()
            host.requestEmojiPick("😀", "foot", 1)
            reader().finish(unlisted, "")
            var publish = FakeProcesses.named("wl-copy --type")
            compare(publish.written, "😀")
            tryVerify(() => reader() !== null)
            reader().finish(0, "😀")
            compare(host.chords.length, 1)
            host.chords[0](false)
            compare(reader(), null)
            compare(publish.written, "😀")
            compare(host.emojiTxnState.phase, "idle")
        }

        function test_unlisted_verify_sends_no_chord() {
            openOverText()
            host.requestEmojiPick("😀", "foot", 1)
            reader().finish(0, "before")
            tryVerify(() => reader() !== null)
            reader().finish(unlisted, "")
            compare(host.chords.length, 0)
            compare(host.emojiTxnState.phase, "publishing")
            tryVerify(() => reader() !== null)
            reader().finish(0, "😀")
            compare(host.chords.length, 1)
        }

        function test_unlisted_restore_check_writes_nothing() {
            openOverText()
            host.requestEmojiPick("😀", "foot", 1)
            reader().finish(0, "before")
            tryVerify(() => reader() !== null)
            reader().finish(0, "😀")
            host.chords[0](false)
            reader().finish(unlisted, "")
            compare(FakeProcesses.named("wl-copy --type").written, "😀")
            compare(host.emojiTxnState.restoreCheck, null)
        }
    }
}
