.pragma library

// Each key: { chr, chrShift } for typed keys (see typedRow),
// or { label, key: keysym/modifier-name, w: width units } for special keys.
// Keys without w are one unit wide, every width is a multiple of 0.5, and
// every row's widths sum to 15.5 exactly: the panel lays all rows out on one
// shared cell pitch (Keyboard.qml) and loudly reports any row that misses
// it, because under a shared pitch a short row stops short of the card edge
// instead of merely shrinking. The widths sit on a half-unit lattice
// matching a Windows-style stagger; what that buys is the grid comment in
// Keyboard.qml, and this is not the place to say it twice.
//
// A second shape belongs to `&123`: { glyph: "£", shiftGlyph: "€" } names
// CHARACTERS and lets the keymap say which position and level carries each.
// It has no built-in character at all, because a fixed ASCII table is the lie
// this project exists to avoid — a character no keymap carries draws dim and
// refuses its press. Such a cap is `exact`: it draws its own level under
// every modifier combination (see charUnderModifiers), because the chord is
// the level's decision and not the latch's.
// A typed cap names a character: `chr` is what an unshifted press
// produces, `chrShift` its shifted form (omitted when the shift of a
// letter is simply its uppercase), `xkb` the evdev position the press
// is sent to. The rows below declare characters only; a row builder
// derives the xkb positions from the row's own index, because the evdev
// alphabetic block numbers them AE/AD/AC/AB by row and 01..NN left to
// right — the one numbering every layout shares.
function typedRow(chrSpec, rowNo, extra) {
    var prefixes = ["AE", "AD", "AC", "AB"]
    // Row 0 opens on TLDE, so its numbered block starts at the SECOND
    // cap; the letter row closes past its block on BKSL. A bare letter's
    // shift is its uppercase — stated once here instead of once per cap.
    var caps = chrSpec.split(" ").map(function (pair, i) {
        var n = rowNo === 0 ? i : i + 1
        var cap = { chr: pair.charAt(0), xkb: prefixes[rowNo] + two(n) }
        if (pair.length > 1) cap.chrShift = pair.charAt(1)
        else if (pair.length === 1 && /[a-z]/.test(pair))
            cap.chrShift = pair.toUpperCase()
        return cap
    })
    if (rowNo === 0) caps[0].xkb = "TLDE"
    if (rowNo === 1) caps[caps.length - 1].xkb = "BKSL"
    return extra ? caps.concat(extra) : caps
}

function two(n) {
    return (n < 10 ? "0" : "") + n
}

var functionRow = [{
    label: "Esc", key: "Escape", w: 1.5
}].concat(fCaps(12), [{
    label: "⌫", key: "BackSpace", w: 2.0
}])

function fCaps(n) {
    var caps = []
    for (var i = 1; i <= n; i++)
        caps.push({ label: "F" + i, key: "F" + i })
    return caps
}

// ---- the Super cap's mark ----
//
// Which arm of the settings choice the Super cap draws. Pure so the host
// suite can drive it: `mark` is the setting string, `omarchyFontPresent` the
// packaged-TTF gate, and the answer names the one arm Keyboard.qml shows.
//
// The word is the default and the landing place for everything undrawable:
// an unknown setting string (the store rejects them, but the QML treats one
// as the word anyway so nothing can ever draw a blank cap) and the Omarchy
// choice when the private font is absent (the gate stays attached to
// that arm alone — an absent file never requests U+E900).
function superMarkArm(mark, omarchyFontPresent) {
    if (mark === "omarchy") return omarchyFontPresent ? "omarchy" : "word"
    if (mark === "windows" || mark === "macos" || mark === "penguin") return mark
    return "word"
}

// The row both pages end on, identical but for the page key's own label. It is
// the row the pointer returns to most, so it is the one that must not move
// between pages: same caps, same widths, same place (see the height pin in
// Keyboard.qml). `&123`/`ABC` sits in the familiar bottom-left cluster beside
// Ctrl, `☺` sits next to it away from Space, Alt and AltGr flank a dead-centred
// 5.5u Spacebar, ↓ stays pinned at x = 12.5u directly under ↑, and Fn sits at
// the far right.
function commandRow(pageLabel) {
    return [
        { label: "Ctrl", key: "ctrl" },
        // The page switch: bottom-left OSK habit beside Ctrl, labelled with
        // where the next press goes rather than where you are.
        { label: pageLabel, key: "page" },
        // The emoji cap: grouped with the page switch rather than beside
        // Space so an aim slightly left of Space never hijacks typing.
        { label: "☺", key: "emoji" },
        // Super's cap draws this label by default: the word is
        // the default arm of the mark setting, this label is the accessible
        // name of every arm, and it is the missing-font fallback of the
        // Omarchy glyph arm.
        { label: "Super", key: "logo" },
        { label: "Alt", key: "alt" },
        { chr: " ", label: "", w: 5.5, xkb: "SPCE" },
        { label: "AltGr", key: "altgr" },
        { label: "←", key: "Left" },
        { label: "↓", key: "Down" },
        { label: "→", key: "Right" },
        // Fn is a panel display control: swaps Row 0 to F1–F12 and turns the
        // arrows/Del into Home/End/PgUp/PgDn/Ins.
        { label: "Fn", key: "fn" }
    ]
}

