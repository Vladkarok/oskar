// The keycap pipeline driven as a pure module:
// what rows the page declares for what the keymap resolved, and what each cap
// draws versus what its press types.
// Run with tools/run-tests.sh — no compositor, no display. The real-keymap
// end of the same question is answered in the nested-session evidence run;
// this suite pins the rules the module must keep whatever a keymap says.
import QtQml
import "../KeyboardLayout.js" as Layout
import "harness.js" as T

QtObject {
    Component.onCompleted: {
        // ---- synthetic keymaps shaped like the real ones ----
        //
        // The review measured the real compiled maps at 18 (ua), 26 (gb) and
        // 23 (fr) available curated symbols; the counts are not the point —
        // the row rule is. `mapOf` spreads the first `count` curated tokens
        // over distinct positions at levels 1..4, the same shape the real
        // pipeline's symbolMap carries, so curatedPageRows sees exactly what
        // it sees in production.
        function directSymbolFacts() {
            var glyphs = [
                "!", "1", "@", "2", "#", "3", "$", "4",
                "%", "5", "^", "6", "&", "7", "*", "8",
                "(", "9", ")", "0", "`", "-", "=", "[",
                "]", "{", "}", "\\", "|", ";", ":", "'",
                "\"", ",", ".", "/", "_", "+", "<", ">",
                "?", "~", "£", "€", "¥", "¢", "°", "±",
                "×", "≈", "÷", "≠", "¬", "≤", "≥", "∞"
            ]
            // The shape the helper actually installs: the
            // catalogue on levels five to eight of positions that keep their
            // own levels one to four. This fixture is the hard case — a
            // layout carrying NOTHING of its own, so every cap has to come
            // out of the block — and `usDigitRowFacts` below is the ordinary
            // one, where the layout already answers and the block is not
            // reached for.
            var facts = {}
            for (var i = 0; i < glyphs.length; i += 4) {
                facts[Layout.reservedPositions[i / 4]] = [
                    { none: "" }, { none: "" }, { none: "" }, { none: "" },
                    { text: glyphs[i] }, { text: glyphs[i + 1] },
                    { text: glyphs[i + 2] }, { text: glyphs[i + 3] }
                ]
            }
            return facts
        }

        function usDigitRowFacts() {
            var glyphs = [
                "!", "1", "@", "2", "#", "3", "$", "4",
                "%", "5", "^", "6", "&", "7", "*", "8",
                "(", "9", ")", "0", "`", "-", "=", "[",
                "]", "{", "}", "\\", "|", ";", ":", "'",
                "\"", ",", ".", "/", "_", "+", "<", ">",
                "?", "~", "£", "€", "¥", "¢", "°", "±",
                "×", "≈", "÷", "≠", "¬", "≤", "≥", "∞"
            ]
            var digits = "1234567890"
            var symbols = "!@#$%^&*()"
            var facts = {}
            for (var i = 0; i < glyphs.length; i += 4) {
                var position = Layout.reservedPositions[i / 4]
                var own = [{ none: "" }, { none: "" }, { none: "" }, { none: "" }]
                var slot = i / 4
                if (slot < 10)
                    own = [{ text: digits[slot] }, { text: symbols[slot] },
                           { none: "" }, { none: "" }]
                facts[position] = own.concat([
                    { text: glyphs[i] }, { text: glyphs[i + 1] },
                    { text: glyphs[i + 2] }, { text: glyphs[i + 3] }
                ])
            }
            return facts
        }

        function controlRowIndex(rows) {
            for (var i = 0; i < rows.length; i++) {
                var hasShift = false
                var hasEnter = false
                for (var j = 0; j < rows[i].length; j++) {
                    if (rows[i][j].key === "shift") hasShift = true
                    if (rows[i][j].key === "Return") hasEnter = true
                }
                if (hasShift && hasEnter) return i
            }
            return -1
        }

        function escapeRowIndex(rows) {
            for (var i = 0; i < rows.length; i++) {
                var hasEsc = false
                var hasBack = false
                for (var j = 0; j < rows[i].length; j++) {
                    if (rows[i][j].key === "Escape") hasEsc = true
                    if (rows[i][j].key === "BackSpace") hasBack = true
                }
                if (hasEsc && hasBack) return i
            }
            return -1
        }

        // ---- R2: the page keeps its essential controls at any availability ----

        // ---- R3: an exact cap draws exactly the level it types ----

        // ---- the moved display rule, pinned at its new single home ----

        T.test("letter caps still swap case under Shift and Caps exactly as before", function () {
            var q = { chr: "q", chrShift: "Q" }
            T.equal(Layout.charUnderModifiers(q, false, false), "q")
            T.equal(Layout.charUnderModifiers(q, false, true), "Q")
            T.equal(Layout.charUnderModifiers(q, true, false), "Q")
            // Caps and Shift together cancel back to lowercase — the rule the
            // panel has always drawn letters with (caps !== shift).
            T.equal(Layout.charUnderModifiers(q, true, true), "q")
        })

        T.test("caps alone still does not shift a non-letter paired cap", function () {
            var dash = { chr: "-", chrShift: "_" }
            T.equal(Layout.charUnderModifiers(dash, false, false), "-")
            T.equal(Layout.charUnderModifiers(dash, false, true), "_")
            T.equal(Layout.charUnderModifiers(dash, true, false), "-")
            T.equal(Layout.charUnderModifiers(dash, true, true), "_")
        })

        T.test("isLetterKey keeps its rule: capital-of-base is a letter, é/2 is not", function () {
            T.equal(Layout.isLetterKey({ chr: "q", chrShift: "Q" }), true)
            T.equal(Layout.isLetterKey({ chr: "\u0430", chrShift: "\u0410" }), true)  // Cyrillic а/А
            T.equal(Layout.isLetterKey({ chr: "\u00e9", chrShift: "\u00c9" }), true)  // é/É
            // The French é key is not a letter pair: Caps alone types the
            // base é — never É, never 2 — while Shift alone types 2. Asking
            // merely whether the base has a capital would have made Caps
            // behave as if this key were É's.
            T.equal(Layout.isLetterKey({ chr: "\u00e9", chrShift: "2" }), false)
            T.equal(Layout.isLetterKey({ chr: "2", chrShift: "@" }), false)
            T.equal(Layout.isLetterKey({ chr: "-", chrShift: "" }), false)
            T.equal(Layout.isLetterKey({ chr: "", chrShift: "Q" }), false)
        })

        // ---- the helper-facts (text) overlay path ----

        T.test("a dual cap draws both helper text levels stacked", function () {
            var misses = []
            var overlay = Layout.capOverlay(
                { k: "AE01", dual: true },
                [{ text: "1" }, { text: "!" }], misses)
            T.equal(overlay.chr, "1")
            T.equal(overlay.chrShift, "!")
            T.equal(misses.length, 0)
        })

        T.test("a helper level with nothing to draw is a miss and can disable the cap", function () {
            var misses = []
            var overlay = Layout.capOverlay(
                { xkb: "TLDE", dual: true },
                [{ text: "`" }, { none: "" }], misses)
            T.equal(overlay.chr, "`")
            T.equal(overlay.chrShift, undefined)
            T.equal(misses.length, 1)
            T.equal(misses[0], "TLDE^=<no symbol at this level>")
            // Both levels unanswered: dim and press-refusing, never blank
            // and typeable (spec-v1.1 \u00a73) — same as the token path.
            var misses2 = []
            var gone = Layout.capOverlay(
                { xkb: "TLDE", dual: true },
                [{ none: "dead_acute" }, { none: "" }], misses2)
            T.equal(gone.unavailable, true)
            T.equal(misses2.length, 2)
            T.equal(misses2[0], "TLDE=dead_acute")
        })

        T.test("a main-page pair keeps its built-in level where the helper has none", function () {
            var misses = []
            var overlay = Layout.capOverlay(
                { xkb: "AD01", chr: "q", chrShift: "Q" },
                [{ text: "\u0439" }, { none: "" }], misses)
            T.equal(overlay.chr, "\u0439")
            T.equal(overlay.chrShift, undefined)
            T.equal(misses.length, 1)
        })

        T.test("a glyph cap resolves by character, at whatever level carries it", function () {
            // The cap names a character; the keymap says where it
            // lives. Level 3 and 4 additionally ask for <LVL3> rather than
            // RALT, because RALT is ISO_Level3_Shift only on some layouts.
            var facts = {
                AE05: [{ text: "5" }, { text: "%" }, { none: "" }, { none: "" }],
                AB11: [{ text: "£" }, { text: "¥" }, { text: "°" }, { text: "×" }]
            }
            var resolved = Layout.applyLanguage(
                [[{ glyph: "£" }, { glyph: "°" }, { glyph: "%" }, { glyph: "\u2603" }]],
                "us", facts)[0]
            T.equal(resolved[0].xkb, "AB11")
            // baseLvl, not lvl: the press reads baseLvl for the unshifted
            // half, and lvl is the curated page's single-level cap shape.
            T.equal(resolved[0].baseLvl, 1)
            T.equal(resolved[0].exact, true)
            T.equal(resolved[0].level3, false)
            T.equal(resolved[0].chr, "£")
            // Level three: same position, and the chord must move off RALT.
            T.equal(resolved[1].baseLvl, 3)
            T.equal(resolved[1].level3, true)
            // A character the active layout already carries resolves there —
            // the cap does not care which source supplied it.
            T.equal(resolved[2].xkb, "AE05")
            T.equal(resolved[2].baseLvl, 2)
            // And one nothing carries is dim and press-refusing, not blank.
            T.equal(resolved[3].unavailable, true)
            T.equal(resolved[3].chr, "\u2603")
        })

        T.test("a glyph cap whose base is missing refuses its Shift half too", function () {
            // The cap is gated as a whole — `disabled` refuses the press — so
            // an upper glyph drawn over an unavailable base would promise a
            // character the cap cannot type. Both halves are reported, because
            // a page silently losing caps on a keymap with fewer free
            // positions is exactly how this goes unnoticed.
            var facts = { AB11: [{ text: "\u00a5" }] }
            var resolved = Layout.applyLanguage(
                [[{ glyph: "\u00a3", shiftGlyph: "\u00a5" }]], "us", facts)[0][0]
            T.equal(resolved.unavailable, true)
            T.equal(resolved.chr, "\u00a3")
            T.equal(resolved.chrShift, undefined)
            T.equal(resolved.xkbShift, undefined)
            T.equal(resolved.dual, undefined)
        })

        T.test("the glyph index takes the first occurrence, in position order", function () {
            // A character two positions can produce must always resolve to
            // the same chord, or the cap would move when something unrelated
            // to it changed.
            var index = Layout.buildGlyphIndex({
                I149: [{ text: "£" }],
                AB11: [{ text: "£" }, { text: "¥" }]
            })
            T.equal(index["£"].position, "AB11")
            T.equal(index["£"].level, 1)
            T.equal(index["¥"].level, 2)
            // Levels five to eight are where the block lives, so they
            // are indexed and they carry the level the press needs.
            // Past eight is past every chord the panel has.
            var deep = Layout.buildGlyphIndex({
                AB11: [{ none: "" }, { none: "" }, { none: "" }, { none: "" },
                       { text: "☃" }, { none: "" }, { none: "" }, { text: "∞" },
                       { text: "☂" }]
            })
            T.equal(deep["☃"].level, 5)
            T.equal(deep["∞"].level, 8)
            T.equal(deep["☂"], undefined)
            T.equal(Object.keys(Layout.buildGlyphIndex(null)).length, 0)
        })

        T.test("applyLanguage draws every positioned cap from the helper facts", function () {
            // One source: a positioned cap and a glyph cap both resolve
            // against the same helper facts and can never disagree
            // about the keymap.
            var facts = {
                AD01: [{ text: "\u0439" }, { text: "\u0419" }],
                AD02: [{ text: "\u0446" }, { text: "\u0426" },
                       { text: "\u20b4" }, { none: "" }]
            }
            var resolved = Layout.applyLanguage(
                [[{ chr: "q", chrShift: "Q", xkb: "AD01" }, { glyph: "\u20b4" }]], "ua", facts)
            T.equal(resolved[0][0].chr, "\u0439")
            T.equal(resolved[0][0].chrShift, "\u0419")
            // The glyph cap found its character at level 3 of AD02 and asks
            // for the level-three chord rather than a position of its own.
            T.equal(resolved[0][1].chr, "\u20b4")
            T.equal(resolved[0][1].xkb, "AD02")
            T.equal(resolved[0][1].baseLvl, 3)
            T.equal(resolved[0][1].level3, true)
        })

        T.test("applyLanguage with no helper facts keeps built-ins and stays quiet", function () {
            // Facts in flight or unresolved: the built-in table draws as the
            // gated last resort and the status line owns the reason — that
            // window must not log a per-cap miss flood on every rebuild.
            var resolved = Layout.applyLanguage(
                [[{ chr: "q", chrShift: "Q", xkb: "AD01" }]], "ua", null)
            T.equal(resolved[0][0].chr, "q")
            T.equal(resolved[0][0].chrShift, "Q")
        })

        T.test("applyLanguage with helper facts misses a missing position loudly", function () {
            var resolved = Layout.applyLanguage(
                [[{ chr: "q", chrShift: "Q", xkb: "AD01" }, { chr: "w", chrShift: "W", xkb: "AD02" }]],
                "ua", { AD01: [{ text: "\u0439" }, { text: "\u0419" }] })
            T.equal(resolved[0][0].chr, "\u0439")
            // AD02 has no record at all: built-in kept, miss recorded.
            T.equal(resolved[0][1].chr, "w")
        })

        // ---- pair caps on &123 (compact-control-map.md) ----

        function unitsLeftOf(row, key) {
            var sum = 0
            for (var i = 0; i < row.length; i++) {
                if (row[i].key === key) return sum
                sum += row[i].w || 1
            }
            return -1
        }

        function shiftEnterRow(rows) {
            var i = controlRowIndex(rows)
            return i >= 0 ? rows[i] : []
        }

        function pairKeys(row) {
            var out = []
            for (var i = 0; i < row.length; i++) {
                if (row[i].pair === true) out.push(row[i].xkb)
            }
            return out
        }

        function spacerCount(row) {
            var n = 0
            for (var i = 0; i < row.length; i++) {
                if (Layout.isSpacer(row[i])) n += 1
            }
            return n
        }

        function rowSum(row) {
            var sum = 0
            for (var i = 0; i < row.length; i++) sum += row[i].w || 1
            return sum
        }

        // ua's 12 pair positions in curated-token category order
        // (docs/compact-control-map.md §2.2 / §3.2).
        var uaPairOrder = [
            "AE04", "AE03", "AE12", "AE05", "AE02", "AB08", "AB09", "AE11",
            "AB10", "AB03", "AD04", "AB06"
        ]

        function uaSymbolMap() {
            return {
                RALT: ["ISO_Level3_Shift", "", "", ""],
                AE04: ["4", "quotedbl", "", "EuroSign"],
                AE03: ["3", "numerosign", "section", "U20B4"],
                AE12: ["equal", "percent", "notequal", "plusminus"],
                AE05: ["5", "colon", "degree", ""],
                AE02: ["2", "quotedbl", "twosuperior", ""],
                AB08: ["Cyrillic_be", "Cyrillic_BE", "guillemotleft", ""],
                AB09: ["Cyrillic_yu", "Cyrillic_YU", "guillemotright",
                    "leftdoublequotemark"],
                AE11: ["minus", "underscore", "emdash", "endash"],
                AB10: ["period", "comma", "", "ellipsis"],
                AB03: ["Cyrillic_es", "Cyrillic_ES", "copyright", ""],
                AD04: ["Cyrillic_ka", "Cyrillic_KA", "registered", ""],
                AB06: ["Cyrillic_te", "Cyrillic_TE", "trademark", ""],
                // One curated token already one-click at block L1 (not a pair).
                AC10: ["numerosign", "", "", ""]
            }
        }

        T.test("letters stay five rows and the command row is unchanged", function () {
            T.equal(Layout.rows.length, 5)
            T.deepEqual(Layout.rows[4], Layout.commandRow("&123"))
            T.equal(Layout.rows[0][0].key, "Escape")
            T.equal(Layout.rows[0][2].xkb, "AE01")
        })

        T.test("direct symbols keep the five-row grid and fixed control geometry", function () {
            var rows = Layout.symbolRows("ABC")
            T.equal(rows.length, 5)
            T.deepEqual(rows[4], Layout.commandRow("ABC"))
            for (var i = 0; i < rows.length; i++)
                T.equal(Math.abs(rowSum(rows[i]) - 15.5) < 0.01, true)
            T.equal(rows[0][0].key, "Escape")
            T.equal(rows[0][0].w, Layout.rows[0][0].w)
            T.equal(unitsLeftOf(rows[0], "BackSpace"), 14)
            T.equal(rows[0][rows[0].length - 1].w, 1.5)
            T.equal(rows[1][0].key, "Tab")
            T.equal(rows[1][0].w, Layout.rows[1][0].w)
            T.equal(unitsLeftOf(rows[1], "Delete"), 14.5)
            T.equal(unitsLeftOf(rows[2], "Return"), 13)
            T.equal(rows[2][rows[2].length - 1].w, 2.5)
            T.equal(rows[3][0].key, "shift")
            T.equal(rows[3][0].w, Layout.rows[3][0].w)
            T.equal(unitsLeftOf(rows[3], "Up"), 12.5)
            T.equal(rows[3][rows[3].length - 1].key, "shift")
            T.equal(rows[3][rows[3].length - 1].w,
                Layout.rows[3][Layout.rows[3].length - 1].w)
            // Both pages are five rows, which is what the panel reserves
            // height for.
            T.equal(Math.max(Layout.rows.length, rows.length), 5)
        })

        T.test("top symbols align with main Row 0 and shift to digits with exact level chords", function () {
            var rows = Layout.applyLanguage(Layout.symbolRows("ABC"), "ua",
                directSymbolFacts())
            // Row 0 mirrors main Row 0: Esc, ~/`, !/1 .. )/0, _/-, +/=, ⌫
            T.equal(rows[0][1].chr, "~")
            T.equal(rows[0][1].chrShift, "`")
            T.equal(rows[0][12].chr, "_")
            T.equal(rows[0][12].chrShift, "-")
            T.equal(rows[0][13].chr, "+")
            T.equal(rows[0][13].chrShift, "=")
            var symbols = "!@#$%^&*()"
            var digits = "1234567890"
            for (var i = 0; i < 10; i++) {
                var cap = rows[0][i + 2]
                T.equal(cap.chr, symbols[i])
                T.equal(cap.chrShift, digits[i])
                T.equal(cap.xkb, Layout.reservedPositions[Math.floor(i / 2)])
                T.equal(cap.xkbShift, cap.xkb)
                T.equal(cap.baseLvl, (i % 2) * 2 + 5)
                T.equal(cap.slvl, (i % 2) * 2 + 6)
                T.equal(cap.exact, true)
                T.equal(cap.level3, (i % 2) === 1)
                T.equal(cap.shiftLevel3, (i % 2) === 1)
                T.equal(Layout.levelChord(cap.baseLvl).level5, true)
                T.equal(Layout.levelChord(cap.slvl).level5, true)
                // Dual exact caps shift properly in charUnderModifiers too (for Emoji search).
                T.equal(Layout.charUnderModifiers(cap, false, false), symbols[i])
                T.equal(Layout.charUnderModifiers(cap, false, true), digits[i])
            }
        })

        T.test("the layout answers first and the block only for what it lacks", function () {
            var rows = Layout.applyLanguage(Layout.symbolRows("ABC"), "us",
                usDigitRowFacts())
            for (var i = 0; i < 10; i++) {
                var cap = rows[0][i + 2]
                T.equal(cap.baseLvl, 2, "symbol " + i + " is a level-2 press")
                T.equal(cap.slvl, 1, "digit " + i + " is a level-1 press")
                T.equal(Layout.levelChord(cap.baseLvl).level5, false)
                T.equal(Layout.levelChord(cap.slvl).level5, false)
                T.equal(cap.level3, false)
                T.equal(cap.shiftLevel3, false)
            }
            var index = Layout.buildGlyphIndex(usDigitRowFacts())
            var glyphs = ["£", "€", "¥", "¢", "°", "±", "×", "≈", "÷", "≠", "≤", "≥", "∞", "¬"]
            for (var g = 0; g < glyphs.length; g++) {
                T.equal(index[glyphs[g]] !== undefined, true, glyphs[g] + " resolves")
                T.equal(Layout.levelChord(index[glyphs[g]].level).level5, true,
                    glyphs[g] + " comes from the block")
            }
        })

        T.test("Fn swaps Row 0 to Esc(1.5)+F1..F12+⌫(2.0) and maps arrows/Del to nav on main only", function () {
            var fnMain = Layout.withFnOverlay(Layout.rows, true)
            var fnSym = Layout.symbolFunctionRows("ABC")
            T.deepEqual(fnMain[0], Layout.functionRow)
            T.deepEqual(fnSym[0], Layout.functionRow)
            T.equal(fnMain[0][0].label, "Esc")
            T.equal(fnMain[0][0].w, 1.5)
            T.equal(fnMain[0][1].key, "F1")
            T.equal(fnMain[0][12].key, "F12")
            T.equal(fnMain[0][13].w, 2.0)
            T.equal(Math.abs(rowSum(fnMain[0]) - 15.5) < 0.01, true)
            // Main page: Del -> Ins, Up -> PgUp, Left -> Home, Down -> PgDn, Right -> End
            T.equal(fnMain[1][fnMain[1].length - 1].key, "Insert")
            T.equal(fnMain[3][fnMain[3].length - 2].key, "Prior")
            T.equal(unitsLeftOf(fnMain[4], "Home"), 11.5)
            T.equal(unitsLeftOf(fnMain[4], "Next"), 12.5)
            T.equal(unitsLeftOf(fnMain[4], "End"), 13.5)
            // Symbols page already carries Home/End/Ins/PgUp/PgDn on Row 3, so
            // arrows stay arrows and no duplicate PgUp/Home/End appears.
            T.equal(fnSym[3][1].glyph, "£")
            T.equal(fnSym[3][fnSym[3].length - 2].key, "Up")
            T.equal(unitsLeftOf(fnSym[4], "Left"), 11.5)
            T.equal(Math.abs(rowSum(fnSym[3]) - 15.5) < 0.01, true)
        })

        T.test("mainRows exposes ISO LSGT only when its base char is absent from ANSI levels 1-2", function () {
            // US: LSGT has < which is already on AB08 shift -> stays ANSI (Shift 2.5).
            var usFacts = {
                AB08: [{ text: "," }, { text: "<" }],
                AB09: [{ text: "." }, { text: ">" }],
                LSGT: [{ text: "<" }, { text: ">" }]
            }
            T.equal(Layout.hasDistinctIsoKey(usFacts), false)
            T.equal(Layout.mainRows(usFacts)[3][0].w, 2.5)

            // Italian: AB08 is ,/; and AB09 is ./:, so LSGT (< / >) is distinct -> Shift 1.5 + LSGT 1.0.
            var itFacts = {
                AB08: [{ text: "," }, { text: ";" }],
                AB09: [{ text: "." }, { text: ":" }],
                LSGT: [{ text: "<" }, { text: ">" }]
            }
            T.equal(Layout.hasDistinctIsoKey(itFacts), true)
            var itRows = Layout.mainRows(itFacts)
            T.equal(itRows[3][0].w, 1.5)
            T.equal(itRows[3][1].xkb, "LSGT")
            T.equal(unitsLeftOf(itRows[3], "Up"), 12.5)
            T.equal(Math.abs(rowSum(itRows[3]) - 15.5) < 0.01, true)
        })

        T.test("charUnderModifiers reflects AltGr levels 3-4 with Caps XOR Shift and empty missing levels", function () {
            var e = { chr: "e", chrShift: "E", chrAlt: "€", chrAltShift: "¢" }
            T.equal(Layout.charUnderModifiers(e, false, false, false), "e")
            T.equal(Layout.charUnderModifiers(e, false, false, true), "€")
            T.equal(Layout.charUnderModifiers(e, false, true, true), "¢")
            T.equal(Layout.charUnderModifiers(e, true, false, true), "¢")
            T.equal(Layout.charUnderModifiers(e, true, true, true), "€")
            // Missing Shift+AltGr (e.g. NoSymbol on ua AE01) returns "" rather than leaking "!".
            var one = { chr: "1", chrShift: "!", chrAlt: "¹" }
            T.equal(Layout.charUnderModifiers(one, false, false, true), "¹")
            T.equal(Layout.charUnderModifiers(one, false, true, true), "")
            // Missing base AltGr (dead key on level 3) returns "" rather than leaking "6".
            var six = { chr: "6", chrShift: "^", chrAltShift: "¼" }
            T.equal(Layout.charUnderModifiers(six, false, false, true), "")
            T.equal(Layout.charUnderModifiers(six, false, true, true), "¼")
            // RALT gate: level-3 display activates only when RALT is ISO_Level3_Shift.
            T.equal(Layout.raltSelectsLevel3({ RALT: [{ none: "ISO_Level3_Shift" }] }), true)
            T.equal(Layout.raltSelectsLevel3({ RALT: [{ none: "Alt_R" }] }), false)
            T.equal(Layout.raltSelectsLevel3(null), false)
        })

        // ---- the Super cap's mark is a setting ----
        //
        // The pure arm choice Keyboard.qml draws by: the word is the default
        // and the landing place for everything undrawable — an unknown
        // setting string, and the Omarchy glyph when its private font is
        // absent. Rendering shape and proportion of the three drawn marks is
        // invisible to this suite; what is pinned here is that every
        // answer names an arm that draws something.

        T.test("the Super cap draws the word by default and on anything unknown", function () {
            T.equal(Layout.superMarkArm("word", true), "word")
            T.equal(Layout.superMarkArm("word", false), "word")
            // The store rejects these values; the QML still treats one as
            // the word so nothing can ever draw a blank cap.
            T.equal(Layout.superMarkArm("tux", true), "word")
            T.equal(Layout.superMarkArm("Super", true), "word")
            T.equal(Layout.superMarkArm("", false), "word")
            T.equal(Layout.superMarkArm(undefined, true), "word")
            T.equal(Layout.superMarkArm(7, true), "word")
        })

        T.test("the Omarchy arm answers on the font gate alone", function () {
            T.equal(Layout.superMarkArm("omarchy", true), "omarchy")
            // The packaged TTF absent: the word, never a blank cap —
            // the gate stays attached to this arm and to no other.
            T.equal(Layout.superMarkArm("omarchy", false), "word")
        })

        T.test("the three drawn marks draw whatever the font answers", function () {
            // The inline vectors carry no font dependency, so the gate that
            // guards the glyph arm has nothing to say about them.
            var marks = ["windows", "macos", "penguin"]
            for (var i = 0; i < marks.length; i++) {
                T.equal(Layout.superMarkArm(marks[i], true), marks[i])
                T.equal(Layout.superMarkArm(marks[i], false), marks[i])
            }
        })

        T.test("declaredPositions answers every positioned cap the pages declare", function () {
            // The caps request is built from this list: a degenerate list
            // (e.g. RALT alone from a stale `.k` read on caps renamed to
            // `xkb`) leaves most letter caps unrequested — the helper
            // honestly answers only what it was asked, and the built-in
            // tables would draw a us/ua frankenstein while the label
            // said the layout was fine.
            var positions = Layout.declaredPositions()
            T.equal(positions.indexOf("AD01") >= 0, true)
            T.equal(positions.indexOf("AC10") >= 0, true)
            T.equal(positions.indexOf("AB04") >= 0, true)
            T.equal(positions.indexOf("TLDE") >= 0, true)
            T.equal(positions.indexOf("BKSL") >= 0, true)
            T.equal(positions.indexOf("RALT") >= 0, true)
            for (var i = 0; i < Layout.reservedPositions.length; i++)
                T.equal(positions.indexOf(Layout.reservedPositions[i]) >= 0, true)
            // No duplicates: the helper answers each position once, and a
            // repeated name would silently double a record.
            var seen = {}
            for (var p = 0; p < positions.length; p++) {
                T.equal(seen[positions[p]] || false, false)
                seen[positions[p]] = true
            }
            // Two letter-and-number boards' worth of positions plus the
            // symbol page's, RALT and the reserved block — a degenerate list
            // of one or two cannot pass.
            T.equal(positions.length >= 40, true)
        })

        // ---- field contracts — a renamed field must never miss a reader ----
        //
        // A builder field rename that misses a QML-side reader leaves
        // the reader silently `undefined`, with the built-in tables
        // drawing instead of a warning. These pins walk the SHIPPED
        // declarations and the resolver's construction paths, so a rename
        // in a builder breaks THIS suite instead of the panel.

        T.test("every declared cap carries exactly the fields the panel reads", function () {
            var pages = [Layout.rows, Layout.symbolRows("ABC"),
                         Layout.symbolFunctionRows("ABC")]
            var declared = ["chr", "chrShift", "xkb", "label", "key", "w",
                            "glyph", "shiftGlyph"]
            // The fields applyLanguage attaches at its named paths. A
            // declaration carrying one is a stale hand-attach: the
            // construction site owns them (and the construction-path pin
            // below owns their shapes).
            var constructed = ["exact", "baseLvl", "slvl", "xkbShift",
                               "level3", "shiftLevel3", "dual", "unavailable",
                               "chrAlt", "chrAltShift"]
            var checked = 0
            for (var p = 0; p < pages.length; p++) {
                for (var r = 0; r < pages[p].length; r++) {
                    var sum = 0
                    for (var c = 0; c < pages[p][r].length; c++) {
                        var cap = pages[p][r][c]
                        var at = p + "/" + r + "/" + c
                        checked += 1
                        var keys = Object.keys(cap)
                        for (var k = 0; k < keys.length; k++) {
                            if (declared.indexOf(keys[k]) < 0)
                                T.fail("cap " + at + " carries undeclared field " + keys[k])
                            if (constructed.indexOf(keys[k]) >= 0)
                                T.fail("cap " + at + " pre-carries constructed field " + keys[k])
                        }
                        // Exactly one identity: a position (xkb), a
                        // special key (key), or an exact character
                        // (glyph). No cap is none of the three — the
                        // delegate would have nothing to draw or press —
                        // and none is two, which would make the identity
                        // ambiguous.
                        var identities = (cap.xkb !== undefined ? 1 : 0)
                            + (cap.key !== undefined ? 1 : 0)
                            + (cap.glyph !== undefined ? 1 : 0)
                        if (identities !== 1)
                            T.fail("cap " + at + " carries " + identities
                                + " identities (xkb/key/glyph), expected exactly 1")
                        // Positioned caps always name their evdev
                        // position — the exact read whose silent miss
                        // degraded the ticket-39 caps request.
                        if (cap.xkb !== undefined) {
                            if (!/^[A-Z][A-Z0-9]{3}$/.test(String(cap.xkb)))
                                T.fail("cap " + at + " xkb " + cap.xkb + " is not an evdev position")
                            // A positioned typed cap names its character
                            // and (unless it draws a fixed label — the
                            // Space cap) its shifted character.
                            if (cap.key === undefined) {
                                if (typeof cap.chr !== "string" || cap.chr.length !== 1)
                                    T.fail("cap " + at + " chr is not one character: " + cap.chr)
                                if (cap.label === undefined
                                        && (typeof cap.chrShift !== "string"
                                            || cap.chrShift.length !== 1))
                                    T.fail("cap " + at + " chrShift is not one character: " + cap.chrShift)
                            }
                        }
                        // A key cap draws its label: without one the
                        // delegate falls through to the character rule
                        // and draws nothing.
                        if (cap.key !== undefined
                                && (typeof cap.label !== "string" || cap.label.length === 0))
                            T.fail("cap " + at + " is a key cap without a label")
                        // Glyph caps name characters; they carry no
                        // built-in chr — resolution attaches it.
                        if (cap.glyph !== undefined) {
                            if (typeof cap.glyph !== "string" || cap.glyph.length !== 1)
                                T.fail("cap " + at + " glyph is not one character: " + cap.glyph)
                            if (cap.shiftGlyph !== undefined
                                    && (typeof cap.shiftGlyph !== "string"
                                        || cap.shiftGlyph.length !== 1))
                                T.fail("cap " + at + " shiftGlyph is not one character: " + cap.shiftGlyph)
                            if (cap.chr !== undefined || cap.chrShift !== undefined)
                                T.fail("cap " + at + " is a glyph cap carrying built-in chr/chrShift")
                        }
                        if (cap.w !== undefined
                                && (typeof cap.w !== "number" || cap.w <= 0
                                    || (cap.w * 2) % 1 !== 0))
                            T.fail("cap " + at + " width " + cap.w + " is off the half-unit lattice")
                        // The shipped board declares no spacer: every cap
                        // draws. A declared spacer must arrive as a
                        // deliberate edit here, not silently.
                        if (Layout.isSpacer(cap))
                            T.fail("cap " + at + " is a declared spacer; the shipped board has none")
                        sum += cap.w || 1
                    }
                    // The shared pitch: every row of every page fills the
                    // card exactly (Keyboard.qml reports the same sum per
                    // rebuild; here it is a contract the tables must keep).
                    if (Math.abs(sum - 15.5) > 0.01)
                        T.fail("row " + p + "/" + r + " widths sum to " + sum + ", expected 15.5")
                }
            }
            // The walk saw the real board, not empty arrays.
            T.equal(checked > 150, true)
        })

        T.test("the resolver attaches only its named fields, shaped as the delegate reads them", function () {
            var declared = ["chr", "chrShift", "xkb", "label", "key", "w",
                            "glyph", "shiftGlyph"]
            var constructed = ["exact", "baseLvl", "slvl", "xkbShift",
                               "level3", "shiftLevel3", "dual", "unavailable",
                               "chrAlt", "chrAltShift"]
            var facts = usDigitRowFacts()
            // The main page resolves against no facts (built-ins kept, no
            // miss flood — that window is pinned separately); the symbol
            // page against facts that answer every glyph.
            var pages = [
                { source: Layout.rows, facts: null },
                { source: Layout.symbolRows("ABC"), facts: facts }
            ]
            var checked = 0
            for (var p = 0; p < pages.length; p++) {
                var resolved = Layout.applyLanguage(pages[p].source, "us",
                    pages[p].facts)
                for (var r = 0; r < resolved.length; r++) {
                    for (var c = 0; c < resolved[r].length; c++) {
                        var cap = resolved[r][c]
                        var at = p + "/" + r + "/" + c
                        checked += 1
                        var keys = Object.keys(cap)
                        for (var k = 0; k < keys.length; k++) {
                            if (declared.indexOf(keys[k]) < 0
                                    && constructed.indexOf(keys[k]) < 0)
                                T.fail("resolved cap " + at + " carries unknown field " + keys[k])
                        }
                        // The declaration survives resolution: the delegate
                        // still finds the key, label and width the table
                        // gave it. xkb is the one declared field resolution
                        // may legitimately change — a glyph cap GAINS the
                        // position its character resolved to.
                        var source = pages[p].source[r][c]
                        if (cap.key !== source.key || cap.glyph !== source.glyph
                                || cap.label !== source.label || cap.w !== source.w)
                            T.fail("resolved cap " + at + " lost its declared identity")
                        if (source.xkb !== undefined && cap.xkb !== source.xkb)
                            T.fail("resolved cap " + at + " lost its declared position")
                        // Every glyph cap went down the exact-chord path:
                        // these are the fields typeCap's press reads.
                        if (source.glyph !== undefined) {
                            if (cap.exact !== true)
                                T.fail("glyph cap " + at + " did not come out exact")
                            if (typeof cap.baseLvl !== "number" || cap.baseLvl < 1)
                                T.fail("glyph cap " + at + " baseLvl " + cap.baseLvl + " is not a level")
                            if (typeof cap.level3 !== "boolean")
                                T.fail("glyph cap " + at + " level3 " + cap.level3 + " is not a boolean")
                            if (typeof cap.chr !== "string" || cap.chr !== source.glyph)
                                T.fail("glyph cap " + at + " chr " + cap.chr + " is not its glyph")
                            if (!/^[A-Z][A-Z0-9]{3}$/.test(String(cap.xkb)))
                                T.fail("glyph cap " + at + " xkb " + cap.xkb + " is not an evdev position")
                            if (source.shiftGlyph !== undefined) {
                                if (cap.dual !== true)
                                    T.fail("dual cap " + at + " did not come out dual")
                                if (!/^[A-Z][A-Z0-9]{3}$/.test(String(cap.xkbShift)))
                                    T.fail("dual cap " + at + " xkbShift " + cap.xkbShift + " is not an evdev position")
                                if (typeof cap.slvl !== "number" || cap.slvl < 1)
                                    T.fail("dual cap " + at + " slvl " + cap.slvl + " is not a level")
                                if (typeof cap.shiftLevel3 !== "boolean")
                                    T.fail("dual cap " + at + " shiftLevel3 " + cap.shiftLevel3 + " is not a boolean")
                                if (cap.chrShift !== source.shiftGlyph)
                                    T.fail("dual cap " + at + " chrShift " + cap.chrShift + " is not its shiftGlyph")
                            } else if (cap.xkbShift !== undefined || cap.slvl !== undefined
                                    || cap.shiftLevel3 !== undefined || cap.dual !== undefined) {
                                T.fail("single glyph cap " + at + " carries a Shift-half field")
                            }
                        }
                        // These facts answer everything: nothing came out
                        // unavailable, so the unavailable shape is pinned
                        // separately below.
                        if (cap.unavailable !== undefined)
                            T.fail("cap " + at + " came out unavailable against answering facts")
                    }
                }
            }
            T.equal(checked > 100, true)
            // The unavailable shape: the whole cap is refused — the glyph
            // it names, the character, the flag, and nothing else.
            var gone = Layout.applyLanguage(
                [[{ glyph: "\u2603" }]], "us", facts)[0][0]
            T.deepEqual(Object.keys(gone).sort(), ["chr", "glyph", "unavailable"])
            T.equal(gone.unavailable, true)
            T.equal(gone.chr, "\u2603")
        })

        T.test("dead keys resolve to diacritic legends across de/fr/es/pl/us(altgr-intl) and compose cleanly", function () {
            // de AE12: dead_acute / dead_grave (must NOT retain US =/+)
            var misses = []
            var deOv = Layout.capOverlay({ xkb: "AE12", chr: "=", chrShift: "+" },
                [{ none: "dead_acute" }, { none: "dead_grave" }, { none: "dead_cedilla" }], misses)
            T.equal(misses.length, 0)
            T.equal(deOv.chr, "\u00b4")
            T.equal(deOv.chrShift, "`")
            T.equal(deOv.chrAlt, "\u00b8")
            T.equal(deOv.deadBaseSym, "dead_acute")
            T.equal(deOv.deadShiftSym, "dead_grave")
            T.equal(deOv.deadAltSym, "dead_cedilla")
            T.equal(Layout.deadKeyUnderModifiers(deOv, false, false, false), "dead_acute")
            T.equal(Layout.deadKeyUnderModifiers(deOv, false, true, false), "dead_grave")
            T.equal(Layout.deadKeyUnderModifiers(deOv, false, false, true), "dead_cedilla")

            // fr AD11: dead_circumflex / dead_diaeresis (must NOT retain US [/{)
            var frOv = Layout.capOverlay({ xkb: "AD11", chr: "[", chrShift: "{" },
                [{ none: "dead_circumflex" }, { none: "dead_diaeresis" }], misses)
            T.equal(misses.length, 0)
            T.equal(frOv.chr, "^")
            T.equal(frOv.chrShift, "\u00a8")
            T.equal(frOv.deadBaseSym, "dead_circumflex")
            T.equal(frOv.deadShiftSym, "dead_diaeresis")

            // es AC11: dead_acute / dead_diaeresis (must NOT retain US '/")
            var esOv = Layout.capOverlay({ xkb: "AC11", chr: "'", chrShift: "\"" },
                [{ none: "dead_acute" }, { none: "dead_diaeresis" }, { text: "{" }], misses)
            T.equal(misses.length, 0)
            T.equal(esOv.chr, "\u00b4")
            T.equal(esOv.chrShift, "\u00a8")
            T.equal(esOv.chrAlt, "{")
            T.equal(Layout.deadKeyUnderModifiers(esOv, false, false, true), "")

            // us(altgr-intl) AC11: printable '/" at L1-2, dead acute/diaeresis at L3-4
            var intlOv = Layout.capOverlay({ xkb: "AC11", chr: "'", chrShift: "\"" },
                [{ text: "'" }, { text: "\"" }, { none: "dead_acute" }, { none: "dead_diaeresis" }], misses)
            T.equal(misses.length, 0)
            T.equal(intlOv.chr, "'")
            T.equal(intlOv.chrShift, "\"")
            T.equal(intlOv.chrAlt, "\u00b4")
            T.equal(intlOv.chrAltShift, "\u00a8")
            T.equal(Layout.charUnderModifiers(intlOv, false, false, true), "\u00b4")
            T.equal(Layout.deadKeyUnderModifiers(intlOv, false, false, true), "dead_acute")
            T.equal(Layout.deadKeyUnderModifiers(intlOv, false, true, true), "dead_diaeresis")

            // NFC composition for local search input
            T.equal(Layout.composeDeadKey("dead_acute", "e"), "\u00e9")
            T.equal(Layout.composeDeadKey("dead_diaeresis", "u"), "\u00fc")
            T.equal(Layout.composeDeadKey("dead_tilde", "n"), "\u00f1")
            T.equal(Layout.composeDeadKey("dead_ogonek", "a"), "\u0105")
            T.equal(Layout.composeDeadKey("dead_circumflex", "E"), "\u00ca")
            T.equal(Layout.composeDeadKey("dead_acute", " "), "\u00b4")
            T.equal(Layout.composeDeadKey("dead_acute", "\u00b4"), "\u00b4")
            T.equal(Layout.composeDeadKey("dead_acute", "b"), "\u00b4b")
            // Non-canonical stroke composition (pl / us(altgr-intl)).
            T.equal(Layout.composeDeadKey("dead_stroke", "l"), "\u0142")
            T.equal(Layout.composeDeadKey("dead_stroke", "L"), "\u0141")
            T.equal(Layout.composeDeadKey("dead_stroke", "o"), "\u00f8")

            // fr(us-alt) AE06: dead_circumflex on L1 and literal ^ on L2 must NOT be a letter key.
            var frAlt = Layout.capOverlay({ xkb: "AE06", chr: "6", chrShift: "^" },
                [{ none: "dead_circumflex" }, { text: "^" }], misses)
            T.equal(Layout.isLetterKey(frAlt), false)

            // gb(mac_intl) LSGT: dead_grave on L1 must still show the ISO cap.
            T.equal(Layout.hasDistinctIsoKey({
                LSGT: [{ none: "dead_grave" }, { none: "dead_tilde" }],
                TLDE: [{ text: "`" }, { text: "~" }]
            }), true)
        })

        Qt.exit(T.report("keyboard layout"))
    }
}
