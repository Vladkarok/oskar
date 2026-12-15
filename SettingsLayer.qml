import QtQuick
import Quickshell
import Quickshell.Io
import "Config.js" as ConfigFile
import "SettingsPlacement.js" as SettingsPlacement

Item {
    id: root

    // The settings layer's content: the leftover geometry engine
    // (overlayBox/bandBox/leftoverBox and the three centre placements), the
    // input-mask Region the window binds, the everywhere-outside dismiss
    // area, and the popover/editor hosting (SettingsPopover and
    // SettingsColorEditor). What stays in the panel is everything the
    // layer is a WINDOW for: the surface flags, the WLR focus contract
    // (keyboardFocus — hex editing and the armed search prime on panel
    // state), and the two focus sinks (endHexEdit's parking spots). The
    // emoji page and its placement machinery also stay panel-side — the
    // page is not a settings surface, so it remains a direct child of the
    // window and reads the geometry engine's boxes back through this
    // component's readonly surface.
    //
    // The settings facts this layer and its surfaces touch ride two
    // interfaces: `settings` (effective values, the mode the band is
    // computed for, the writes) and `surfaces` (the custom editor's field,
    // label and old colour, the hex entry, whether the emoji page stands).
    // The dismiss area closes the page through surfaces.closeEmoji(), a
    // request the panel answers, never by writing a copy of the flag. Ids
    // that are not settings — tokens, the chrome theme, card, the emoji
    // page itself — ride their own IN properties.

    // ---- IN from the panel ----
    property SettingsFacade settings: null
    property SettingsSurfaces surfaces: null
    // The keyboard's theme facade: the values the popover's rows show
    // (radii, whether the border is drawn).
    property var tokens: null
    // The chrome the popover and the editor draw with: the live Omarchy
    // theme, never the keyboard's overrides.
    property var chrome: null
    // The keyboard card — the band the leftover is computed around
    // (SettingsPlacement.overlayBand's second argument, live).
    property var card: null
    // The emoji page item: the mask's page rect and the dismiss area's
    // page hit-test read it live; the page itself stays in Panel.qml,
    // a sibling of this component inside the settings window.
    property var emojiPage: null

    // Live Omarchy bar edge and thickness (per screen, including notch floor);
    // hidden bars leave the full output usable.
    property string barPosition: "top"
    property real barSize: 0
    property bool barHidden: false

    readonly property bool overlayOpen: root.surfaces.overlayOpen
    readonly property bool emojiPageSolo: root.surfaces.emojiPageSolo
    readonly property bool emojiShield: root.surfaces.emojiShield
    readonly property var overlayBox: SettingsPlacement.usableOutput(
        root.width, root.height, root.barPosition, root.barSize, root.barHidden)
    readonly property var bandBox: SettingsPlacement.overlayBand(
        root.settings.mode, overlayBox,
        { x: root.card.x, y: root.card.y, w: root.card.width, h: root.card.height })
    readonly property var leftoverBox: SettingsPlacement.leftoverRect(
        overlayBox, bandBox)
    readonly property var popoverPlace: SettingsPlacement.centreInLeftover(
        overlayBox, bandBox,
        { w: settingsPopover.width, h: settingsPopover.height })
    readonly property var editorPlace: SettingsPlacement.centreInLeftover(
        overlayBox, bandBox,
        { w: customColorEditor.width, h: customColorEditor.height })
    readonly property var emojiPlace: SettingsPlacement.centreInLeftover(
        overlayBox, bandBox,
        { w: root.emojiPage.width, h: root.emojiPage.height })

    readonly property var clippedPopoverMask: settingsPopover.visible
        ? SettingsPlacement.clipRect(
            { x: settingsPopover.x, y: settingsPopover.y,
              w: settingsPopover.width, h: settingsPopover.height },
            root.overlayBox)
        : ({ x: 0, y: 0, w: 0, h: 0 })
    readonly property var clippedEditorMask: customColorEditor.visible
        ? SettingsPlacement.clipRect(
            { x: customColorEditor.x, y: customColorEditor.y,
              w: customColorEditor.width, h: customColorEditor.height },
            root.overlayBox)
        : ({ x: 0, y: 0, w: 0, h: 0 })
    readonly property var clippedEmojiMask: root.emojiPage.visible
        ? SettingsPlacement.clipRect(
            { x: root.emojiPage.x, y: root.emojiPage.y,
              w: root.emojiPage.width, h: root.emojiPage.height },
            root.overlayBox)
        : ({ x: 0, y: 0, w: 0, h: 0 })
    readonly property var clippedShieldHole: root.emojiShield
        ? SettingsPlacement.shieldHole(
            root.settings.mode, root.overlayBox, root.bandBox)
        : ({ x: 0, y: 0, w: 0, h: 0 })
    readonly property var clippedBaseMask: root.overlayOpen
        ? (root.emojiShield ? root.overlayBox
            : root.emojiPageSolo ? clippedEmojiMask
            : SettingsPlacement.clipRect(root.leftoverBox, root.overlayBox))
        : ({ x: 0, y: 0, w: 0, h: 0 })

    // The input mask the window binds: clipped to `overlayBox` so no overlay or
    // dismiss area ever swallows clicks meant for the Omarchy bar. While armed
    // emoji search is shielded, the keyboard band is subtracted FIRST and the
    // emoji page combined AFTER so dragged pages overlapping the band stay
    // clickable while the rest of the screen blocks follow_mouse focus loss.
    readonly property Region inputMask: Region {
        x: root.clippedBaseMask.x
        y: root.clippedBaseMask.y
        width: root.clippedBaseMask.w
        height: root.clippedBaseMask.h
        Region {
            x: root.clippedShieldHole.x
            y: root.clippedShieldHole.y
            width: root.clippedShieldHole.w
            height: root.clippedShieldHole.h
            intersection: Intersection.Subtract
        }
        Region {
            x: root.clippedPopoverMask.x
            y: root.clippedPopoverMask.y
            width: root.clippedPopoverMask.w
            height: root.clippedPopoverMask.h
            intersection: Intersection.Combine
        }
        Region {
            x: root.clippedEditorMask.x
            y: root.clippedEditorMask.y
            width: root.clippedEditorMask.w
            height: root.clippedEditorMask.h
            intersection: Intersection.Combine
        }
        Region {
            x: root.clippedEmojiMask.x
            y: root.clippedEmojiMask.y
            width: root.clippedEmojiMask.w
            height: root.clippedEmojiMask.h
            intersection: Intersection.Combine
        }
    }

    readonly property var backdropBox: root.emojiShield
        ? root.overlayBox : root.leftoverBox

    MouseArea {
        x: root.backdropBox.x
        y: root.backdropBox.y
        width: root.overlayOpen ? root.backdropBox.w : 0
        height: root.overlayOpen ? root.backdropBox.h : 0
        enabled: root.overlayOpen
        acceptedButtons: root.emojiShield ? Qt.AllButtons : Qt.LeftButton
        z: 0
        onWheel: {
            if (root.emojiShield) root.surfaces.backdropClick()
        }
        onClicked: function (mouse) {
            if (settingsPopover.visible
                && mouse.x + x >= settingsPopover.x
                && mouse.x + x <= settingsPopover.x + settingsPopover.width
                && mouse.y + y >= settingsPopover.y
                && mouse.y + y <= settingsPopover.y + settingsPopover.height)
                return
            if (customColorEditor.visible
                && mouse.x + x >= customColorEditor.x
                && mouse.x + x <= customColorEditor.x + customColorEditor.width
                && mouse.y + y >= customColorEditor.y
                && mouse.y + y <= customColorEditor.y + customColorEditor.height)
                return
            if (root.emojiPage.visible
                && mouse.x + x >= root.emojiPage.x
                && mouse.x + x <= root.emojiPage.x + root.emojiPage.width
                && mouse.y + y >= root.emojiPage.y
                && mouse.y + y <= root.emojiPage.y + root.emojiPage.height)
                return
            root.surfaces.backdropClick()
        }
    }

    // The card is built on its first open, then kept (loop/perf): activating
    // the Loader once on the first `popoverOpen` keeps panel startup fast and
    // re-opens instant.
    Connections {
        target: root.surfaces
        function onPopoverOpenChanged() {
            if (root.surfaces && root.surfaces.popoverOpen)
                popoverLoader.active = true
        }
        function onCustomEditorFieldChanged() {
            if (root.surfaces && root.surfaces.customEditorField !== "")
                editorLoader.active = true
        }
    }
    Loader {
        id: popoverLoader
        active: false
        z: 1
        sourceComponent: Component {
            SettingsPopover {
                settings: root.settings
                surfaces: root.surfaces
                tokens: root.chrome
                keyTokens: root.tokens
                visible: root.surfaces.popoverOpen
                hostWidth: root.leftoverBox.w
                hostHeight: root.leftoverBox.h
                fullOverlayHeight: root.overlayBox.h
                x: root.popoverPlace.x
                y: root.popoverPlace.y
                onCustomColourRequested: function (fieldName, labelText) {
                    root.surfaces.openCustomEditor(fieldName, labelText)
                }
            }
        }
    }
    Item {
        id: popoverStandIn
        visible: false
    }
    readonly property Item settingsPopover: popoverLoader.item
        ? popoverLoader.item : popoverStandIn

    // Built on first Custom-colour open and kept afterwards, matching
    // popoverLoader: avoids instantiating four TextInputs, gradients and
    // tooltips on every panel load and overlay sync while unused.
    Loader {
        id: editorLoader
        active: false
        z: 2
        sourceComponent: Component {
            SettingsColorEditor {
                settings: root.settings
                surfaces: root.surfaces
                tokens: root.chrome
                fieldName: root.surfaces.customEditorField
                labelText: root.surfaces.customEditorLabel
                visible: root.surfaces.customEditorField !== ""
                oldColor: root.surfaces.customEditorOldColor
                hostWidth: root.leftoverBox.w
                hostHeight: root.leftoverBox.h
                fullOverlayHeight: root.overlayBox.h
                x: root.editorPlace.x
                y: root.editorPlace.y
                onDismissed: root.surfaces.closeCustomEditor()
                onColourApplied: function (fieldName, hex) {
                    root.settings.setOverride(fieldName, hex)
                    if (popoverLoader.item) popoverLoader.item.adoptAppliedColour(fieldName, hex)
                }
            }
        }
    }
    Item {
        id: editorStandIn
        visible: false
    }
    readonly property Item customColorEditor: editorLoader.item
        ? editorLoader.item : editorStandIn

    // Fail-closed runtime check for QTBUG-149610 (decisions §120): reads the
    // loaded libQt6Quick version once as soon as the layer loads so both
    // Emoji search and Settings colour fields are ready on a fresh session,
    // while plugin-only upgrades on Qt < 6.12.1 keep every TextInput read-only.
    // Once parsed, the path is cleared: Quickshell's FileView then drops its
    // buffer (an empty-path state, no loaded/loadFailed), so only the answer
    // stays in memory.
    property bool qtProbeDone: false
    FileView {
        id: qtQuickMaps
        path: root.surfaces && !root.qtProbeDone ? "/proc/self/maps" : ""
        watchChanges: false
        printErrors: false
        onLoaded: {
            if (!root.surfaces) return
            root.surfaces.qtClipboardSafe = ConfigFile.qtQuickClipboardSafe(text())
            root.qtProbeDone = true
        }
    }

    // ---- OUT to the panel ----
    //
    // The header chrome's read (the gear and the language chip key on
    // the popover standing), and the panel's open/close calls — one
    // function per intent instead of a writable alias. resetAllArmed
    // only ever clears, so it clears through its own name.
    readonly property bool popoverVisible: root.surfaces.popoverOpen
    function openPopover() { root.surfaces.openPopover() }
    function closePopover() { root.surfaces.closePopover() }
    function disarmResetAll() {
        if (popoverLoader.item) popoverLoader.item.resetAllArmed = false
    }
    function syncColourRows() {
        if (popoverLoader.item) popoverLoader.item.syncColourRows()
    }
    function popoverInsertHexText(text) {
        if (popoverLoader.item) popoverLoader.item.insertHexText(text)
    }
    function editorInsertHexText(text) {
        if (editorLoader.item) editorLoader.item.insertHexText(text)
    }
}