// Half-unit lattice: every width is a multiple of 0.5 and
// adjacent rows' gap lines are offset by exactly half a unit, so every gap
// falls mid-key of the neighbouring rows — rows 1 and 3 land their
// boundaries on whole units, rows 2 and 4 on half units, and the command
// row is whole across its left block and half across its right block.
// Consequences: Caps Lock spans exactly Ctrl+&123, ↑ sits exactly above ↓
// (12.5 units left of each — see the fourth row), Enter's left edge
// (2 + 11 = 13.0) lands exactly at ↑/↓'s middle, and the 2-unit right Shift
// spans exactly → plus Fn.
var rows = [
    [
        { label: "Esc", key: "Escape", w: 1.0 },
    ].concat(
        typedRow("`~ 1! 2@ 3# 4$ 5% 6^ 7& 8* 9( 0) -_ =+", 0),
        [{ label: "⌫", key: "BackSpace", w: 1.5 }]
    ),
    [
        { label: "Tab", key: "Tab", w: 1.5 },
    ].concat(
        typedRow("q w e r t y u i o p [{ ]} \\|", 1),
        // Windows' reference ends this row in Del; the keysym mapping and the
        // symbols-page cap below already existed.
        [{ label: "Del", key: "Delete" }]
    ),
    [
        { label: "Caps Lock", key: "caps", w: 2.0 },
    ].concat(
        typedRow("a s d f g h j k l ;: '\"", 2),
        [{ label: "Enter", key: "Return", w: 2.5 }]
    ),
    [
        // Alignment invariant shared with the symbols page: the units left of
        // ↑ (2.5 Shift + 10 letters here; 2.5 Shift + 5 glyph pairs + 5 nav
        // caps there) come to 12.5, and so do the units left of ↓ on the
        // command row (Ctrl+&123+☺+Super+Alt = 5, Space 5.5, AltGr + ← = 2).
        // Under the panel's one shared cell pitch a cap's x depends
        // only on the cumulative units before it, so ↑ sits exactly above ↓
        // at every preset by arithmetic rather than by tuning.
        { label: "Shift", key: "shift", w: 2.5 },
    ].concat(
        typedRow("z x c v b n m ,< .> /?", 3),
        [{ label: "↑", key: "Up" }],
        // Spans exactly → plus Fn on the row below (see the lattice note above).
        { label: "Shift", key: "shift", w: 2.0 }
    ),
    commandRow("&123")
]

// One direct punctuation page. The ten familiar number-row symbols occupy
// the top row and Shift reaches digits 1–0 on those same caps; every other
// ASCII punctuation mark gets its own one-click cap. The fixed controls keep
// their exact main-page coordinates and wider punctuation/nav caps consume
// the former empty centre. Every character cap resolves by glyph through the
// helper's reserved block, so neither ASCII nor digits depend on a `us` group.
function glyphCap(ch, width, shifted) {
    var cap = { glyph: ch }
    if (width) cap.w = width
    if (shifted) cap.shiftGlyph = shifted
    return cap
}

function symbolDigit(symbol, digit) {
    return glyphCap(symbol, 0, digit)
}


function symbolRows(pageLabel) {
    return [
        // Exact column mirror of main Row 0 with levels swapped: every digit,
        // symbol, and paired key (`~`/`\``, `_`/`-`, `+`/`=`) keeps its exact
        // main-page column (15.5u).
        [
            { label: "Esc", key: "Escape", w: 1.0 },
            symbolDigit("~", "`"),
            symbolDigit("!", "1"), symbolDigit("@", "2"),
            symbolDigit("#", "3"), symbolDigit("$", "4"),
            symbolDigit("%", "5"), symbolDigit("^", "6"),
            symbolDigit("&", "7"), symbolDigit("*", "8"),
            symbolDigit("(", "9"), symbolDigit(")", "0"),
            symbolDigit("_", "-"), symbolDigit("+", "="),
            { label: "⌫", key: "BackSpace", w: 1.5 }
        ],
        [
            { label: "Tab", key: "Tab", w: 1.5 },
            glyphCap("[", 1.5), glyphCap("]", 1.5),
            glyphCap("{", 1.5), glyphCap("}", 1.5),
            glyphCap("\\", 1.5), glyphCap("|", 1.5),
            glyphCap(";"), glyphCap(":"), glyphCap("'"), glyphCap("\""),
            { label: "Del", key: "Delete" }
        ],
        // Keeps the 2.0u left column (Caps Lock state stays visible on Symbols)
        // and exposes the remaining reserved math glyphs (`≤`/`≥`, `∞`/`¬`).
        [
            { label: "Caps Lock", key: "caps", w: 2.0 },
            glyphCap(",", 1.5), glyphCap(".", 1.5),
            glyphCap("/", 1.5), glyphCap("<", 1.5),
            glyphCap(">", 1.5), glyphCap("?", 1.5),
            { glyph: "≤", shiftGlyph: "≥" },
            { glyph: "∞", shiftGlyph: "¬" },
            { label: "Enter", key: "Return", w: 2.5 }
        ],
        [
            { label: "Shift", key: "shift", w: 2.5 },
            { glyph: "£", shiftGlyph: "€" },
            { glyph: "¥", shiftGlyph: "¢" },
            { glyph: "°", shiftGlyph: "±" },
            { glyph: "×", shiftGlyph: "≈" },
            { glyph: "÷", shiftGlyph: "≠" },
            { label: "Home", key: "Home" },
            { label: "End", key: "End" },
            { label: "Ins", key: "Insert" },
            { label: "PgUp", key: "Prior" },
            { label: "PgDn", key: "Next" },
            { label: "↑", key: "Up" },
            { label: "Shift", key: "shift", w: 2.0 }
        ],
        commandRow(pageLabel)
    ]
}

