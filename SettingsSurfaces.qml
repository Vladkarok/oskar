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

    // ---- unified overlay state ----
    property var overlay: OverlayState.initial()

    readonly property bool popoverOpen: overlay.popoverOpen
    readonly property bool emojiOpen: overlay.emojiOpen
    readonly property bool emojiSearchArmed: overlay.emojiSearchArmed
    readonly property bool emojiSearchActive: OverlayState.emojiSearchActive(overlay)
    readonly property bool hexEditing: overlay.hexEditing
    readonly property string hexEditField: overlay.hexEditField
    readonly property string customEditorField: overlay.customEditorField
    readonly property string customEditorLabel: overlay.customEditorLabel
    readonly property bool overlayOpen: OverlayState.overlayOpen(overlay)
    readonly property bool emojiPageSolo: OverlayState.emojiPageSolo(overlay)
    readonly property string focusMode: OverlayState.focusMode(overlay)

    // Snapshot of the effective colour at open — the editor's "old".
    property color customEditorOldColor: "transparent"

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
        surfaces.overlay = outcome.state
        var actions = outcome.actions || []
        for (var i = 0; i < actions.length; i++) {
            var a = actions[i]
            if (a.op === "hexEditBeginning") {
                surfaces.hexEditBeginning()
            } else if (a.op === "parkFocus") {
                surfaces.focusParkRequested(a.inEditor)
            } else if (a.op === "snapshotEditorColor") {
                if (surfaces.settings)
                    surfaces.customEditorOldColor = surfaces.settings.effectiveColor(a.field)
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

    function beginHexEdit(field) { step(OverlayState.beginHexEdit(overlay, field)) }
    function endHexEdit() { step(OverlayState.endHexEdit(overlay)) }
    function openCustomEditor(field, label) {
        step(OverlayState.openCustomEditor(
            overlay, field, label, !!(surfaces.settings && surfaces.settings.healthy)))
    }
    function closeCustomEditor() { step(OverlayState.closeCustomEditor(overlay)) }
    function closePopover() { step(OverlayState.closePopover(overlay)) }
    function toggleGear() { step(OverlayState.toggleGear(overlay)) }
    function toggleEmoji() { step(OverlayState.toggleEmoji(overlay)) }
    function closeEmoji() { step(OverlayState.closeEmoji(overlay)) }
    function armEmojiSearch() { step(OverlayState.armEmojiSearch(overlay)) }
    function disarmEmojiSearch(clearQuery) {
        step(OverlayState.disarmEmojiSearch(overlay, clearQuery === true))
    }
    function escapeEmoji() { step(OverlayState.escapeEmoji(overlay)) }
    function dismissOutside() { step(OverlayState.dismissOutside(overlay)) }
    function panelClosed() { step(OverlayState.panelClosed(overlay)) }
    function focusPrimeFired() { step(OverlayState.focusPrimeFired(overlay)) }
    function pasteCurrentContent() { surfaces.pasteRequested() }
}
