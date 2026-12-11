// Leftover-centre placement for the settings overlay.
// Pure SettingsPlacement.js, no compositor. Also pins here, beside the
// placement it must not break: the colour row's
// control block (indicator square included) against the popover's own width
// formula at every size preset, and the committed values the indicator's
// fill displays — the pure layer of the row; the QML itself stays invisible
// to the suites.
import QtQml
import "../SettingsPlacement.js" as Place
import "../Config.js" as Config
import "harness.js" as T

QtObject {
    Component.onCompleted: {
        var output = { x: 0, y: 0, w: 1280, h: 800 }

        T.test("docked leftover is the full-width strip above the band", function () {
            var band = Place.overlayBand("docked", output, { x: 0, y: 0, w: 1280, h: 240 })
            T.deepEqual(band, { x: 0, y: 560, w: 1280, h: 240 })
            T.deepEqual(Place.leftoverRect(output, band), { x: 0, y: 0, w: 1280, h: 560 })
        })

        T.test("non-zero top inset keeps docked and floating overlays below the top bar", function () {
            var insetOutput = Place.usableOutput(1920, 1080, "top", 26, false)
            T.deepEqual(insetOutput, { x: 0, y: 26, w: 1920, h: 1054 })
            T.deepEqual(Place.usableOutput(1920, 1080, "bottom", 26, false),
                { x: 0, y: 0, w: 1920, h: 1054 })
            T.deepEqual(Place.usableOutput(1920, 1080, "left", 28, false),
                { x: 28, y: 0, w: 1892, h: 1080 })
            T.deepEqual(Place.usableOutput(1920, 1080, "right", 28, false),
                { x: 0, y: 0, w: 1892, h: 1080 })
            T.deepEqual(Place.usableOutput(1920, 1080, "top", 26, true),
                { x: 0, y: 0, w: 1920, h: 1080 })

            var dockedBand = Place.overlayBand("docked", insetOutput,
                { x: 0, y: 0, w: 1920, h: 340 })
            T.deepEqual(dockedBand, { x: 0, y: 740, w: 1920, h: 340 })
            var dockedLeftover = Place.leftoverRect(insetOutput, dockedBand)
            T.deepEqual(dockedLeftover, { x: 0, y: 26, w: 1920, h: 714 })
            var pos = Place.centreInLeftover(insetOutput, dockedBand, { w: 500, h: 700 })
            T.equal(pos.y >= 26, true)
            T.equal(pos.y + 700 <= dockedBand.y, true)

            // Floating band above inset clamps cleanly inside usable output.
            var highBand = { x: 0, y: 0, w: 800, h: 10 }
            var clampedLeftover = Place.leftoverRect(insetOutput, highBand)
            T.equal(clampedLeftover.y >= 26, true)
            // Mask clipping trims any rect overlapping the bar edge.
            T.deepEqual(Place.clipRect({ x: 100, y: 0, w: 400, h: 200 }, insetOutput),
                { x: 100, y: 26, w: 400, h: 174 })
            T.deepEqual(Place.clipRect({ x: 100, y: 0, w: 400, h: 20 }, insetOutput),
                { x: 0, y: 0, w: 0, h: 0 })
        })

        T.test("settings sit at leftover centre, not glued to the band", function () {
            var band = { x: 0, y: 560, w: 1280, h: 240 }
            var pos = Place.centreInLeftover(output, band, { w: 400, h: 200 })
            T.deepEqual(pos, { x: 440, y: 180 })
            T.equal(pos.y + 200 < band.y, true)
        })

        T.test("keyboard parked at the top still leaves settings on-screen", function () {
            var band = { x: 0, y: 0, w: 1280, h: 240 }
            T.deepEqual(Place.leftoverRect(output, band), { x: 0, y: 240, w: 1280, h: 560 })
            var pos = Place.centreInLeftover(output, band, { w: 400, h: 200 })
            T.deepEqual(pos, { x: 440, y: 420 })
            T.equal(pos.y >= 240, true)
        })

        T.test("floating leftover uses the larger strip above or below the card", function () {
            var band = Place.overlayBand("floating", output,
                { x: 200, y: 500, w: 800, h: 240 })
            T.deepEqual(band, { x: 200, y: 500, w: 800, h: 240 })
            T.deepEqual(Place.leftoverRect(output, band), { x: 0, y: 0, w: 1280, h: 500 })
        })

        T.test("a band that fills the output falls back to output centre", function () {
            var band = { x: 0, y: 0, w: 1280, h: 800 }
            T.deepEqual(Place.leftoverRect(output, band), output)
            T.deepEqual(Place.centreInLeftover(output, band, { w: 200, h: 100 }),
                { x: 540, y: 350 })
        })

        // ---- the colour row's indicator square ----
        //
        // The widest control block a colour row lays down grew by the
        // committed-colour indicator square. Nothing loads the QML, so the
        // block is restated here from the same pieces SettingsColorRow's
        // Flow draws and the popover's controlProbe measures — indicator
        // 24, four swatches 18, hex 76, confirm 24, Custom, reset 24, on
        // 6-space gaps — and a change to the row or the probe has to be
        // carried here by hand. That duplication is the offscreen suite's
        // standing limit, not new slack.

        // The popover's width formula: 2×10 margins + label column + the
        // widest of the control block and the 150+30 emoji-chooser floor.
        // Controls ride the theme's spacing scale, never the size preset —
        // presets scale keys — so the block is scale-1 arithmetic.
        function naturalPopoverWidth(customWidth, labelColumn) {
            var pieces = [24, 18, 18, 18, 18, 76, 24, customWidth, 24]
            var total = (pieces.length - 1) * 6
            for (var i = 0; i < pieces.length; i++) total += pieces[i]
            return 2 * 10 + labelColumn + Math.max(total, 150 + 30)
        }

        T.test("the control block with the indicator stays the card's width-setter", function () {
            // While the row's block exceeds the emoji chooser's floor, the
            // popover's width is derived FROM the row, so the row fits by
            // construction and any row widening propagates into the card.
            // Pinned so a block falling under the floor is a conscious
            // change, not a silent understatement. Custom's 64 is the
            // recorded width of the word and its padding at the reference
            // font; the label column 220 is deliberately wider than any
            // recorded theme label.
            var block = naturalPopoverWidth(64, 220) - 2 * 10 - 220
            T.equal(block > 150 + 30, true)
        })

        T.test("the row fits the card at every size preset inside leftover", function () {
            var presets = Config.SIZE_PRESET_SCALES
            var tried = 0
            for (var preset in presets) {
                var band = Place.overlayBand("docked", output,
                    { x: 0, y: 0, w: 1280, h: Math.round(240 * presets[preset]) })
                var leftover = Place.leftoverRect(output, band)
                var naturalW = naturalPopoverWidth(64, 220)
                T.equal(naturalW <= leftover.w - 16, true)
                var clamped = { w: naturalW, h: leftover.h - 16 }
                var pos = Place.centreInLeftover(output, band, clamped)
                T.equal(pos.y + clamped.h <= band.y, true)
                tried += 1
            }
            T.equal(tried, 3)
        })

        T.test("the indicator's committed values carry the awkward shapes", function () {
            // A custom colour must commit to a value distinct from
            // every swatch in the shipped palette.
            var swatches = Config.recommendedSwatches(null)
            var custom = Config.commitHexDraft("#e06c75", true)
            T.equal(custom.action, "commit")
            T.equal(swatches.indexOf(custom.value), -1)
            // Very dark and very light values commit: the fills the
            // two-contrast edge exists to keep visible on the card.
            T.equal(Config.commitHexDraft("#0b0b0b", true).action, "commit")
            T.equal(Config.commitHexDraft("#f7f7f7", true).action, "commit")
            // An alpha-carrying commit keeps its alpha through the hex the
            // square and field display — not collapsed to opaque. Parsed
            // back to channels (the plain-QML runtime has no color provider,
            // so the parse is by hand) the committed value round-trips with
            // its alpha byte intact.
            var alpha = Config.commitHexDraft("#80e06c75", true)
            T.equal(alpha.action, "commit")
            T.equal(Config.toHex({ r: 224 / 255, g: 108 / 255, b: 117 / 255,
                a: 128 / 255 }), alpha.value)
        })

        T.test("overlayMaxHeight enforces a usable floor on ultra-short viewports without changing normal screens", function () {
            // Normal desktop (1080p leftover ~700px): untouched leftover budget.
            T.equal(Place.overlayMaxHeight(700, 1046, 220, 6), 688)
            // Ultra-short scaled screen (1024x600@1.5x -> logical 683x400, bar 34,
            // band ~290 -> leftover 76, fullOverlay 366): grows to 220px floor.
            T.equal(Place.overlayMaxHeight(76, 366, 220, 6), 220)
            // Floor itself never exceeds usable fullOverlay minus gaps.
            T.equal(Place.overlayMaxHeight(40, 180, 220, 6), 168)
            // centreInLeftover keeps a floor-sized overlay inside the output.
            var shortOut = { x: 0, y: 34, w: 683, h: 366 }
            var shortBand = { x: 0, y: 110, w: 683, h: 290 }
            var pos = Place.centreInLeftover(shortOut, shortBand, { w: 360, h: 220 })
            T.equal(pos.y >= shortOut.y, true)
            T.equal(pos.y + 220 <= shortOut.y + shortOut.h, true)
        })

        T.test("shieldHole cuts out the keyboard band for docked (including left bar) and floating", function () {
            var leftOut = Place.usableOutput(1920, 1080, "left", 40, false)
            // Docked panel card.x is panel-local (0), while overlay starts at x=40.
            var dockedBand = Place.overlayBand("docked", leftOut,
                { x: 0, y: 0, w: 1880, h: 300 })
            T.deepEqual(Place.shieldHole("docked", leftOut, dockedBand),
                { x: 40, y: 780, w: 1880, h: 300 })
            // Floating cuts out only the floating card itself so exposed wings
            // remain shielded against follow_mouse (and clips to the bar).
            var floatOut = Place.usableOutput(1920, 1080, "top", 34, false)
            var floatBand = Place.overlayBand("floating", floatOut,
                { x: 400, y: 600, w: 800, h: 280 })
            T.deepEqual(Place.shieldHole("floating", floatOut, floatBand),
                { x: 400, y: 600, w: 800, h: 280 })
            var clippedFloat = Place.overlayBand("floating", floatOut,
                { x: 400, y: 10, w: 800, h: 280 })
            T.deepEqual(Place.shieldHole("floating", floatOut, clippedFloat),
                { x: 400, y: 34, w: 800, h: 256 })
            // Bottom and right bars clip docked shieldHole to usableOutput.
            var bottomOut = Place.usableOutput(1920, 1080, "bottom", 34, false)
            var bottomBand = Place.overlayBand("docked", bottomOut,
                { x: 0, y: 0, w: 1920, h: 300 })
            T.deepEqual(Place.shieldHole("docked", bottomOut, bottomBand),
                { x: 0, y: 746, w: 1920, h: 300 })
            var rightOut = Place.usableOutput(1920, 1080, "right", 40, false)
            var rightBand = Place.overlayBand("docked", rightOut,
                { x: 0, y: 0, w: 1880, h: 300 })
            T.deepEqual(Place.shieldHole("docked", rightOut, rightBand),
                { x: 0, y: 780, w: 1880, h: 300 })
        })

        Qt.exit(T.report("settings-placement"))
    }
}