// Whether the active keymap's ISO extra key (`LSGT`, between Left Shift and Z)
// carries a base character not already present on levels 1–2 of the 47 ANSI
// main-grid positions. True for ISO layouts (`it`, `de`, `fr`, `es`, `gb`, `ua`)
// and false for `us` and `ru`, without hardcoding any layout code.
function hasDistinctIsoKey(capsFacts) {
    if (!capsFacts || !Array.isArray(capsFacts.LSGT) || capsFacts.LSGT.length === 0)
        return false
    var base = levelDisplay(capsFacts.LSGT[0])
    if (!base) return false
    for (var r = 0; r < 4; r++) {
        for (var c = 0; c < rows[r].length; c++) {
            var pos = rows[r][c].xkb
            if (!pos) continue
            var levels = capsFacts[pos]
            if (!Array.isArray(levels)) continue
            for (var lvl = 0; lvl < 2 && lvl < levels.length; lvl++) {
                var other = levelDisplay(levels[lvl])
                if (other && other.text === base.text && other.deadSym === base.deadSym)
                    return false
            }
        }
    }
    return true
}

// Main letter rows adapted for the active keymap: splits Left Shift (2.5u) into
// Shift (1.5u) + LSGT (1.0u) when `hasDistinctIsoKey` holds, leaving Z and ↑
// at their exact 2.5u / 12.5u coordinates.
function mainRows(capsFacts) {
    if (!hasDistinctIsoKey(capsFacts)) return rows
    var out = rows.slice()
    var row3 = rows[3].slice()
    row3.splice(0, 1,
        { label: "Shift", key: "shift", w: 1.5 },
        { chr: "<", chrShift: ">", xkb: "LSGT" })
    out[3] = row3
    return out
}

// Consistent Fn overlay shared by both pages: replaces Row 0 with F1–F12 and
// maps arrows + Del to laptop navigation (Home, End, PgUp, PgDn, Ins) at zero
// grid cost.
var FN_NAV_SWAPS = {
    Left: { label: "Home", key: "Home" },
    Right: { label: "End", key: "End" },
    Up: { label: "PgUp", key: "Prior" },
    Down: { label: "PgDn", key: "Next" },
    Delete: { label: "Ins", key: "Insert" }
}

function withFnOverlay(sourceRows, mapNav) {
    return sourceRows.map(function (row, r) {
        if (r === 0) return functionRow
        if (mapNav === false) return row
        return row.map(function (cap) {
            var swap = cap.key && FN_NAV_SWAPS[cap.key]
            if (!swap) return cap
            var out = { label: swap.label, key: swap.key }
            if (cap.w !== undefined) out.w = cap.w
            return out
        })
    })
}

// On the symbols page Row 3 already carries Home/End/Ins/PgUp/PgDn natively,
// so Fn swaps only Row 0 to F1–F12 without duplicating navigation keys.
function symbolFunctionRows(pageLabel) {
    return withFnOverlay(symbolRows(pageLabel), false)
}


// Positions whose facts the panel asks for on top of the ones its pages
// declare, because the reserved symbol block may be hosted there and a
// glyph cap names a character rather than a position.
//
// This is a REQUEST list, not a map: which of these the helper actually hosts
// on depends on the layout, and nothing here needs to know — `buildGlyphIndex`
// asks the facts where each character lives. Asking for one the helper left
// alone costs an empty record.
//
// The digit row and the other rows' non-letter positions, which every
// application's keycode table carries, plus the two free positions that
// plumb through both Chromium's Ozone/Wayland DomCode table and Wine's
// substitution. The other exotic free keycodes are excluded: neither
// carries them, so a symbol placed there types in a terminal and produces
// nothing in Electron.
var reservedPositions = [
    "AE01", "AE02", "AE03", "AE04", "AE05", "AE06",
    "AE07", "AE08", "AE09", "AE10", "AE11", "AE12",
    "AD11", "AD12", "AC10", "AC11", "AB08",
    "AB09", "AB10", "TLDE", "BKSL", "LSGT",
    "AB11", "AE13"
]


