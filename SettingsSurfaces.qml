import QtQuick
import "Config.js" as ConfigFile

// The settings surfaces' own UI state: which colour field is the active
// entry, which field the custom editor is open for, and the facts the
// surfaces draw by (the input profile's affordances, the swatches). The
// actions that reach outside the settings overlay — disarming the emoji
// search, parking keyboard focus on a sink, closing the emoji page,
// pasting — are requests the panel answers, so no surface writes a panel
// property.
QtObject {
    id: surfaces

    // ---- facts in ----
    property SettingsFacade settings: null
    property bool emojiOpen: false
    property var inputAfford: ({})
    property bool touchObserved: false
    property var colorSwatches: []

    // Colour-field entry: false except while a hex/RGB/HSV field is the
    // active entry; the window that holds that field then asks for
    // Exclusive, then OnDemand, so the main OSK types into it.
    property bool hexEditing: false
    property string hexEditField: ""

    // The custom colour editor: which field it is open for, empty when
    // closed. It sits on its own overlay window, never on the grid.
    property string customEditorField: ""
    property string customEditorLabel: ""
    // Snapshot of the effective colour at open — the editor's "old". A live
    // binding would reset HSV from later theme/config changes while leaving
    // the hex draft stale, and Apply would then commit that stale hex.
    property color customEditorOldColor: "transparent"

    // A colour field is about to take the keyboard: an armed emoji search
    // must disarm first, or it would eat the caps' input and hold the
    // layer focus this entry needs.
    signal hexEditBeginning()
    // The entry ended with an item still holding focus: park it on a
    // stable non-TextInput in the window that held the field, so a later
    // hide cannot recapture keyboard focus. `inEditor` names that window.
    signal focusParkRequested(bool inEditor)
    signal emojiCloseRequested()
    signal pasteRequested()

    function beginHexEdit(field) {
        surfaces.hexEditBeginning()
        surfaces.hexEditField = field
        surfaces.hexEditing = true
    }

    // Custom/Cancel/leftover call this because their MouseAreas do not
    // steal focus on their own.
    function endHexEdit() {
        var released = ConfigFile.hexEditRelease()
        surfaces.hexEditing = released.hexEditing
        surfaces.hexEditField = released.hexEditField
        if (released.dropItemFocus)
            surfaces.focusParkRequested(surfaces.customEditorField !== "")
    }

    function openCustomEditor(field, label) {
        if (!surfaces.settings.healthy) return
        // A square clicked while the editor is open for another field: the
        // close drops that field's draft, and the reopen syncs the editor
        // to this field (its onVisibleChanged), so Apply writes only what
        // was drafted for the field it names.
        if (ConfigFile.customEditorClosesFirst(surfaces.customEditorField, field))
            surfaces.closeCustomEditor()
        surfaces.customEditorOldColor = surfaces.settings.effectiveColor(field)
        surfaces.customEditorField = field
        surfaces.customEditorLabel = label
    }

    function closeCustomEditor() {
        // Always restore OSK routing before clearing the field name: the
        // editor's hide/focus handlers compare hexEditField against
        // fieldName, which is about to become empty.
        surfaces.endHexEdit()
        surfaces.customEditorField = ""
        surfaces.customEditorLabel = ""
    }

    function closeEmoji() { surfaces.emojiCloseRequested() }

    // The paste chip: the panel's current-content paste picks the target
    // (a colour field takes the text locally) and refuses visibly.
    function pasteCurrentContent() { surfaces.pasteRequested() }
}
