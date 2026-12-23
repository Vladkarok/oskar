.pragma library

// Overlay surface coordination and unified 75 ms Wayland focus-prime state
// (decisions §29, §52). Pure: every intent takes the current state and returns
// `{ state, actions }`, owning mutual exclusion across the settings popover,
// custom colour editor, emoji page, and language chooser, Escape-twice
// disarm→close, and the single sanctioned focus-prime timer.
//
// State:
//   popoverOpen:       bool
//   emojiOpen:         bool
//   emojiSearchArmed:  bool
//   emojiArmSeq:       int, counts arms so a late callback knows its own
//   customEditorField: string
//   customEditorLabel: string
//   hexEditing:        bool
//   hexEditField:      string
//   focusOwner:        "none" | "hex" | "emoji"
//   focusPrimed:       bool

function initial() {
    return {
        popoverOpen: false,
        emojiOpen: false,
        emojiSearchArmed: false,
        emojiArmSeq: 0,
        customEditorField: "",
        customEditorLabel: "",
        hexEditing: false,
        hexEditField: "",
        focusOwner: "none",
        focusPrimed: false
    }
}

function emojiSearchActive(state) {
    return !!(state && state.emojiOpen && state.emojiSearchArmed)
}

function overlayOpen(state) {
    return !!(state && (state.popoverOpen || state.customEditorField !== "" || state.emojiOpen))
}

function emojiPageSolo(state) {
    return !!(state && state.emojiOpen && !state.popoverOpen && state.customEditorField === "")
}

/// True while the solo emoji page's search field is armed: SettingsLayer
/// expands its input shield across the usable output (with the keyboard band
/// cut out) so hovering across the gap to OSK keys never triggers Hyprland
/// `follow_mouse` focus loss, while clicking the shield disarms search.
function emojiShield(state) {
    return emojiPageSolo(state) && !!(state && state.emojiSearchArmed)
}

/// Desired `WlrKeyboardFocus` mode for the settings overlay window:
/// "none" | "exclusive" | "on-demand".
function focusMode(state) {
    if (!state || state.focusOwner === "none") return "none"
    return state.focusPrimed ? "on-demand" : "exclusive"
}

function computeFocusOwner(s) {
    if (s.hexEditing) return "hex"
    if (s.emojiOpen && s.emojiSearchArmed) return "emoji"
    return "none"
}

function finalize(prev, next, actions) {
    if (!next.emojiOpen) next.emojiSearchArmed = false
    if (prev.emojiSearchArmed && !next.emojiSearchArmed && !next.hexEditing) {
        var alreadyParked = false
        for (var i = 0; i < actions.length; i++) {
            if (actions[i].op === "parkFocus") { alreadyParked = true; break }
        }
        if (!alreadyParked) actions.push({ op: "parkFocus", inEditor: false })
    }
    var owner = computeFocusOwner(next)
    var primed = next.focusPrimed
    if (owner === "none") {
        primed = false
        if (prev.focusOwner !== "none")
            actions.push({ op: "stopFocusPrime" })
    } else if (owner !== prev.focusOwner) {
        primed = false
        actions.push({ op: "armFocusPrime" })
    }
    return {
        state: {
            popoverOpen: next.popoverOpen,
            emojiOpen: next.emojiOpen,
            emojiSearchArmed: next.emojiSearchArmed,
            emojiArmSeq: next.emojiArmSeq,
            customEditorField: next.customEditorField,
            customEditorLabel: next.customEditorLabel,
            hexEditing: next.hexEditing,
            hexEditField: next.hexEditField,
            focusOwner: owner,
            focusPrimed: primed
        },
        actions: actions
    }
}