/// Every positioned cap the panel can draw, in declaration order — the
/// position list a caps request carries. Built from the page declarations
/// (typedRow names each cap's `xkb`), plus RALT and the reserved block,
/// which no page declares. Lives here, beside the declarations it reads,
/// so the field name cannot drift away from the panel's copy of it: the
/// caller that read a renamed field (`k` after the `xkb` rename) got a
/// one-position list back, the helper honestly answered just that
/// position, and twenty-six letter caps drew the built-in tables.
function declaredPositions() {
    var seen = {}
    var out = []
    var pages = [rows, symbolRows("")]
    for (var p = 0; p < pages.length; p++) {
        for (var r = 0; r < pages[p].length; r++) {
            for (var c = 0; c < pages[p][r].length; c++) {
                var pos = pages[p][r][c].xkb
                if (pos && !seen[pos]) {
                    seen[pos] = true
                    out.push(pos)
                }
            }
        }
    }
    if (!seen.RALT) out.push("RALT")
    for (var i = 0; i < reservedPositions.length; i++) {
        var reserved = reservedPositions[i]
        if (!seen[reserved]) {
            seen[reserved] = true
            out.push(reserved)
        }
    }
    return out
}

/// Which real modifiers an exact-level cap holds around its key.
///
/// Levels five to eight are the reserved block's: `<LVL5>`
/// opens them, and Shift and `<LVL3>` choose among the four exactly as they
/// choose among the four below. One table, so a cap, a press and a test
/// cannot disagree about what level 7 means.
function levelChord(level) {
    var value = Number(level) || 1
    return {
        shift: value === 2 || value === 4 || value === 6 || value === 8,
        level3: value === 3 || value === 4 || value === 7 || value === 8,
        level5: value > 4
    }
}

/// Where each drawable character lives in the active keymap: character ->
/// { position, level }.
///
/// By CHARACTER, not by keysym token. The helper's caps facts carry resolved
/// text (`t<text>`) for anything drawable and a keysym name only for symbols
/// that produce no character, so "sterling" is not a thing to look up — "£"
/// is. That turns out to be the better question anyway: a cap wants a
/// character, and it does not care whether the active layout already carried
/// it or the reserved block supplied it.
///
/// First occurrence wins, in LEVEL then position order, so a character the
/// keymap offers twice always resolves to the same chord and the cap does not
/// move when something unrelated changes.
///
/// Level-major, and that is the whole point of the ordering. The block lives
/// on levels five to eight of ordinary positions now, so a
/// position-major scan would find `@` on `AE01`'s catalogue level before
/// `AE02`'s own Shift level and send `<LVL5>`+`<LVL3>` for a character plain
/// Shift already types. Level-major asks the layout first and reaches for the
/// block only for what the layout does not carry — which on `us` is the ten
/// special glyphs and nothing else.
///
/// Eight levels, not four: the block moved above the layout's own levels
/// rather than onto positions of its own.
function buildGlyphIndex(capsFacts) {
    var index = {}
    if (!capsFacts) return index
    var positions = []
    for (var position in capsFacts) positions.push(position)
    positions.sort()
    for (var i = 0; i < 8; i++) {
        for (var p = 0; p < positions.length; p++) {
            var levels = capsFacts[positions[p]]
            if (!Array.isArray(levels) || i >= levels.length) continue
            var entry = levels[i]
            if (!entry || typeof entry.text !== "string" || entry.text === "") continue
            if (index.hasOwnProperty(entry.text)) continue
            index[entry.text] = { position: positions[p], level: i + 1 }
        }
    }
    return index
}


/// A spacer slot: declared, not sniffed — `spacer: true` plus the width
/// that keeps its row on the grid, and nothing else. The panel leaves a
/// declared spacer undrawn and inert; anything that merely happens to
/// carry no key stays a drawing decision, not a layout one.
function isSpacer(capData) {
    return capData.spacer === true
}


// A cap that draws a fixed label — Esc, Enter, the arrows, and Space, whose
// label is deliberately empty — shows the same thing on every layout and has
// no keymap symbol to miss. Only the caps that are supposed to come out of the
// compiled keymap can fall back to a built-in value, and only those are worth
// reporting.
function drawsFixedLabel(capData) {
    return capData.hasOwnProperty("label")
}

// "No answer", distinct from a level that really does resolve to the empty
// string. Spelled with an escape rather than a literal NUL: the literal made
// every `grep` treat this file as binary and skip it silently, which cost two
// separate investigations an afternoon each.
var UNRESOLVED = "\u0000unresolved"

// Whether a two-level cap is a letter pair — the shifted level is simply the
// capital of the base — which holds in any script and needs no per-alphabet
// table. `/^[a-z]$/` recognised only Latin, so Cyrillic and Greek letters were
// treated as punctuation: Caps Lock did nothing on them and they rendered as
// stacked dual keys. Asking merely whether the base has a capital is not
// enough either — French AZERTY carries é on the same key as 2, and é does
// have a capital, so Caps Lock would type 2 instead of É.
function isLetterKey(capData) {
    if (!capData || capData.deadBaseSym || capData.deadShiftSym) return false
    var base = capData.chr || ""
    var shifted = capData.chrShift || ""
    return base.length > 0 && shifted.length > 0
        && base !== shifted && shifted === base.toUpperCase()
}

