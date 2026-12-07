// Host-only micro-benchmark of the panel's pure JavaScript hot paths, run by
// tools/bench/host-bench.sh. Deliberately NOT under tests/, so
// tools/run-tests.sh never picks it up. QML JS has only a millisecond clock
// (Date.now), so each sample batches iterations until it lasts >= 40 ms.
// Prints `BENCH <name> <n> <min> <p50> <p95> <mad>` in microseconds per
// iteration.
import QtQml
import "../../EmojiCatalog.js" as Catalog
import "../../EmojiPage.js" as Page
import "../../KeyboardLayout.js" as Layout
import "../../Config.js" as Config

QtObject {
    id: root
    property int samples: 30
    property var sink: null

    function report(name, perIter) {
        perIter.sort(function (a, b) { return a - b })
        var n = perIter.length
        var q = function (p) { return perIter[Math.round((n - 1) * p)] }
        var p50 = q(0.5)
        var dev = perIter.map(function (v) { return Math.abs(v - p50) })
        dev.sort(function (a, b) { return a - b })
        var mad = dev[Math.floor((n - 1) / 2)]
        console.log("BENCH " + name + " " + n + " " + perIter[0].toFixed(3) + " "
                    + p50.toFixed(3) + " " + q(0.95).toFixed(3) + " " + mad.toFixed(3))
    }

    function measure(name, work) {
        for (var w = 0; w < 3; w++) root.sink = work()
        var batch = 1
        while (true) {
            var t0 = Date.now()
            for (var i = 0; i < batch; i++) root.sink = work()
            if (Date.now() - t0 >= 40 || batch >= 1048576) break
            batch *= 2
        }
        var out = []
        for (var s = 0; s < root.samples; s++) {
            var start = Date.now()
            for (var j = 0; j < batch; j++) root.sink = work()
            out.push((Date.now() - start) * 1000 / batch)
        }
        report(name, out)
    }

    // Facts shaped like the helper's caps reply: every typed cap of the
    // main page plus the reserved block's glyphs on their own positions.
    function capsFacts() {
        var facts = {}
        for (var r = 0; r < Layout.rows.length; r++) {
            for (var c = 0; c < Layout.rows[r].length; c++) {
                var cap = Layout.rows[r][c]
                if (!cap.xkb || !cap.chr) continue
                facts[cap.xkb] = [{ text: cap.chr },
                                  { text: cap.chrShift || cap.chr.toUpperCase() },
                                  { none: "" }, { none: "" }]
            }
        }
        var glyphs = "!@#$%^&*()`-=[]{}\\|;:'\",./_+<>?~£€¥¢°±×≈÷≠¬≤≥∞"
        var reserved = Layout.reservedPositions
        for (var g = 0; g < glyphs.length; g++) {
            var pos = reserved[Math.floor(g / 4) % reserved.length]
            if (!facts[pos]) facts[pos] = [{ none: "" }, { none: "" }, { none: "" }, { none: "" }, { none: "" }, { none: "" }, { none: "" }, { none: "" }]
            facts[pos][4 + (g % 4)] = { text: glyphs.charAt(g) }
        }
        return facts
    }

    Component.onCompleted: {
        var queries = [
            ["en_smile", "smile"], ["en_heart", "heart"], ["ru_ulybka", "улыбка"],
            ["uk_serce", "серце"], ["one_letter", "s"], ["no_hit", "zzzqqx"]
        ]
        // The page's own entry: catalogue search plus the text-glyph shelf.
        for (var i = 0; i < queries.length; i++) {
            (function (label, query) {
                root.measure("emoji_search_" + label, function () {
                    return Page.searchEverything(query, 64)
                })
            })(queries[i][0], queries[i][1])
        }
        root.measure("emoji_catalog_search_smile", function () { return Catalog.search("smile", 192) })
        // What the grid's model binding computes per search letter: the
        // ranked search, families collapsed against the whole catalogue.
        root.measure("emoji_grid_model_smile", function () {
            return Page.visibleEntries(Page.searchEverything("smile", 64),
                Page.allEntries(), 0)
        })

        var facts = capsFacts()
        root.measure("layout_glyph_index", function () { return Layout.buildGlyphIndex(facts) })
        root.measure("layout_apply_main_us", function () { return Layout.applyLanguage(Layout.rows, "us", facts) })
        var symbols = Layout.symbolRows("&123")
        root.measure("layout_apply_symbols_us", function () { return Layout.applyLanguage(symbols, "us", facts) })
        root.measure("layout_symbol_rows", function () { return Layout.symbolRows("&123") })

        // A full config file: every field, plus a couple of unknown keys.
        var text = JSON.stringify({
            mode: "floating", size_preset: "large", sound: true, follow_theme: false,
            emoji_close_after_pick: true, emoji_page_size: "large", emoji_drag: true,
            super_mark: "word", dwell_enabled: true, dwell_delay_ms: 900,
            ui_language: "auto", input_profile: "auto", key_radius: 8, panel_radius: 12,
            key_background: "#303030", panel_background: "#202020", text_color: "#f5f5f5",
            accent_color: "#7aa2f7", border_color: "#5a5a5a", panel_border: true,
            future_a: { x: 1 }, future_b: [1, 2, 3]
        })
        root.measure("config_parse_overrides", function () { return Config.parseOverrides(text) })
        var parsed = Config.parseOverrides(text)
        var defaults = Config.maintainerDefaults()
        root.measure("config_merge", function () { return Config.merge(defaults, parsed.value, null) })
        root.measure("config_serialize", function () { return Config.serializeOverrides(parsed.value) })

        Qt.quit()
    }
}
