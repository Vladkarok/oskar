// A pure seam: which levels a keymap position offers as a hold column,
// and which caps draw the corner dot. Run with tools/run-tests.sh — no
// compositor, no display. Which caps defer their typing so a hold can open
// the menu is tests/cap-press.qml's; the menu chrome itself (MouseAreas,
// the timer) is QML and is proven in the VM leg. What is pinned here is
// the content contract: no menu content outside the layout's own levels
// 3-4.
import QtQml
import "../CapPress.js" as CapPress
import "../HoldColumn.js" as HoldColumn
import "harness.js" as T

QtObject {
    Component.onCompleted: {
        // ---- the column: what one position offers ----
        //
        // Fixtures carry the shape the helper's caps facts really have
        // (KeyboardSession.parseCapsReply): an array per position, one
        // entry per level, `{ text }` for drawable text and `{ none }`
        // for a level with nothing to draw.

        T.test("a four-level column offers its extra levels three and four", function () {
            // Level 2 (№ here) stays on the cap's own Shift face — see
            // the shift-pair test below.
            var entries = HoldColumn.columnEntries([
                { text: "3" }, { text: "\u2116" }, { text: "\u00a7" }, { text: "\u20b4" }
            ])
            T.equal(entries.length, 2)
            T.deepEqual(entries[0], { level: 3, text: "\u00a7" })
            T.deepEqual(entries[1], { level: 4, text: "\u20b4" })
        })

        T.test("the shift pair is not menu content: level 2 stays on the cap", function () {
            // The ticket's honest expectation decides this: stock
            // `us`/`ua`/`ru` letter columns are two levels deep and their
            // caps "mostly have no menu"; the menu lights up where the
            // installed map actually carries levels 3-4. capOverlay also
            // writes the keymap's level 2 into the cap's own chrShift, so
            // a level-2 entry would be a second route to the character
            // the cap already types under Shift.
            T.equal(HoldColumn.columnEntries([
                { text: "a" }, { text: "A" }
            ]).length, 0)
            var onlyTwo = HoldColumn.columnEntries([
                { text: "3" }, { text: "!" }
            ])
            T.equal(onlyTwo.length, 0)
            // And with 3/4 present, level 2 still does not join them.
            var four = HoldColumn.columnEntries([
                { text: "3" }, { text: "!" }, { text: "\u00a7" }, { text: "\u20b4" }
            ])
            T.equal(four.length, 2)
            T.equal(four[0].level, 3)
            T.equal(four[1].level, 4)
        })

        T.test("levels five to eight are never offered, whatever they carry", function () {
            // The reserved block's own levels: the &123
            // page is the one route to those characters, and a hold on a
            // letter cap must not grow a second one.
            var entries = HoldColumn.columnEntries([
                { text: "3" }, { text: "!" }, { none: "" }, { none: "" },
                { text: "\u00a3" }, { text: "\u20ac" }, { text: "\u00a5" }, { text: "\u00a2" }
            ])
            T.equal(entries.length, 0)
            var mixed = HoldColumn.columnEntries([
                { text: "3" }, { text: "!" }, { text: "\u00a7" }, { none: "" },
                { text: "\u00a3" }, { text: "\u20ac" }, { text: "\u00a5" }, { text: "\u00a2" }
            ])
            T.equal(mixed.length, 1)
            T.deepEqual(mixed[0], { level: 3, text: "\u00a7" })
        })

        T.test("a block-hosted position still offers only its layout levels", function () {
            // The ordinary shape: levels 1-4 keep the layout's
            // own characters and the catalogue rides above. A column on
            // such a position is the layout's, never the catalogue's.
            var entries = HoldColumn.columnEntries([
                { text: "4" }, { text: "\"" }, { text: "\u00a4" }, { text: "\u20ac" },
                { text: "\u00a3" }, { text: "\u00a5" }, { text: "\u00b0" }, { text: "\u00b1" }
            ])
            T.equal(entries.length, 2)
            T.equal(entries[0].text, "\u00a4")
            T.equal(entries[1].text, "\u20ac")
        })

        T.test("empty, none and non-dead keysym levels are skipped", function () {
            var entries = HoldColumn.columnEntries([
                { text: "a" }, { none: "" }, { text: "\u00a7" }, { none: "Multi_key" }
            ])
            T.equal(entries.length, 1)
            T.deepEqual(entries[0], { level: 3, text: "\u00a7" })
            // A text entry that is the empty string is not drawable
            // either — the same rule buildGlyphIndex applies.
            var hollow = HoldColumn.columnEntries([
                { text: "a" }, { text: "" }, { text: "\u00a7" }, { text: "" }
            ])
            T.equal(hollow.length, 1)
            T.deepEqual(hollow[0], { level: 3, text: "\u00a7" })
        })

        T.test("a two-level column — the stock letter key — offers nothing", function () {
            // The owner's stock layouts' letters are two levels deep, so
            // their caps keep press-types and the compositor's repeat:
            // the menu must not appear with the shift pair as content.
            T.equal(HoldColumn.columnEntries([
                { text: "\u0430" }, { text: "\u0410" }
            ]).length, 0)
        })
        T.test("absent, null and short facts offer nothing", function () {
            T.equal(HoldColumn.columnEntries(null).length, 0)
            T.equal(HoldColumn.columnEntries(undefined).length, 0)
            T.equal(HoldColumn.columnEntries([]).length, 0)
            T.equal(HoldColumn.columnEntries([{ text: "q" }]).length, 0)
            // Not an array at all (a facts map miss or a malformed record):
            // no column, never a crash.
            T.equal(HoldColumn.columnEntries({}).length, 0)
        })

        T.test("levels that repeat the shift pair are no column: a plain digit repeats", function () {
            // The shape a plain `us` digit really has: the helper fills the
            // hosted position's empty levels 3-4 from levels 1-2, and the
            // reserved block rides above.
            var digit = [
                { text: "1" }, { text: "!" }, { text: "1" }, { text: "!" },
                { text: "!" }, { text: "1" }, { text: "@" }, { text: "2" }
            ]
            T.deepEqual(HoldColumn.columnEntries(digit), [])
            T.equal(CapPress.defers({ chr: "1", chrShift: "!", xkb: "AE01" }, {
                profile: "mouse", dwellEnabled: false, searchMode: false,
                inputReady: true,
                columnFor: function () { return HoldColumn.columnEntries(digit) }
            }), false)
            // Either level of the pair counts, on either extra level.
            T.deepEqual(HoldColumn.columnEntries([
                { text: "1" }, { text: "!" }, { text: "!" }, { text: "1" }
            ]), [])
        })

        T.test("a repeated level is dropped alone: the layout's own one stays", function () {
            T.deepEqual(HoldColumn.columnEntries([
                { text: "1" }, { text: "!" }, { text: "1" }, { text: "\u00a1" }
            ]), [{ level: 4, text: "\u00a1" }])
        })

        T.test("a dead key and its spacing glyph are two different entries", function () {
            // Same drawn text, different keysym: neither repeats the other.
            T.deepEqual(HoldColumn.columnEntries([
                { text: "\u00b4" }, { text: "`" }, { none: "dead_acute" }, { none: "dead_grave" }
            ]), [
                { level: 3, text: "\u00b4", dead: true, deadSym: "dead_acute" },
                { level: 4, text: "`", dead: true, deadSym: "dead_grave" }
            ])
            T.deepEqual(HoldColumn.columnEntries([
                { none: "dead_acute" }, { none: "dead_grave" }, { text: "\u00b4" }, { none: "dead_grave" }
            ]), [{ level: 3, text: "\u00b4" }])
        })

        T.test("levels three and four repeating each other both stay", function () {
            T.deepEqual(HoldColumn.columnEntries([
                { text: "a" }, { text: "A" }, { text: "\u00a7" }, { text: "\u00a7" }
            ]), [{ level: 3, text: "\u00a7" }, { level: 4, text: "\u00a7" }])
        })

        // ---- the threshold ----

        T.test("the hold threshold sits in the designed window", function () {
            // ~300-350 ms: long enough to read as a deliberate hold,
            // short enough to stay under the compositor's repeat_delay
            // (Hyprland's default is 600 ms; a user's own setting can be
            // lower, and the deferred cap never sends a press line at all,
            // so no repeat can start).
            T.equal(HoldColumn.HOLD_THRESHOLD_MS >= 300, true)
            T.equal(HoldColumn.HOLD_THRESHOLD_MS <= 350, true)
            // Touch uses a longer hold threshold (450 ms) to avoid accidental
            // hold strips during slow finger taps.
            T.equal(HoldColumn.HOLD_THRESHOLD_TOUCH_MS, 450)
            T.equal(HoldColumn.thresholdFor("mouse"), HoldColumn.HOLD_THRESHOLD_MS)
            T.equal(HoldColumn.thresholdFor("touch"), HoldColumn.HOLD_THRESHOLD_TOUCH_MS)
        })

        T.test("the corner-dot marker marks exactly the caps the menu would open for", function () {
            // A very light dot on caps worth holding — never the
            // variants themselves. The marker's fact is
            // the mouse defer's structural twin (CapPress.defers): same exclusions, MINUS the
            // moment gates (search, readiness, availability), so the dot is
            // static keymap information and cannot disagree with the menu.
            var column = [{ level: 3, text: "\u00a7" }]
            var facts = [3].concat(["x", "x", "x", "x", "x", "x", "x"].map(function (c) { return { none: "" } }))
            T.equal(HoldColumn.marksVariant({ xkb: "AE03", chr: "3" }, column), true)
            T.equal(HoldColumn.marksVariant(
                { xkb: "AD01", chr: "\u0439", chrShift: "\u0419" }, column), true)
            // The moment gates do NOT gate the marker (unlike CapPress.defers).
            T.equal(HoldColumn.marksVariant({ xkb: "AE03" }, column), true)
            // Everything the menu would refuse forever, the dot refuses too.
            T.equal(HoldColumn.marksVariant({ xkb: "AE03" }, []), false)
            T.equal(HoldColumn.marksVariant({ key: "BackSpace" }, column), false)
            T.equal(HoldColumn.marksVariant({ label: "" }, column), false)
            T.equal(HoldColumn.marksVariant({ exact: true, xkb: "AE03" }, column), false)
            T.equal(HoldColumn.marksVariant({ baseLvl: 2, xkb: "AE03" }, column), false)
            T.equal(HoldColumn.marksVariant({}, column), false)
            T.equal(HoldColumn.marksVariant(null, column), false)
            // Empty facts = no column at all.
            T.equal(HoldColumn.marksVariant({ xkb: "AD01" },
                HoldColumn.columnEntries(facts)), false)
        })

        T.test("AltGr dead keys surface in hold-column entries with dead metadata", function () {
            var entries = HoldColumn.columnEntries([
                { text: "'" }, { text: "\"" },
                { none: "dead_acute" }, { none: "dead_diaeresis" }
            ])
            T.equal(entries.length, 2)
            T.deepEqual(entries[0], { level: 3, text: "\u00b4", dead: true, deadSym: "dead_acute" })
            T.deepEqual(entries[1], { level: 4, text: "\u00a8", dead: true, deadSym: "dead_diaeresis" })
            T.equal(HoldColumn.marksVariant({ xkb: "AC11", chr: "'", chrShift: "\"" }, entries), true)
        })

        T.test("withBaseEntry prepends the base cap as entry 0 for dwell-opened strips", function () {
            var entries = [{ level: 3, text: "§" }, { level: 4, text: "₴" }]
            var withBase = HoldColumn.withBaseEntry("3", entries, "")
            T.equal(withBase.length, 3)
            T.deepEqual(withBase[0], { level: 1, text: "3", isBase: true })
            T.equal(withBase[1].text, "§")
            // Does not mutate input array.
            T.equal(entries.length, 2)
            // Preserves dead metadata when base itself is a dead key.
            var deadBase = HoldColumn.withBaseEntry("\u00b4", entries, "dead_acute")
            T.deepEqual(deadBase[0], { level: 1, text: "\u00b4", isBase: true, dead: true, deadSym: "dead_acute" })
            // Empty base returns a copy of entries unchanged.
            T.equal(HoldColumn.withBaseEntry("", entries, "").length, 2)
            // Deduplicates when base text already matches an entry (e.g. AltGr latched).
            T.equal(HoldColumn.withBaseEntry("§", entries, "").length, 2)
        })

        Qt.exit(T.report("hold column"))
    }
}