// The character one cap resolves to, given what Caps and Shift are doing.
// Lives here, not in Keyboard.qml, so that the rule deciding what a
// cap SHOWS lives in the same module as the rules deciding what its press
// TYPES, and the two can only move together, tested at the pure seam: caps
// must match actual typed output, and this function is where they meet.
//
// An exact cap — `&123`'s glyph caps — answers only to the level it carries:
// its press types that level whatever the modifiers are doing (a latched
// Shift or AltGr is spent by it, never applied to it; a locked Shift is
// lifted around the press and restored; Caps affects letters only), so the
// display follows the same rule and never redraws as another
// symbol just because Shift is active. Letters swap on Caps XOR Shift, exactly
// as the panel always drew them. Every other paired cap shifts with Shift
// alone.
// Whether RALT actually maps to ISO_Level3_Shift in the active group's
// compiled keymap (false on e.g. `lv3:ralt_alt` or plain `us`, where holding
// AltGr sends Alt_R rather than level 3).
function raltSelectsLevel3(capsFacts) {
    if (!capsFacts || !Array.isArray(capsFacts.RALT)) return false
    for (var i = 0; i < capsFacts.RALT.length; i++) {
        var entry = capsFacts.RALT[i]
        if (entry && entry.none === "ISO_Level3_Shift") return true
    }
    return false
}

// XKB dead_* keysyms -> display glyph and Unicode combining mark for local
// NFC composition (on-screen emoji search). The helper emits dead keys as
// `{ none: "dead_*" }`; resolving them here keeps European layouts (de/fr/es/pl/
// us(altgr-intl)) honest instead of leaking built-in US legends (decisions §126).
var DEAD_KEY_INFO = {
    dead_acute:       { glyph: "\u00b4", combining: "\u0301" }, // ´
    dead_grave:       { glyph: "`",      combining: "\u0300" }, // `
    dead_circumflex:  { glyph: "^",      combining: "\u0302" }, // ^
    dead_diaeresis:   { glyph: "\u00a8", combining: "\u0308" }, // ¨
    dead_tilde:       { glyph: "~",      combining: "\u0303" }, // ~
    dead_macron:      { glyph: "\u00af", combining: "\u0304" }, // ¯
    dead_breve:       { glyph: "\u02d8", combining: "\u0306" }, // ˘
    dead_abovedot:    { glyph: "\u02d9", combining: "\u0307" }, // ˙
    dead_abovering:   { glyph: "\u00b0", combining: "\u030a" }, // °
    dead_doubleacute: { glyph: "\u02dd", combining: "\u030b" }, // ˝
    dead_caron:       { glyph: "\u02c7", combining: "\u030c" }, // ˇ
    dead_cedilla:     { glyph: "\u00b8", combining: "\u0327" }, // ¸
    dead_ogonek:      { glyph: "\u02db", combining: "\u0328" }, // ˛
    dead_belowdot:    { glyph: "\u25cc\u0323", spacing: "", combining: "\u0323" },
    dead_belowcomma:  { glyph: "\u25cc\u0326", spacing: "", combining: "\u0326" },
    dead_belowmacron: { glyph: "\u02cd", spacing: "\u02cd", combining: "\u0331" },
    dead_hook:        { glyph: "\u25cc\u0309", spacing: "", combining: "\u0309" },
    dead_horn:        { glyph: "\u25cc\u031b", spacing: "", combining: "\u031b" },
    dead_stroke:      { glyph: "\u25cc\u0337", spacing: "", combining: "\u0337" },
    dead_currency:    { glyph: "\u00a4", spacing: "\u00a4", combining: "" },
    dead_greek:       { glyph: "\u03bc", spacing: "\u03bc", combining: "" },
    dead_iota:        { glyph: "\u037a", spacing: "\u037a", combining: "\u0345" }
}

function deadKeySpacing(sym) {
    if (typeof sym !== "string" || sym === "") return ""
    var info = Object.prototype.hasOwnProperty.call(DEAD_KEY_INFO, sym)
        ? DEAD_KEY_INFO[sym] : null
    if (!info) return ""
    return info.spacing !== undefined ? info.spacing : info.glyph
}

function deadKeyGlyph(sym) {
    if (typeof sym !== "string" || sym === "") return ""
    var info = Object.prototype.hasOwnProperty.call(DEAD_KEY_INFO, sym)
        ? DEAD_KEY_INFO[sym] : null
    return info ? info.glyph : ""
}

// Resolve one keymap level fact (`{ text }` or `{ none }`) to `{ text, deadSym }`,
// or null when the level is neither drawable nor a recognized dead key.
function levelDisplay(entry) {
    if (!entry) return null
    if (typeof entry.text === "string" && entry.text !== "")
        return { text: entry.text, deadSym: "" }
    if (typeof entry.none === "string" && entry.none !== "") {
        var glyph = deadKeyGlyph(entry.none)
        if (glyph !== "") return { text: glyph, deadSym: entry.none }
    }
    return null
}