function clone(state) {
    return {
        popoverOpen: state.popoverOpen,
        emojiOpen: state.emojiOpen,
        emojiSearchArmed: state.emojiSearchArmed,
        emojiArmSeq: state.emojiArmSeq,
        customEditorField: state.customEditorField,
        customEditorLabel: state.customEditorLabel,
        hexEditing: state.hexEditing,
        hexEditField: state.hexEditField,
        focusOwner: state.focusOwner,
        focusPrimed: state.focusPrimed
    }
}

// Whether opening the custom editor for `field` must first close the one
// open for `openField`. A draft belongs to the field it was made for, so
// a retarget discards it rather than carrying it to another field's Apply.
function customEditorClosesFirst(openField, field) {
    return openField !== "" && openField !== field
}

// Ending the typed-hex exception. The surface returns to
// WlrKeyboardFocus.None, and item focus must be dropped onto a
// non-TextInput: a still-focused hex field is what lets hide hand Qt
// focus to a row field (recapture) or leaves a caret after the pad is
// gone (keystrokes to the previous app). Custom, Cancel and outside
// clicks are dismissals too.
function hexEditRelease() {
    return { hexEditing: false, hexEditField: "", dropItemFocus: true }
}

function applyEndHexEdit(next, actions) {
    var wasEditing = next.hexEditing
    var released = hexEditRelease()
    next.hexEditing = released.hexEditing
    next.hexEditField = released.hexEditField
    if (released.dropItemFocus && wasEditing && !emojiSearchActive(next))
        actions.push({ op: "parkFocus", inEditor: next.customEditorField !== "" })
}

function beginHexEdit(state, field) {
    var next = clone(state)
    var actions = [{ op: "hexEditBeginning" }]
    next.emojiSearchArmed = false
    next.hexEditing = true
    next.hexEditField = String(field || "")
    return finalize(state, next, actions)
}

function endHexEdit(state) {
    var next = clone(state)
    var actions = []
    applyEndHexEdit(next, actions)
    return finalize(state, next, actions)
}

function needsCloseBeforeOpen(state, field) {
    return customEditorClosesFirst(state.customEditorField, field)
}

function openCustomEditor(state, field, label, healthy) {
    if (!healthy) return { state: state, actions: [] }
    var next = clone(state)
    var actions = []
    if (customEditorClosesFirst(next.customEditorField, field)) {
        applyEndHexEdit(next, actions)
        next.customEditorField = ""
        next.customEditorLabel = ""
    }
    next.customEditorField = String(field || "")
    next.customEditorLabel = String(label || "")
    actions.push({ op: "snapshotEditorColor", field: next.customEditorField })
    return finalize(state, next, actions)
}

function closeCustomEditor(state) {
    var next = clone(state)
    var actions = []
    applyEndHexEdit(next, actions)
    next.customEditorField = ""
    next.customEditorLabel = ""
    return finalize(state, next, actions)
}

function openPopover(state) {
    var next = clone(state)
    next.emojiOpen = false
    next.popoverOpen = true
    return finalize(state, next, [])
}

function closePopover(state) {
    var next = clone(state)
    var actions = []
    if (next.hexEditing && next.customEditorField === "")
        applyEndHexEdit(next, actions)
    next.popoverOpen = false
    return finalize(state, next, actions)
}

function toggleGear(state) {
    var next = clone(state)
    var actions = [{ op: "closeLanguageMenu" }]
    next.emojiOpen = false
    if (next.popoverOpen || next.customEditorField !== "") {
        applyEndHexEdit(next, actions)
        next.customEditorField = ""
        next.customEditorLabel = ""
        next.popoverOpen = false
    } else {
        next.popoverOpen = true
    }
    return finalize(state, next, actions)
}

function toggleEmoji(state) {
    var next = clone(state)
    var actions = []
    if (!next.emojiOpen) {
        if (next.customEditorField !== "" || next.hexEditing) {
            applyEndHexEdit(next, actions)
            next.customEditorField = ""
            next.customEditorLabel = ""
        }
        next.popoverOpen = false
        next.emojiOpen = true
        // Opening the emoji drawer keeps compositor focus in the active app;
        // search only borrows keyboard focus when the user clicks the field.
        next.emojiSearchArmed = false
    } else {
        next.emojiOpen = false
        next.emojiSearchArmed = false
    }
    return finalize(state, next, actions)
}

