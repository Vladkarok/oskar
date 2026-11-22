.pragma library
.import "SettingsPlacement.js" as SettingsPlacement

// Where the floating card and the emoji page sit. Pure: the panel gathers
// the facts (the rectangles involved, the mode, whether a drag is held,
// the remembered centre) on every trigger and writes back what comes out;
// a null answer means "leave the surface where it is".
//
// Both surfaces remember a CENTRE, never a top-left: the top-left is
// rederived and re-clamped on every application, because the output, the
// preset, the page size or the theme may all have changed since the
// centre was written. An unchanged set of facts restores the exact same
// top-left, and a changed one moves the surface no further than staying
// fully visible demands. A remembered top-left near an edge would restore
// to a different visible spot instead.
//
// A held drag owns its surface's placement. The re-derivations fire from
// paths that can land mid-drag — a watched-config reload changing the
// preset, an output or theme change, the card's own settle handlers — and
// any of them snapping the surface out of the hand would fight the
// pointer. The release records wherever the hand left it, and later
// resizes re-anchor from that.

// Clamp a w×h surface's top-left so it stays fully inside bounds. A
// surface larger than the bounds pins to the origin rather than inverting
// the clamp. Degenerate input answers null: the caller falls back rather
// than trusting a guess.
function clampedTopLeft(point, size, bounds) {
    var w = size && isFinite(size.w) ? size.w : 0
    var h = size && isFinite(size.h) ? size.h : 0
    if (!point || !isFinite(point.x) || !isFinite(point.y)
        || !SettingsPlacement.validBox(bounds) || w <= 0 || h <= 0)
        return null
    var maxX = bounds.x + Math.max(0, bounds.w - w)
    var maxY = bounds.y + Math.max(0, bounds.h - h)
    return {
        x: Math.round(Math.min(Math.max(point.x, bounds.x), maxX)),
        y: Math.round(Math.min(Math.max(point.y, bounds.y), maxY))
    }
}

function centreOf(rect) {
    return { x: rect.x + rect.w / 2, y: rect.y + rect.h / 2 }
}

function samePoint(a, b) {
    return !!(a && b && a.x === b.x && a.y === b.y)
}

// ---- the floating card ----
//
// Stored as the centre local to whatever output the panel is on, not in
// compositor coordinates: the panel follows the pointer's monitor at open,
// so a global position would put it half off a differently-sized second
// screen. The card's clamp is unrounded and keeps the whole card on its
// output (the output's top-left is the surface origin).
//
// facts: { mode, center, dragging, card: {w, h}, output: {w, h} }
// Answers the card's top-left, or null: docked (the docked pin owns x/y),
// nothing remembered yet, a held drag, or an output with no size (an
// unmapped surface has none).
function placeCard(facts) {
    if (facts.mode !== "floating") return null
    if (!facts.center) return null
    if (facts.dragging) return null
    if (facts.output.w <= 0 || facts.output.h <= 0) return null
    var maxX = Math.max(0, facts.output.w - facts.card.w)
    var maxY = Math.max(0, facts.output.h - facts.card.h)
    return {
        x: Math.min(Math.max(facts.center.x - facts.card.w / 2, 0), maxX),
        y: Math.min(Math.max(facts.center.y - facts.card.h / 2, 0), maxY)
    }
}

// A press on the bar that moved nothing is still a release, and every
// save is a blocking atomic write — so only a centre that actually
// changed is written back. The card is saved where it lies, unclamped.
//
// facts: { card: {x, y, w, h}, saved }  →  { center, save }
function saveCard(facts) {
    var center = centreOf(facts.card)
    return { center: center, save: !samePoint(facts.saved, center) }
}

// A drag can end with the pointer over a different output: the card stops
// at the edge of its own surface (layer-shell gives one output at a
// time), but the pointer keeps going. Ending there drops the card under
// the pointer on that output, clamped onto it; the card's vertical
// position on the old output is kept, clamped.
//
// pointer is global; screen is the new output {x, y, w, h}; card is the
// card's rect on the old output.
function handOffCard(pointer, screen, card) {
    return {
        x: Math.min(Math.max(pointer.x - screen.x - card.w / 2, 0),
            Math.max(0, screen.w - card.w)),
        y: Math.min(Math.max(card.y, 0), Math.max(0, screen.h - card.h))
    }
}

// ---- the emoji page ----
//
// With the drag on and a remembered centre, the top-left comes from that
// centre clamped into the CURRENT overlay — the overlay, not the leftover:
// free placement may cover the keyboard band. Anything else — the setting
// off, no centre yet, a degenerate restore — is the computed leftover
// centre.
//
// facts: { open, dragging, dragEnabled, center, page: {w, h},
//          overlay: {x, y, w, h}, computed: {x, y} }
// Answers the page's top-left, or null: the page is closed or held.
function placePage(facts) {
    if (!facts.open) return null
    if (facts.dragging) return null
    var place = null
    var w = facts.page && isFinite(facts.page.w) ? facts.page.w : 0
    var h = facts.page && isFinite(facts.page.h) ? facts.page.h : 0
    var center = facts.center
    if (facts.dragEnabled && center && isFinite(center.x) && isFinite(center.y)
        && w > 0 && h > 0)
        place = clampedTopLeft({ x: center.x - w / 2, y: center.y - h / 2 },
            { w: w, h: h }, facts.overlay)
    return place || facts.computed
}

// Re-clamp BEFORE saving: the drag's axis bounds apply on pointer moves,
// so a geometry change that lands while the pointer stands still mid-drag
// can leave the page overhanging — the release would then remember an
// off-visible centre and leave the page parked there until the next open.
// The write-back heals this release and the saved centre alike. A
// degenerate bounds skips the clamp and still saves: the next open
// re-clamps against whatever the visible area is by then. A release that
// moved nothing writes nothing.
//
// facts: { page: {x, y, w, h}, bounds, saved }
// → { topLeft: the healed top-left, or null when the page already lies
//     inside; center; save }
function savePage(facts) {
    var page = facts.page
    var healed = clampedTopLeft({ x: page.x, y: page.y },
        { w: page.w, h: page.h }, facts.bounds)
    var topLeft = healed && (healed.x !== page.x || healed.y !== page.y)
        ? healed : null
    var lies = topLeft || page
    var center = centreOf({ x: lies.x, y: lies.y, w: page.w, h: page.h })
    return {
        topLeft: topLeft,
        center: center,
        save: !samePoint(facts.saved, center)
    }
}