// Compose one pending dead keysym with a typed character for local search
// input (emoji search on-screen keys). Uses standard Unicode NFC canonical
// composition when a precomposed character exists; dead+space or dead+self
// emits the spacing diacritic; uncomposable pairs emit glyph + nextChar.
// Non-canonical XCompose pairs that Unicode NFC does not precompose (e.g.
// Polish dead_stroke + l -> ł, Nordic o -> ø, Croatian d -> đ).
var DEAD_KEY_COMPOSE_EXTRA = {
    dead_stroke: {
        l: "\u0142", L: "\u0141",
        o: "\u00f8", O: "\u00d8",
        d: "\u0111", D: "\u0110",
        t: "\u0167", T: "\u0166"
    }
}

function composeDeadKey(deadSym, nextChar) {
    var info = (typeof deadSym === "string"
        && Object.prototype.hasOwnProperty.call(DEAD_KEY_INFO, deadSym))
        ? DEAD_KEY_INFO[deadSym] : null
    var ch = String(nextChar === undefined || nextChar === null ? "" : nextChar)
    if (!info) return ch
    var spacing = info.spacing !== undefined ? info.spacing : info.glyph
    if (ch === "" || ch === " " || ch === info.glyph || (spacing !== "" && ch === spacing))
        return spacing
    if (Object.prototype.hasOwnProperty.call(DEAD_KEY_COMPOSE_EXTRA, deadSym)
            && Object.prototype.hasOwnProperty.call(DEAD_KEY_COMPOSE_EXTRA[deadSym], ch)) {
        return DEAD_KEY_COMPOSE_EXTRA[deadSym][ch]
    }
    if (info.combining !== "" && typeof String.prototype.normalize === "function") {
        var combined = (ch + info.combining).normalize("NFC")
        if (combined.length === 1) return combined
    }
    return spacing + ch
}

function deadKeyUnderModifiers(capData, capsOn, shiftOn, altgrOn) {
    if (!capData || capData.exact === true) return ""
    var effectiveShift = isLetterKey(capData) ? (capsOn !== shiftOn) : shiftOn
    if (altgrOn === true && (capData.chrAlt || capData.chrAltShift))
        return effectiveShift ? (capData.deadAltShiftSym || "") : (capData.deadAltSym || "")
    if (effectiveShift && capData.chrShift) return capData.deadShiftSym || ""
    return capData.deadBaseSym || ""
}

function charUnderModifiers(capData, capsOn, shiftOn, altgrOn) {
    if (capData.exact === true) {
        return (capData.dual === true && shiftOn && capData.chrShift)
            ? capData.chrShift : (capData.chr || "")
    }
    var effectiveShift = isLetterKey(capData) ? (capsOn !== shiftOn) : shiftOn
    if (altgrOn === true && (capData.chrAlt || capData.chrAltShift)) {
        return effectiveShift ? (capData.chrAltShift || "") : (capData.chrAlt || "")
    }
    return effectiveShift && capData.chrShift ? capData.chrShift : capData.chr
}

