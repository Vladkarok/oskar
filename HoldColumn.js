.pragma library
.import "KeyboardLayout.js" as Layout

// Hold a character cap to open its keymap column, not a repeat.
//
// The column's pure facts, kept out of QML so the host suite can pin them
// (tests/hold-column.qml); which caps defer their typing so a hold can open
// the menu is CapPress.js's, which reads this column:
//
//   columnEntries — what one keymap position offers as a hold column:
//     the layout's OWN extra levels 3..4 and nothing else. Level 2 is not
//     menu content: it is the cap's own drawn Shift face (capOverlay
//     writes the keymap's level 2 into chrShift), so offering it would
//     duplicate a character the cap already types and — worse — give
//     every two-level letter cap a menu, when stock `us`/`ua`/`ru`
//     letters must hold-repeat as today and the menu should light up
//     only where the map actually carries levels 3-4. Levels 5..8 belong
//     to the reserved symbol block and stay on the &123 page: ONE route
//     per character, no split authority. Drawable text and recognized XKB
//     dead_* diacritics surface in the strip; non-drawable keysyms are skipped,
//     and a position left with nothing keeps press-types plus compositor repeat.
//
//   marksVariant — which caps draw the corner dot.

/// How long the button must stay down before the hold counts as a hold
/// rather than a click, in milliseconds. ~300-350 ms reads as deliberate
/// and stays under the compositor's repeat_delay (Hyprland defaults to
/// 600 ms). The number matters for feel only: a deferred cap has sent no
/// press line at threshold, so no repeat can have started whatever the
/// user's settings say.
var HOLD_THRESHOLD_MS = 320
// Touch fingers linger slightly longer than deliberate mouse clicks, so touch
// uses a 450 ms long-press floor before popping the hold strip.
var HOLD_THRESHOLD_TOUCH_MS = 450

function thresholdFor(profile) {
    return profile === "touch" ? HOLD_THRESHOLD_TOUCH_MS : HOLD_THRESHOLD_MS
}

// Whether a level 3-4 display is what the cap already types plain or shifted:
// a two-level key hosting the reserved block carries its shift pair again on
// levels 3-4, and that is no variant. The keysym counts as well as the text,
// so a dead key never stands for its spacing glyph.
function repeatsShiftPair(facts, display) {
    for (var level = 1; level <= 2; level++) {
        var own = Layout.levelDisplay(facts[level - 1])
        if (own && own.text === display.text && own.deadSym === display.deadSym)
            return true
    }
    return false
}

/// The hold column for one position's caps facts: an array of
/// `{ level, text }` for levels 3..4 in level order, or an empty array
/// when the position has nothing to offer; a level that repeats level 1
/// or 2 is nothing to offer. `facts` is the position's record from the
/// caps facts map — an array with one `{ text }` / `{ none }` entry per
/// level, exactly as the helper resolved them against the installed
/// keymap. Levels past the record's length are no symbol at this level,
/// same as a `{ none }` entry.
function columnEntries(facts) {
    if (!Array.isArray(facts)) return []
    var out = []
    for (var level = 3; level <= 4; level++) {
        if (level > facts.length) break
        var display = Layout.levelDisplay(facts[level - 1])
        if (!display || repeatsShiftPair(facts, display)) continue
        var item = { level: level, text: display.text }
        if (display.deadSym !== "") {
            item.dead = true
            item.deadSym = display.deadSym
        }
        out.push(item)
    }
    return out
}

/// Whether a cap CARRIES a hold column — the corner-dot marker's fact:
/// mark what is worth holding, very lightly; never draw the variants
/// themselves. The structural twin
/// of the mouse defer (CapPress.defers) MINUS the moment gates (search arming, readiness,
/// the unavailable mark): the dot is static information about the
/// keymap, so it stands on caps that would not defer RIGHT NOW (a
/// gated keyboard, the emoji page's search) exactly as loudly as on
/// ones that would — while a cap the menu would never open for (a
/// command cap, a fixed label, an exact &123 glyph, a position with
/// no column) never grows one. Reading the same `entries` the menu
/// reads, the dot cannot disagree with the menu.
function marksVariant(capData, entries) {
    if (!capData) return false
    if (capData.key) return false
    if (Object.prototype.hasOwnProperty.call(capData, "label")) return false
    if (capData.exact === true || capData.baseLvl !== undefined) return false
    if (!capData.xkb) return false
    return Array.isArray(entries) && entries.length > 0
}

/// Prepend the base cap as entry 0 when dwell opens the hold strip, so a user
/// who paused past the menu deadline while wanting the plain letter can still
/// pick it directly without leaving and re-entering.
function withBaseEntry(baseText, entries, deadSym) {
    var list = Array.isArray(entries) ? entries.slice() : []
    var text = baseText ? String(baseText) : ""
    if (text === "") return list
    // Avoid duplicating an existing strip entry (e.g. when AltGr is latched
    // and charUnderModifiers already resolves to level 3).
    for (var i = 0; i < list.length; i++) {
        if (list[i] && list[i].text === text && !!list[i].dead === !!deadSym)
            return list
    }
    var base = { level: 1, text: text, isBase: true }
    if (deadSym) {
        base.dead = true
        base.deadSym = String(deadSym)
    }
    list.unshift(base)
    return list
}