function closeEmoji(state) {
    var next = clone(state)
    var actions = []
    next.emojiOpen = false
    next.emojiSearchArmed = false
    return finalize(state, next, actions)
}

function armEmojiSearch(state) {
    if (!state.emojiOpen || state.emojiSearchArmed)
        return { state: state, actions: [] }
    var next = clone(state)
    next.emojiSearchArmed = true
    next.emojiArmSeq = state.emojiArmSeq + 1
    return finalize(state, next, [])
}

function disarmEmojiSearch(state, clearQuery) {
    var next = clone(state)
    var actions = []
    next.emojiSearchArmed = false
    if (clearQuery) actions.push({ op: "clearEmojiQuery" })
    return finalize(state, next, actions)
}

/// Escape on the emoji page: first press disarms and clears query, second closes.
function escapeEmoji(state) {
    if (state.emojiSearchArmed)
        return disarmEmojiSearch(state, true)
    return closeEmoji(state)
}

/// Click outside all overlay cards: end hex edit; if custom editor stands close
/// only the editor; otherwise close popover and emoji page.
function dismissOutside(state) {
    var next = clone(state)
    var actions = []
    applyEndHexEdit(next, actions)
    if (next.customEditorField !== "") {
        next.customEditorField = ""
        next.customEditorLabel = ""
        return finalize(state, next, actions)
    }
    next.popoverOpen = false
    next.emojiOpen = false
    return finalize(state, next, actions)
}

/// Click on the settings overlay backdrop: while the armed emoji shield is up,
/// only disarms search (keeping the emoji page open); otherwise delegates to
/// `dismissOutside`.
function backdropClick(state) {
    if (emojiShield(state)) return disarmEmojiSearch(state, false)
    return dismissOutside(state)
}

/// Panel hidden: close every surface, end hex edit, disarm reset-all and language menu.
function panelClosed(state) {
    var next = clone(state)
    var actions = []
    applyEndHexEdit(next, actions)
    next.customEditorField = ""
    next.customEditorLabel = ""
    next.popoverOpen = false
    next.emojiOpen = false
    actions.push({ op: "disarmResetAll" })
    actions.push({ op: "closeLanguageMenu" })
    return finalize(state, next, actions)
}

/// The single 75 ms focus-prime timer elapsed: settle Exclusive → OnDemand.
function focusPrimeFired(state) {
    if (state.focusOwner === "none" || state.focusPrimed)
        return { state: state, actions: [] }
    var next = clone(state)
    next.focusPrimed = true
    return { state: next, actions: [] }
}

/// An emoji was picked: an armed search lets go of the keyboard before the
/// delivery, so the paste reaches the app the user was typing in. The query
/// stands (see `emojiPickSettled`), and `emojiArmSeq` does not move: the
/// generation left in the state is the one this pick settles against.
function beginEmojiPick(state) {
    if (!emojiSearchActive(state)) return { state: state, actions: [] }
    return disarmEmojiSearch(state, false)
}

/// A pick settled: the search gives the keyboard back, and the query stands,
/// so the tile under a parked pointer never becomes another emoji. With
/// `closeAfterPick` the page closes too. `pickArmSeq` is `emojiArmSeq` as it
/// was at the pick: a search armed since then is the user typing again, and a
/// late settle takes neither the keyboard nor the page from it.
function emojiPickSettled(state, pickArmSeq, closeAfterPick) {
    if (emojiSearchActive(state) && pickArmSeq !== state.emojiArmSeq)
        return { state: state, actions: [] }
    return closeAfterPick ? closeEmoji(state) : disarmEmojiSearch(state, false)
}