/// What the compiled keymap has to say about one cap, expressed as the fields
/// to lay over it — never as an edit to the cap itself. Positions the keymap
/// does not cover are appended to `misses` and left for the caller to report;
/// a miss is a reporting matter, not an error.
///
/// Entries are the helper's keycap facts: already
/// resolved level answers, `{ text }` for drawable character text and
/// `{ none }` for a level with nothing to draw. There is no second reading:
/// this is the only place a position's carried character is decided, so two
/// authorities can never disagree about it.
function capOverlay(capData, symbols, misses) {
    var levels = Array.isArray(symbols) ? symbols : []
    var displayAt = function (index) {
        if (index >= levels.length) return null
        return levelDisplay(levels[index])
    }
    var textAt = function (index) {
        if (index >= levels.length) return UNRESOLVED
        var answer = levels[index]
        return answer && typeof answer.text === "string" ? answer.text : UNRESOLVED
    }
    // The miss text for one level: what the keymap actually has there, or the
    // honest name for the hole — a level past the entry's length is "no symbol
    // at this level", a position with no entry at all is the plainer "no
    // keymap entry".
    var missToken = function (index) {
        if (levels.length === 0) return "<no keymap entry>"
        var answer = levels[index]
        if (answer && answer.none !== undefined)
            return answer.none === "" ? "<no symbol at this level>" : answer.none
        return "<no symbol at this level>"
    }

    // The symbols page's dual cap: both levels from the keymap, no built-in character behind
    // either. Whichever level resolves is carried as t (base) / s (shifted)
    // and the panel draws the stacked pair with Shift-swapped emphasis, so
    // the page SHOWS what Shift does to every cap. A level that does not
    // resolve is a miss; a cap with neither resolving is marked unavailable —
    // dim, press-refusing, never a silent blank. What a cap
    // does with a latched Shift is the main page's own pairing semantics
    // (non-exact press in Keyboard.qml), decided by ModifierReducer.js;
    // nothing here changes a reducer fact.
    if (capData.dual) {
        var dual = {}
        var dualBase = textAt(0)
        if (dualBase !== UNRESOLVED) dual.chr = dualBase
        else misses.push(capData.xkb + "=" + missToken(0))
        var dualShifted = textAt(1)
        if (dualShifted !== UNRESOLVED) dual.chrShift = dualShifted
        else misses.push(capData.xkb + "^=" + missToken(1))
        if (dual.chr === undefined && dual.chrShift === undefined)
            dual.unavailable = true
        return dual
    }

    if (levels.length === 0) {
        if (!drawsFixedLabel(capData)) misses.push(capData.xkb + "=<no keymap entry>")
        return {}
    }

    // A main-page cap keeps whichever of its two built-in characters the
    // keymap failed to supply, so the overlay carries only the levels that
    // resolved (including recognized XKB dead_* diacritics).
    var overlay = {}
    var base = displayAt(0)
    if (base !== null) {
        overlay.chr = base.text
        if (base.deadSym !== "") overlay.deadBaseSym = base.deadSym
    } else if (!drawsFixedLabel(capData)) {
        misses.push(capData.xkb + "=" + missToken(0))
    }

    if (levels.length > 1) {
        var shifted = displayAt(1)
        if (shifted !== null) {
            overlay.chrShift = shifted.text
            if (shifted.deadSym !== "") overlay.deadShiftSym = shifted.deadSym
        } else if (!drawsFixedLabel(capData)) {
            misses.push(capData.xkb + "^=" + missToken(1))
        }
    }
    // Levels 3 and 4 (AltGr / AltGr+Shift) are optional: attach when drawable
    // or a recognized dead key so activating AltGr updates main-grid legends.
    if (levels.length > 2) {
        var alt3 = displayAt(2)
        if (alt3 !== null) {
            overlay.chrAlt = alt3.text
            if (alt3.deadSym !== "") overlay.deadAltSym = alt3.deadSym
        }
    }
    if (levels.length > 3) {
        var alt4 = displayAt(3)
        if (alt4 !== null) {
            overlay.chrAltShift = alt4.text
            if (alt4.deadSym !== "") overlay.deadAltShiftSym = alt4.deadSym
        }
    }
    return overlay
}

/// A silent substitution is the failure mode this guards against: the awk
/// program breaks, the map comes back empty, and the built-in US table stays
/// on screen while the label says "Ukrainian". One line per rebuild rather
/// than one per key, so a wholly empty map is loud without being sixty lines
/// of noise.
function reportMisses(misses, layoutCode) {
    if (misses.length === 0) return
    var shown = misses.slice(0, 12).join(" ")
    if (misses.length > 12) shown += " … and " + (misses.length - 12) + " more"
    reportOnce("[oskar] keycap fallback to built-in table for " + layoutCode
        + ": " + misses.length + " cap(s): " + shown)
}

/// The same complaint, said once.
///
/// `applyLanguage` runs on every facts change AND on every page toggle, and
/// it runs before the caller's identity check can decide the rows did not
/// change, so toggling to `&123` and back on a keymap that is missing
/// something would print the same line every time without this guard. What
/// is worth knowing is that the keymap is short, not how many times the user
/// pressed a key.
var lastReport = ""
function reportOnce(line) {
    if (line === lastReport) return
    lastReport = line
    console.error(line)
}

