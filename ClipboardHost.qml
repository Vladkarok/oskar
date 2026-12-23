import QtQuick
import Quickshell.Io
import "ClipboardPaste.js" as ClipboardPaste
import "UiStrings.js" as UiStrings

Item {
    id: root

    // The single QML clipboard adapter behind `ClipboardPaste.js`: hosts
    // current-content paste observation (`wl-paste --watch`, type/count
    // probes), chip peek, panel-local paste reads, and emoji clipboard
    // transactions (snapshot, publish, verify, restore check). Every payload
    // read runs on `BoundedRead` so a killed run always retires cleanly before
    // the Process can be reused (decisions §107, §121).

    // ---- IN from Panel ----
    property bool opened: false
    property string uiLang: "en"
    property bool pasteEnabled: false
    property bool pastePacing: false
    property var pasteFlow: null
    property var currentPasteTarget: null
    property var focusedClientClass: null
    property var flashRefused: null
    property var pasteChordStart: null
    property var insertLocalText: null

    // ---- OUT to Panel ----
    property var chip: ClipboardPaste.chipInitial()
    readonly property string clipboardKind: ClipboardPaste.chipShown(chip)
    property var refreshState: ClipboardPaste.refreshInitial()
    readonly property bool clipboardContentGone: refreshState.gone
    property var clipboardReadState: ClipboardPaste.readInitial()
    property var emojiTxnState: ClipboardPaste.txnInitial()
    property bool emojiPickRefused: false
    property bool wlPasteMissing: false
    property bool wlCopyMissing: false
    readonly property bool wlClipboardMissing: wlPasteMissing || wlCopyMissing

    signal pickSettled(string emoji, int armSeq)

    // ---- Paste-chip click & panel-local read ----

    function pasteCurrentContent() {
        var target = root.currentPasteTarget ? root.currentPasteTarget() : "external-client"
        var decision = ClipboardPaste.pasteChipDecision(
            root.pasteEnabled, root.emojiTxnState, root.chip.kind, target)
        if (decision.action === "noop") return
        if (decision.action === "refuse") {
            if (decision.hint === "hint.pasteBusy")
                console.warn("[oskar] paste chip refused: an emoji pick owns the clipboard")
            root.flashRefused(UiStrings.tr(decision.hint, root.uiLang))
            if (decision.refresh) root.refreshPreview()
            return
        }
        if (decision.action === "localRead") {
            startLocalClipboardRead(decision.target)
            if (decision.refresh) root.refreshPreview()
            return
        }
        root.pasteChordStart(root.focusedClientClass(), function (ok) {
            if (!ok) root.flashRefused(UiStrings.tr("hint.pasteBusy", root.uiLang))
        })
    }

    function startLocalClipboardRead(target) {
        if (localClipboardRead.retiring) {
            localClipboardRead.request({ target: target })
            return
        }
        var started = ClipboardPaste.readStart(root.clipboardReadState, target)
        root.clipboardReadState = started.state
        if (started.action !== "read") return
        localClipboardRead.request({ seq: started.state.seq, target: target })
    }

    function finishLocalClipboardRead(seq, raw, exitCode) {
        var target = root.currentPasteTarget ? root.currentPasteTarget() : "external-client"
        var result = ClipboardPaste.readExited(root.clipboardReadState, seq, target)
        root.clipboardReadState = result.state
        if (result.action !== "insert") return
        var text = ClipboardPaste.localReadText(exitCode, raw)
        if (text === null) {
            root.flashRefused(UiStrings.tr("hint.pasteTextOnly", root.uiLang))
            return
        }
        if (root.insertLocalText) root.insertLocalText(text)
    }

    BoundedRead {
        id: localClipboardRead
        command: ["setsid", "bash", "-c", ClipboardPaste.READ_SCRIPT]
        timeoutMs: 500
        killUnstarted: false
        onAnswered: (tag, exitCode, text) =>
            root.finishLocalClipboardRead(tag.seq, text, exitCode)
        onRedrive: (tag) => root.startLocalClipboardRead(tag.target)
        onTimedOut: (tag) => {
            var target = root.currentPasteTarget ? root.currentPasteTarget() : "external-client"
            var result = ClipboardPaste.readTimedOut(root.clipboardReadState, tag.seq, target)
            root.clipboardReadState = result.state
            if (result.action === "ignore") return
            if (result.action === "gone") root.markClipboardContentGone()
            localClipboardRead.retire()
        }
    }

    // ---- CLIPBOARD observation, count & peek ----

    // Held for one turn to restart the watch. Assigning `running` instead
    // would drop its binding, and the watch would outlive the panel.
    property bool watchRestarting: false

    // wl-paste --watch never exits on its own; setpriv ties its life to the shell's.
    // It also asks the clipboard's owner for the content on every change,
    // secret content included; `echo` never reads it. No wl-paste option
    // watches without asking: --list-types exits after one listing, and a
    // --type that is not offered is never notified.
    Process {
        id: clipboardWatch
        running: root.opened && !root.watchRestarting
        command: ["setpriv", "--pdeathsig", "TERM", "wl-paste", "--watch", "echo", "."]
        stdout: SplitParser {
            onRead: function () { root.refreshPreview() }
        }
    }

    function markClipboardContentGone() {
        var next = ClipboardPaste.refreshMarkGone(root.refreshState, root.chip)
        root.refreshState = next.state
        root.chip = next.chip
        clipboardGoneTimer.restart()
    }

    function applyRefreshStep(step) {
        root.refreshState = step.state
        if (step.action === "retireTypes") clipboardTypes.retire()
        else if (step.action === "readTypes") clipboardTypes.request(step.seq)
    }

    function refreshPreview() {
        applyRefreshStep(ClipboardPaste.refreshRequest(root.refreshState, clipboardTypes.busy))
    }

    function redriveQueuedRefresh() {
        applyRefreshStep(ClipboardPaste.refreshRetired(root.refreshState, clipboardTypes.busy))
    }

    BoundedRead {
        id: clipboardTypes
        // Separate wl-paste from wl-copy so ordinary Paste still works if only
        // wl-paste is present, while Emoji picking knows when either tool is
        // absent. If wl-paste later becomes available while open, restart watch.
        command: ["setsid", "bash", "-c",
            "command -v wl-paste >/dev/null || exit 127; "
            + "command -v wl-copy >/dev/null || printf '__OSKAR_NO_WLCOPY__\\n'; "
            + "wl-paste --list-types | head -c 4096"]
        onAnswered: (seq, exitCode, text) => {
            var wasPasteMissing = root.wlPasteMissing
            var typesText = text || ""
            if (exitCode === 127) {
                root.wlPasteMissing = true
                root.wlCopyMissing = true
            } else {
                root.wlPasteMissing = false
                if (typesText.indexOf("__OSKAR_NO_WLCOPY__\n") === 0) {
                    root.wlCopyMissing = true
                    typesText = typesText.slice("__OSKAR_NO_WLCOPY__\n".length)
                } else {
                    root.wlCopyMissing = false
                }
                if (wasPasteMissing && root.opened && !clipboardWatch.running) {
                    root.watchRestarting = true
                    Qt.callLater(() => { root.watchRestarting = false })
                }
            }
            var res = ClipboardPaste.refreshTypesResult(
                root.refreshState, root.chip, seq, typesText, exitCode, clipboardCount.busy)
            root.refreshState = res.state
            root.chip = res.chip
            if (res.clearGoneTimer) clipboardGoneTimer.stop()
            if (res.action === "retireCount") clipboardCount.retire()
            else if (res.action === "readCount") clipboardCount.request(res.countSeq)
        }
        onRetired: root.redriveQueuedRefresh()
    }

    BoundedRead {
        id: clipboardCount
        command: ["setsid", "bash", "-c", ClipboardPaste.COUNT_SCRIPT]
        onAnswered: (seq, exitCode, text) => {
            root.chip = ClipboardPaste.chipCounted(root.chip, seq, exitCode, text).state
        }
        onRetired: root.redriveQueuedRefresh()
    }

    // Peek runs on `BoundedRead` so a cancelled or timed-out read properly
    // retires its process group before a subsequent peek can reuse the Process.
    BoundedRead {
        id: clipboardPeek
        command: ["setsid", "bash", "-c", ClipboardPaste.READ_SCRIPT]
        timeoutMs: 500
        killUnstarted: false
        onAnswered: (seq, exitCode, text) => {
            root.chip = ClipboardPaste.chipPeekRead(root.chip, seq, exitCode, text).state
        }
        onRedrive: (seq) => {
            if (root.chip.peeking && seq === root.chip.peekSeq)
                clipboardPeek.request(seq)
        }
        onTimedOut: () => clipboardPeek.retire()
    }

    function startPeek() {
        var step = ClipboardPaste.chipPeekStart(root.chip)
        root.chip = step.state
        if (step.action !== "read") return
        clipboardPeek.request(step.seq)
    }

    function endPeek() {
        root.chip = ClipboardPaste.chipPeekEnd(root.chip).state
        clipboardPeek.retire()
    }

    Timer {
        id: clipboardGoneTimer
        interval: 4000
        repeat: false
        onTriggered: root.refreshState = ClipboardPaste.refreshClearGone(root.refreshState)
    }

    // ---- Emoji clipboard transaction ----

    Process {
        id: emojiClipboardPublish
        command: ["wl-copy", "--type", "text/plain;charset=utf-8"]
        stdinEnabled: true
        property string payload: ""
        onStarted: {
            write(payload)
            stdinEnabled = false
            payload = ""
        }
    }

    function publishClipboard(text) {
        if (emojiClipboardPublish.running)
            emojiClipboardPublish.running = false
        emojiClipboardPublish.payload = text
        emojiClipboardPublish.stdinEnabled = true
        emojiClipboardPublish.running = true
    }

    BoundedRead {
        id: emojiClipboardVerify
        command: ["setsid", "bash", "-c", ClipboardPaste.READ_SCRIPT]
        timeoutMs: 3000
        onAnswered: (seq, exitCode, text) => root.finishEmojiPublishVerify(seq, text)
        onRetired: {
            if (root.emojiTxnState.phase === "publishing")
                emojiPublishVerifyTimer.restart()
        }
        onTimedOut: (seq) => {
            var timedOut = ClipboardPaste.txnVerifyTimedOut(root.emojiTxnState, seq)
            root.emojiTxnState = timedOut.state
            if (timedOut.action !== "drop") return
            emojiClipboardVerify.abort()
            console.warn("[oskar] emoji verify stalled — pick dropped")
            restoreClipboard(timedOut.restore)
            root.flashRefused(UiStrings.tr("hint.pickFailed", root.uiLang))
            startNextEmojiTxn()
        }
    }

    Timer {
        id: emojiPublishVerifyTimer
        interval: 60
        repeat: false
        onTriggered: () => {
            // While retiring, `onRetired` above re-arms this timer once the
            // killed process exits — no polling loop needed.
            if (emojiClipboardVerify.retiring) return
            if (emojiClipboardVerify.busy) {
                emojiClipboardVerify.retire()
                return
            }
            emojiClipboardVerify.request(root.emojiTxnState.seq)
        }
    }

    function snapshotPlan() {
        var refreshing = clipboardTypes.busy || root.refreshState.queued
        return ClipboardPaste.snapshotPlan(root.chip.kind, refreshing)
    }

    function requestEmojiPick(emoji, clientClass, armSeq) {
        request(emoji, clientClass, undefined, armSeq)
    }

    function request(emoji, clientClass, before, armSeq) {
        if (root.wlClipboardMissing) {
            // Re-probe so installing wl-clipboard mid-session recovers without
            // having to close and reopen the panel.
            root.refreshPreview()
            root.flashRefused(UiStrings.tr("hint.wlClipboardMissing", root.uiLang))
            return
        }
        if (ClipboardPaste.emojiPickBlockedByPaste(
                root.pastePacing, root.pasteFlow, root.emojiTxnState)) {
            root.flashRefused(UiStrings.tr("hint.pickFailed", root.uiLang))
            return
        }
        var plan = before !== undefined ? before : snapshotPlan()
        var picked = ClipboardPaste.txnPick(
            root.emojiTxnState, emoji, clientClass, plan, armSeq)
        root.emojiTxnState = picked.state
        if (picked.action === "queued") {
            console.log("[oskar] emoji pick queued behind an unfinished paste")
            return
        }
        if (picked.action === "refused") {
            console.warn("[oskar] emoji pick refused: empty payload")
            return
        }
        if (picked.action === "refused-full") {
            console.warn("[oskar] emoji pick refused: three already queued"
                + " behind an unfinished paste")
            root.emojiPickRefused = true
            emojiPickRefuseTimer.restart()
            return
        }
        if (picked.action === "snapshot") {
            startSnapshotRead(picked.state.seq)
            return
        }
        beginEmojiPublish(emoji)
    }

    // Snapshot runs on `BoundedRead` so a 400 ms timeout retires the killed
    // process cleanly instead of racing a later pick's snapshot read.
    BoundedRead {
        id: emojiSnapshotRead
        command: ["setsid", "bash", "-c", ClipboardPaste.READ_SCRIPT]
        timeoutMs: 400
        killUnstarted: false
        onAnswered: (seq, exitCode, text) => {
            root.finishSnapshot(seq, ClipboardPaste.snapshotFromRead(exitCode, text))
        }
        onRedrive: (seq) => {
            if (root.emojiTxnState.phase === "snapshotting"
                    && root.emojiTxnState.seq === seq)
                emojiSnapshotRead.request(seq)
        }
        onTimedOut: (seq) => {
            emojiSnapshotRead.retire()
            console.log("[oskar] the clipboard did not answer in time; this pick"
                + " goes on without a snapshot and a failure will not restore it")
            root.finishSnapshot(seq, { none: "unread" })
        }
    }

    function startSnapshotRead(seq) {
        emojiSnapshotRead.request(seq)
    }

    function finishSnapshot(seq, before) {
        var step = ClipboardPaste.txnSnapshotted(root.emojiTxnState, seq, before)
        root.emojiTxnState = step.state
        if (step.action === "publish") beginEmojiPublish(step.emoji)
    }

    Timer {
        id: emojiPickRefuseTimer
        interval: 1500
        repeat: false
        onTriggered: root.emojiPickRefused = false
    }

    function beginEmojiPublish(emoji) {
        publishClipboard(emoji)
        emojiPublishVerifyTimer.restart()
    }

    function finishEmojiPublishVerify(seq, served) {
        var result = ClipboardPaste.txnServed(root.emojiTxnState, seq, served)
        root.emojiTxnState = result.state
        if (result.action === "stale") return
        if (result.action === "retry") {
            emojiPublishVerifyTimer.restart()
            return
        }
        if (result.action === "drop") {
            console.warn("[oskar] emoji clipboard publication not confirmed;"
                + " pick dropped, no chord sent")
            restoreClipboard(result.restore)
            root.flashRefused(UiStrings.tr("hint.pickFailed", root.uiLang))
            startNextEmojiTxn()
            return
        }
        var chordSeq = result.state.seq
        root.pasteChordStart(result.state.clientClass, function (success) {
            finishEmojiChord(chordSeq, success)
        })
    }

    function finishEmojiChord(seq, success) {
        var done = ClipboardPaste.txnChordDone(root.emojiTxnState, seq, success)
        root.emojiTxnState = done.state
        if (done.action === "completed") {
            root.pickSettled(done.emoji, done.armSeq)
        } else if (done.action === "cancelled") {
            console.warn("[oskar] emoji paste chord refused or aborted; no usage recorded")
            restoreClipboard(done.restore)
            root.flashRefused(UiStrings.tr("hint.pickFailed", root.uiLang))
        }
        startNextEmojiTxn()
    }

    function restoreClipboard(restore) {
        if (!restore) return
        if (restore.check !== undefined) {
            startRestoreCheck(restore.check)
            return
        }
        if (restore.text === undefined) {
            if (restore.none === "secret")
                console.log("[oskar] the clipboard keeps the failed pick: its"
                    + " previous content was marked secret by a password manager,"
                    + " so it was never read and is not republished")
            else if (restore.none === "foreign")
                console.log("[oskar] the clipboard keeps what it holds: it changed"
                    + " during the failed pick, and that content is not OSKar's to replace")
            else if (restore.none !== "unchanged")
                console.log("[oskar] the clipboard keeps the failed pick: its"
                    + " previous content could not be put back (" + restore.none + ")")
            return
        }
        publishClipboard(restore.text)
        console.log("[oskar] the failed pick's clipboard is put back")
    }

    BoundedRead {
        id: emojiRestoreCheck
        command: ["setsid", "bash", "-c", ClipboardPaste.READ_SCRIPT]
        timeoutMs: 1000
        onAnswered: (checkId, exitCode, text) => {
            root.finishRestoreCheck(checkId, exitCode === 0 ? text : null,
                exitCode === ClipboardPaste.READ_SECRET_EXIT)
        }
        onRedrive: (checkId) => root.startRestoreCheck(checkId)
        onTimedOut: (checkId) => {
            emojiRestoreCheck.abort()
            root.finishRestoreCheck(checkId, null, false)
        }
    }

    function startRestoreCheck(id) {
        emojiRestoreCheck.request(id)
    }

    function finishRestoreCheck(id, served, secret) {
        var checked = ClipboardPaste.txnRestoreChecked(
            root.emojiTxnState, id, served, secret)
        root.emojiTxnState = checked.state
        if (checked.action === "checked") restoreClipboard(checked.restore)
    }

    function startNextEmojiTxn() {
        var next = ClipboardPaste.txnNext(root.emojiTxnState)
        root.emojiTxnState = next.state
        if (next.action === "publish") beginEmojiPublish(next.emoji)
    }
}
