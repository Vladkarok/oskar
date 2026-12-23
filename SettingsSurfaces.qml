import QtQuick
import "OverlayState.js" as OverlayState

// The overlay surfaces' coordinator: owns visibility, mutual exclusion,
// colour-field entry, custom colour editor, emoji search arming, and the
// unified 75 ms focus-prime state via `OverlayState.js`.
QtObject {
    id: surfaces

    // ---- facts in ----
    property SettingsFacade settings: null
    property var inputAfford: ({})
    property bool touchObserved: false
    property var colorSwatches: []
    property bool dwellActive: false
    property int dwellDelayMs: 800

    // ---- unified overlay state ----
    property var overlay: OverlayState.initial()

    readonly property bool popoverOpen: overlay.popoverOpen
    readonly property bool emojiOpen: overlay.emojiOpen
    readonly property bool emojiSearchArmed: overlay.emojiSearchArmed
    readonly property bool emojiSearchActive: OverlayState.emojiSearchActive(overlay)
    readonly property int emojiArmSeq: overlay.emojiArmSeq
    readonly property bool hexEditing: overlay.hexEditing
    readonly property string hexEditField: overlay.hexEditField
    readonly property string customEditorField: overlay.customEditorField
    readonly property string customEditorLabel: overlay.customEditorLabel
    readonly property bool overlayOpen: OverlayState.overlayOpen(overlay)
    readonly property bool emojiPageSolo: OverlayState.emojiPageSolo(overlay)
    readonly property bool emojiShield: OverlayState.emojiShield(overlay)
    readonly property string focusMode: OverlayState.focusMode(overlay)

    // Snapshot of the effective colour at open — the editor's "old".
    property color customEditorOldColor: "transparent"

    // Fail-closed runtime guard for QTBUG-149610 (decisions §120): stays false
    // (colour TextInputs readOnly) until SettingsLayer verifies the running
    // Quickshell process has loaded libQt6Quick.so >= 6.12.1.
    property bool qtClipboardSafe: false

    // ---- requests out to Panel ----
    signal hexEditBeginning()
    signal focusParkRequested(bool inEditor)
    signal armFocusPrimeRequested()
    signal stopFocusPrimeRequested()
    signal clearEmojiQueryRequested()
    signal disarmResetAllRequested()
    signal closeLanguageMenuRequested()
    signal pasteRequested()

    function step(outcome) {
        var actions = outcome.actions || []
        // Snapshot the editor's "old" colour BEFORE committing the state
        // transition so `SettingsColorEditor.onVisibleChanged` reads the real
        // colour instead of `"transparent"` or the previous field's colour.
        for (var p = 0; p < actions.length; p++) {
            if (actions[p].op === "snapshotEditorColor" && surfaces.settings)
                surfaces.customEditorOldColor = surfaces.settings.editorSeedColor(actions[p].field)
        }
        surfaces.overlay = outcome.state
        for (var i = 0; i < actions.length; i++) {
            var a = actions[i]
            if (a.op === "hexEditBeginning") {
                surfaces.hexEditBeginning()
            } else if (a.op === "parkFocus") {
                surfaces.focusParkRequested(a.inEditor)
            } else if (a.op === "armFocusPrime") {
                surfaces.armFocusPrimeRequested()
            } else if (a.op === "stopFocusPrime") {
                surfaces.stopFocusPrimeRequested()
            } else if (a.op === "clearEmojiQuery") {
                surfaces.clearEmojiQueryRequested()
            } else if (a.op === "disarmResetAll") {
                surfaces.disarmResetAllRequested()
            } else if (a.op === "closeLanguageMenu") {
                surfaces.closeLanguageMenuRequested()
            }
        }
    }

    function beginHexEdit(field) {
        if (!surfaces.qtClipboardSafe) return
        step(OverlayState.beginHexEdit(overlay, field))
    }
    function endHexEdit() { step(OverlayState.endHexEdit(overlay)) }
    function openCustomEditor(field, label) {
        var healthy = !!(surfaces.settings && surfaces.settings.healthy)
        // Switching to a different colour field commits the close transition
        // first so `SettingsColorEditor.visible` cycles `true -> false -> true`
        // and drops any dirty draft from the previous field.
        if (healthy && OverlayState.needsCloseBeforeOpen(overlay, field))
            step(OverlayState.closeCustomEditor(overlay))
        step(OverlayState.openCustomEditor(overlay, field, label, healthy))
    }
    function closeCustomEditor() { step(OverlayState.closeCustomEditor(overlay)) }
    function openPopover() { step(OverlayState.openPopover(overlay)) }
    function closePopover() { step(OverlayState.closePopover(overlay)) }
    function toggleGear() { step(OverlayState.toggleGear(overlay)) }
    function toggleEmoji() { step(OverlayState.toggleEmoji(overlay)) }
    function closeEmoji() { step(OverlayState.closeEmoji(overlay)) }
    function armEmojiSearch() { step(OverlayState.armEmojiSearch(overlay)) }
    function disarmEmojiSearch(clearQuery) {
        step(OverlayState.disarmEmojiSearch(overlay, clearQuery === true))
    }
    // Release the search for a pick about to be delivered. Returns the arm
    // generation the pick belongs to: hand it to emojiPickSettled() once the
    // delivery is confirmed.
    function beginEmojiPick() {
        var outcome = OverlayState.beginEmojiPick(overlay)
        step(outcome)
        return outcome.state.emojiArmSeq
    }
    function emojiPickSettled(pickArmSeq, closeAfterPick) {
        step(OverlayState.emojiPickSettled(overlay, pickArmSeq, closeAfterPick === true))
    }
    function escapeEmoji() { step(OverlayState.escapeEmoji(overlay)) }
    function dismissOutside() { step(OverlayState.dismissOutside(overlay)) }
    function backdropClick() { step(OverlayState.backdropClick(overlay)) }
    function panelClosed() { step(OverlayState.panelClosed(overlay)) }
    function focusPrimeFired() { step(OverlayState.focusPrimeFired(overlay)) }
    function pasteCurrentContent() { surfaces.pasteRequested() }
}