/// The page's declared rows, resolved against a compiled keymap.
///
/// `rows` and `symbolRows` are module-level declarations that outlive every
/// layout change, so this returns a fresh cap for each one rather than writing
/// into them: a pass that edited them in place would leave the previous
/// language's characters on any cap the new keymap does not cover. Deep-copying
/// the whole table first would also do that, but building each cap as source
/// plus overlay means there is no copy to keep in step with the declaration.
function applyLanguage(rowsSource, layoutCode, capsFacts) {
    // One fact source: the helper's acknowledged keycap facts, resolved by
    // libxkbcommon against the very keymap that types. Every cap is a glyph
    // cap or a positioned cap now, so a second compiled source would cost a
    // process per layout change and could raise "keymap unavailable" over
    // caps that were perfectly good.
    //
    // With `capsFacts` absent — facts still in flight, or an unresolved
    // mismatch — the built-in table draws as the gated last-resort fallback
    // while the panel's status owns saying why; that window
    // is deliberately NOT reported per cap, or every group switch would log
    // a forty-line miss report for facts that are milliseconds away. With
    // facts in hand, a position they do not answer is a loud per-cap miss,
    // exactly as before.
    var misses = []
    var glyphIndex = null
    // Glyph caps asked for and glyph caps answered. A page where NONE of them
    // resolved is not fifty independent misses — it is the reserved block
    // missing, and saying so once is the only useful thing to print. This
    // counts what actually drew rather than cross-checking a hosted-position
    // list, which cannot tell a hosted position from one that natively has
    // eight levels; the question that matters is whether any symbol cap can
    // type.
    var glyphCaps = 0
    var glyphHits = 0
    var resolved = rowsSource.map(function (row) {
        return row.map(function (capData) {
            var overlay
            if (capData.glyph) {
                // A cap that asks for a character and lets the keymap say
                // where it lives. Unresolved means the active keymap cannot
                // produce it at all: dim and press-refusing, never a blank
                // cap that looks typeable.
                //
                // `shiftGlyph` makes it a dual cap, drawn by the panel the
                // way every other dual cap is — the Shift character dim on
                // top, the base bright below — so a symbol hidden behind
                // Shift is still visibly THERE. The two halves resolve
                // independently: one can sit at level 1 of a position the
                // active layout owns while the other sits at level 3 of the
                // reserved block, and the press follows whichever is typed.
                if (!glyphIndex) glyphIndex = buildGlyphIndex(capsFacts)
                var glyphHit = glyphIndex[capData.glyph]
                glyphCaps += 1
                if (glyphHit) {
                    glyphHits += 1
                    // `level3` says this chord needs the <LVL3> POSITION
                    // rather than RALT, which is not something the level
                    // alone decides — a pair cap at level 3 wants RALT. The
                    // rest of the chord is the level's, and `typeCap` reads
                    // it from `levelChord`; a second copy here would be one
                    // more thing to keep in step.
                    overlay = { chr: capData.glyph, xkb: glyphHit.position,
                                baseLvl: glyphHit.level, exact: true,
                                level3: levelChord(glyphHit.level).level3 }
                    if (capData.shiftGlyph) {
                        var shiftHit = glyphIndex[capData.shiftGlyph]
                        if (shiftHit) {
                            overlay.dual = true
                            overlay.chrShift = capData.shiftGlyph
                            overlay.xkbShift = shiftHit.position
                            overlay.slvl = shiftHit.level
                            overlay.shiftLevel3 = levelChord(shiftHit.level).level3
                        } else {
                            // A Shift half the keymap cannot produce is simply
                            // absent: drawing it grey would promise a keystroke
                            // that does nothing. The base half still types.
                            misses.push(capData.shiftGlyph + " (shift of "
                                + capData.glyph + ") is not in this keymap")
                        }
                    }
                } else {
                    // The base did not resolve, so the whole cap is refused —
                    // including a Shift half that did. `disabled` gates the
                    // press for the cap as a whole, so attaching the upper
                    // glyph here would draw a character the cap cannot type,
                    // which is exactly the broken promise this guards
                    // against. Both
                    // halves are reported: a page quietly losing caps on a
                    // keymap with fewer free positions is how this goes
                    // unnoticed.
                    overlay = { chr: capData.glyph, unavailable: true }
                    misses.push(capData.glyph + " is not in this keymap")
                    if (capData.shiftGlyph)
                        misses.push(capData.shiftGlyph + " (shift of "
                            + capData.glyph + ") is unreachable: its base is not")
                }
            } else if (!capData.xkb)
                // No position, no keymap question. `fixedGlyph`/`latin`
                // fields are unused — nothing in the tree sets them — and
                // the declared-vocabulary pin in tests/keyboard-layout.qml
                // keeps them from coming back by accident.
                overlay = {}
            else if (capsFacts)
                overlay = capOverlay(capData, capsFacts[capData.xkb], misses)
            else
                overlay = {}
            return Object.assign({}, capData, overlay)
        })
    })
    // Both, not one or the other: the cause line explains a page with no
    // symbols, and the miss list is still the only place a positioned cap's
    // own miss is named.
    if (capsFacts && glyphCaps > 0 && glyphHits === 0)
        reportOnce("[oskar] not one character this page draws is in the keymap"
            + " the helper installed: the reserved symbol block did not land"
            + " (decisions §33), so every symbol cap draws unavailable."
            + " " + glyphCaps + " cap(s) affected. A layout option that puts"
            + " Hyper or ISO_Level5_Shift on a real key keeps the block off"
            + " ordinary positions, which is the usual cause.")
    reportMisses(misses, layoutCode)
    return resolved
}

// The rows label special keys by keysym ("Return", "BackSpace"). The daemon
// speaks key positions instead, so the compositor decides what a position
// means — which is what lets one keystroke work on any layout and reach
// XWayland clients. This maps the keysyms already present in the layout table
// onto xkb positions.
var keysymPositions = {
    Escape: "ESC",
    Tab: "TAB",
    Return: "RTRN",
    BackSpace: "BKSP",
    Delete: "DELE",
    Left: "LEFT",
    Right: "RGHT",
    Up: "UP",
    Down: "DOWN",
    Home: "HOME",
    End: "END",
    Prior: "PGUP",
    Next: "PGDN",
    Insert: "INS",
    XF86AudioPrev: "I173",
    XF86AudioNext: "I171"
}

// Modifier positions are not here: they belong to ModifierReducer.js, which
// is the only thing that presses one, and a second table of them is a second
// thing to keep in step.

function positionForKeysym(keysym) {
    var name = String(keysym || "")
    if (keysymPositions.hasOwnProperty(name)) return keysymPositions[name]
    // F1..F12 sit at FK01..FK12.
    var fkey = /^F([1-9]|1[0-2])$/.exec(name)
    if (fkey) {
        var index = fkey[1]
        return "FK" + (index.length < 2 ? "0" + index : index)
    }
    return ""
}
