// Where the floating card and the emoji page sit: pure Placement.js, no
// compositor. Every trigger the panel has (a resize, an output change, a
// settings reload, a drag's release) feeds the same facts to the same
// decision, so these tests drive the decision itself — the drag guard and
// the re-clamp before a save included.
import QtQml
import "../Placement.js" as Place
import "harness.js" as T

QtObject {
    Component.onCompleted: {
        var output = { w: 1280, h: 800 }

        function cardFacts(extra) {
            var facts = {
                mode: "floating",
                center: { x: 640, y: 400 },
                dragging: false,
                card: { w: 500, h: 200 },
                output: output
            }
            for (var key in extra) facts[key] = extra[key]
            return facts
        }

        // ---- the floating card ----

        T.test("the floating anchor round-trips and clamps to the output", function () {
            // A saved centre restores the top-left from the centre and
            // clamps only enough to keep the whole card on its output.
            T.deepEqual(Place.placeCard(cardFacts({})), { x: 640 - 250, y: 400 - 100 })
            // A centre near the corner clamps without flipping past it.
            T.deepEqual(Place.placeCard(cardFacts({ center: { x: 5, y: 5 } })),
                { x: 0, y: 0 })
            T.deepEqual(Place.placeCard(cardFacts({ center: { x: 1275, y: 795 } })),
                { x: 1280 - 500, y: 800 - 200 })
            // A card wider than its output pins to the origin.
            T.deepEqual(Place.placeCard(cardFacts({ card: { w: 2000, h: 900 } })),
                { x: 0, y: 0 })
        })

        T.test("placing the card is idempotent for unchanged facts", function () {
            var first = Place.placeCard(cardFacts({}))
            T.deepEqual(Place.placeCard(cardFacts({})), first)
            // A grown card re-anchors from the same centre.
            T.deepEqual(Place.placeCard(cardFacts({ card: { w: 700, h: 300 } })),
                { x: 290, y: 250 })
        })

        T.test("a resize mid-drag moves nothing", function () {
            // The held drag owns the placement: whatever resizes the card,
            // the output or the overlay while the hand holds it leaves both
            // surfaces where they are.
            T.equal(Place.placeCard(cardFacts({
                dragging: true, card: { w: 900, h: 400 } })), null)
            T.equal(Place.placeCard(cardFacts({
                dragging: true, output: { w: 1024, h: 600 } })), null)
            T.equal(Place.placePage(pageFacts({
                dragging: true, page: { w: 600, h: 500 } })), null)
            T.equal(Place.placePage(pageFacts({
                dragging: true, overlay: { x: 0, y: 0, w: 1024, h: 600 } })), null)
        })

        T.test("docked, no centre or an unsized output leaves the card alone", function () {
            T.equal(Place.placeCard(cardFacts({ mode: "docked" })), null)
            T.equal(Place.placeCard(cardFacts({ center: null })), null)
            T.equal(Place.placeCard(cardFacts({ output: { w: 0, h: 800 } })), null)
            T.equal(Place.placeCard(cardFacts({ output: { w: 1280, h: 0 } })), null)
        })

        T.test("a release saves the card centre only when it moved", function () {
            var card = { x: 390, y: 300, w: 500, h: 200 }
            T.deepEqual(Place.saveCard({ card: card, saved: { x: 640, y: 400 } }),
                { center: { x: 640, y: 400 }, save: false })
            T.deepEqual(Place.saveCard({ card: card, saved: { x: 600, y: 400 } }),
                { center: { x: 640, y: 400 }, save: true })
            T.deepEqual(Place.saveCard({ card: card, saved: null }),
                { center: { x: 640, y: 400 }, save: true })
        })

        T.test("the card's save keeps an overhanging centre as it lies", function () {
            // Current behaviour, pinned: the card is NOT re-clamped before
            // its centre is saved (the page is); the next placement clamps.
            var overhang = { x: 1000, y: 300, w: 500, h: 200 }
            T.deepEqual(Place.saveCard({ card: overhang, saved: null }).center,
                { x: 1250, y: 400 })
        })

        T.test("a drag released over another output lands under the pointer", function () {
            var screen = { x: 1280, y: 0, w: 1920, h: 1080 }
            var card = { x: 700, y: 300, w: 500, h: 200 }
            T.deepEqual(Place.handOffCard({ x: 2000, y: 500 }, screen, card),
                { x: 2000 - 1280 - 250, y: 300 })
            // Clamped into the new output on both axes.
            T.deepEqual(Place.handOffCard({ x: 1290, y: 500 }, screen,
                { x: 0, y: 1000, w: 500, h: 200 }), { x: 0, y: 1080 - 200 })
            T.deepEqual(Place.handOffCard({ x: 3190, y: 10 }, screen, card),
                { x: 1920 - 500, y: 300 })
        })

        // ---- the emoji page ----

        function pageFacts(extra) {
            var facts = {
                open: true,
                dragging: false,
                dragEnabled: true,
                center: { x: 640, y: 400 },
                page: { w: 400, h: 300 },
                overlay: { x: 0, y: 0, w: 1280, h: 800 },
                computed: { x: 440, y: 130 }
            }
            for (var key in extra) facts[key] = extra[key]
            return facts
        }

        T.test("a remembered page centre restores clamped into the CURRENT area", function () {
            // Deterministic: unchanged facts restore the same top-left.
            var place = Place.placePage(pageFacts({}))
            T.deepEqual(place, { x: 440, y: 250 })
            T.deepEqual(Place.placePage(pageFacts({})), place)
            // A centre remembered on a bigger output clamps to the edge of
            // the smaller current one — never stranded, never flipped past.
            T.deepEqual(Place.placePage(pageFacts({ center: { x: 1200, y: 750 },
                overlay: { x: 0, y: 0, w: 1024, h: 600 } })), { x: 624, y: 300 })
            // A changed page size re-anchors from the same centre.
            T.deepEqual(Place.placePage(pageFacts({ page: { w: 200, h: 150 } })),
                { x: 540, y: 325 })
            // A page larger than the overlay pins to the origin.
            T.deepEqual(Place.placePage(pageFacts({ page: { w: 2000, h: 1200 } })),
                { x: 0, y: 0 })
        })

        T.test("drag off, no centre or a degenerate restore uses the computed place", function () {
            var computed = { x: 440, y: 130 }
            T.deepEqual(Place.placePage(pageFacts({ dragEnabled: false })), computed)
            T.deepEqual(Place.placePage(pageFacts({ center: null })), computed)
            T.deepEqual(Place.placePage(pageFacts({ page: { w: 0, h: 300 } })), computed)
            T.deepEqual(Place.placePage(pageFacts({ overlay: null })), computed)
        })

        T.test("a closed page is not placed", function () {
            T.equal(Place.placePage(pageFacts({ open: false })), null)
        })

        T.test("the page re-clamps before its centre is saved", function () {
            // A geometry change while the pointer stood still mid-drag left
            // the page overhanging: the release pulls it back inside and
            // saves the healed centre, not the off-visible one.
            var bounds = { x: 0, y: 0, w: 1280, h: 800 }
            var result = Place.savePage({
                page: { x: 1000, y: -40, w: 400, h: 300 },
                bounds: bounds, saved: null })
            T.deepEqual(result.topLeft, { x: 880, y: 0 })
            T.deepEqual(result.center, { x: 1080, y: 150 })
            T.equal(result.save, true)
        })

        T.test("a page release that moved nothing writes nothing", function () {
            var bounds = { x: 0, y: 0, w: 1280, h: 800 }
            var result = Place.savePage({
                page: { x: 440, y: 250, w: 400, h: 300 },
                bounds: bounds, saved: { x: 640, y: 400 } })
            T.equal(result.topLeft, null)
            T.deepEqual(result.center, { x: 640, y: 400 })
            T.equal(result.save, false)
            // The same spot against a different remembered centre saves.
            T.equal(Place.savePage({
                page: { x: 440, y: 250, w: 400, h: 300 },
                bounds: bounds, saved: { x: 600, y: 400 } }).save, true)
        })

        T.test("a degenerate bounds skips the re-clamp and still saves", function () {
            var result = Place.savePage({
                page: { x: 1000, y: -40, w: 400, h: 300 },
                bounds: { x: 0, y: 0, w: 0, h: 0 }, saved: null })
            T.equal(result.topLeft, null)
            T.deepEqual(result.center, { x: 1200, y: 110 })
            T.equal(result.save, true)
        })

        // ---- the clamp both surfaces share ----

        T.test("a dragged top-left clamps inside the visible area on every edge", function () {
            var bounds = { x: 0, y: 0, w: 1280, h: 800 }
            var size = { w: 400, h: 300 }
            T.deepEqual(Place.clampedTopLeft({ x: -60, y: 200 }, size, bounds),
                { x: 0, y: 200 })
            T.deepEqual(Place.clampedTopLeft({ x: 1200, y: 900 }, size, bounds),
                { x: 880, y: 500 })
            T.deepEqual(Place.clampedTopLeft({ x: 440, y: 180 }, size, bounds),
                { x: 440, y: 180 })
            T.deepEqual(Place.clampedTopLeft({ x: 300, y: 300 },
                { w: 2000, h: 1200 }, bounds), { x: 0, y: 0 })
            // Degenerate inputs answer null; the caller falls back to the
            // computed placement rather than trusting a guess.
            T.equal(Place.clampedTopLeft(null, size, bounds), null)
            T.equal(Place.clampedTopLeft({ x: 10, y: 10 }, size, null), null)
        })

        Qt.exit(T.report("placement"))
    }
}
