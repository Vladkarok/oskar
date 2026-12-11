.pragma library

// Settings leftover-centre. Pure rect arithmetic: leftover is the larger
// full-width strip above or below the keyboard band; the popover/editor
// sits at that strip's centre. Leftover input is leftover-only. A card
// taller than leftover is fitted (scroll inside); it must not cover the
// keyboard band.

function validBox(box) {
    return !!(box
        && isFinite(box.x) && isFinite(box.y)
        && isFinite(box.w) && isFinite(box.h)
        && box.w > 0 && box.h > 0)
}

// Usable overlay rectangle excluding the visible Omarchy bar on whichever edge
// it sits ("top" | "bottom" | "left" | "right"). Hidden or zero-size bars keep
// the full output.
function usableOutput(width, height, barPosition, barSize, barHidden) {
    var w = isFinite(width) && width > 0 ? width : 0
    var h = isFinite(height) && height > 0 ? height : 0
    var inset = (!barHidden && isFinite(barSize) && barSize > 0) ? barSize : 0
    var pos = String(barPosition || "top").toLowerCase()
    if (pos === "bottom") return { x: 0, y: 0, w: w, h: Math.max(0, h - inset) }
    if (pos === "left") return { x: Math.min(inset, w), y: 0, w: Math.max(0, w - inset), h: h }
    if (pos === "right") return { x: 0, y: 0, w: Math.max(0, w - inset), h: h }
    return { x: 0, y: Math.min(inset, h), w: w, h: Math.max(0, h - inset) }
}

// Clip a surface rect `{ x, y, w, h }` to `bounds` so input masks never spill
// onto the bar edge or non-positive usable areas.
function clipRect(rect, bounds) {
    if (!validBox(bounds) || !rect || !isFinite(rect.x) || !isFinite(rect.y)
            || !isFinite(rect.w) || !isFinite(rect.h)
            || rect.w <= 0 || rect.h <= 0)
        return { x: 0, y: 0, w: 0, h: 0 }
    var x1 = Math.max(bounds.x, rect.x)
    var y1 = Math.max(bounds.y, rect.y)
    var x2 = Math.min(bounds.x + bounds.w, rect.x + rect.w)
    var y2 = Math.min(bounds.y + bounds.h, rect.y + rect.h)
    if (x2 <= x1 || y2 <= y1) return { x: 0, y: 0, w: 0, h: 0 }
    return { x: x1, y: y1, w: x2 - x1, h: y2 - y1 }
}

// Overlay-local keyboard band. Docked is a bottom strip of the overlay;
// floating uses the card's own rect inside a full-screen keyboard window.
function overlayBand(mode, overlay, card) {
    if (!validBox(overlay) || !card || !isFinite(card.w) || !isFinite(card.h))
        return { x: 0, y: 0, w: 0, h: 0 }
    var w = card.w, h = card.h
    if (mode === "docked")
        return { x: isFinite(card.x) ? card.x : 0, y: overlay.y + overlay.h - h, w: w, h: h }
    return {
        x: isFinite(card.x) ? card.x : 0,
        y: isFinite(card.y) ? card.y : 0,
        w: w, h: h
    }
}

// Cut-out rectangle punched from the armed emoji-search shield so the keyboard
// stays clickable while the rest of the usable output absorbs pointer hover
// and click-to-disarm. Docked spans the full overlay width across the band row
// (card.x is panel-local, so a left-side bar would otherwise leave a strip of
// shield over the rightmost keys); floating punches the card rect exactly.
function shieldHole(mode, overlay, band) {
    if (!validBox(overlay) || !band || !isFinite(band.y) || !isFinite(band.h)
            || band.h <= 0)
        return { x: 0, y: 0, w: 0, h: 0 }
    if (mode === "docked")
        return clipRect({ x: overlay.x, y: band.y, w: overlay.w, h: band.h }, overlay)
    return clipRect(band, overlay)
}

// Full-width leftover strip: the larger of the regions above and below
// the band's vertical span. Equal heights prefer above (docked default).
// A band that fills the output falls back to the output itself.
function leftoverRect(output, band) {
    if (!validBox(output)) return { x: 0, y: 0, w: 0, h: 0 }
    if (!band || !isFinite(band.y) || !isFinite(band.h))
        return { x: output.x, y: output.y, w: output.w, h: output.h }
    var outTop = output.y
    var outBottom = output.y + output.h
    var clampedBandTop = Math.max(outTop, Math.min(outBottom, band.y))
    var clampedBandBottom = Math.max(outTop, Math.min(outBottom, band.y + band.h))
    var aboveH = Math.max(0, clampedBandTop - outTop)
    var belowH = Math.max(0, outBottom - clampedBandBottom)
    if (aboveH === 0 && belowH === 0)
        return { x: output.x, y: output.y, w: output.w, h: output.h }
    if (aboveH >= belowH)
        return { x: output.x, y: outTop, w: output.w, h: aboveH }
    return { x: output.x, y: clampedBandBottom, w: output.w, h: belowH }
}

// Cap a surface to leftover (minus gap). Scroll lives inside the card;
// the card itself must not cover the keyboard band.
function fitSizeInLeftover(output, band, size, gap) {
    var leftover = leftoverRect(output, band)
    var g = Number(gap)
    if (!isFinite(g) || g < 0) g = 0
    var maxW = Math.max(0, leftover.w - 2 * g)
    var maxH = Math.max(0, leftover.h - 2 * g)
    var w = size && isFinite(size.w) ? size.w : 0
    var h = size && isFinite(size.h) ? size.h : 0
    if (w > maxW) w = maxW
    if (h > maxH) h = maxH
    return { w: w, h: h }
}

// Budget overlay max height: strictly inside `leftoverH` on normal screens,
// but on ultra-short scaled viewports (e.g. 1024x600@1.5x) where `leftoverH`
// would crush Settings or the Emoji grid below `minContentH`, allow growing
// up to `Math.min(fullOverlayH - 2 * gap, minContentH)` over the band edge.
function overlayMaxHeight(leftoverH, fullOverlayH, minContentH, gap) {
    var g = isFinite(gap) && gap >= 0 ? gap : 0
    var avail = Math.max(0, (isFinite(leftoverH) ? leftoverH : 0) - 2 * g)
    var full = Math.max(0, (isFinite(fullOverlayH) ? fullOverlayH : 0) - 2 * g)
    var floor = isFinite(minContentH) && minContentH > 0 ? minContentH : 0
    if (avail < floor && full > avail)
        return Math.min(full, floor)
    return avail
}

function centreInLeftover(output, band, size) {
    var leftover = leftoverRect(output, band)
    var w = size && isFinite(size.w) ? size.w : 0
    var h = size && isFinite(size.h) ? size.h : 0
    if (!validBox(output) || w <= 0 || h <= 0) return { x: 0, y: 0 }
    var x = leftover.x + (leftover.w - w) / 2
    var minX = leftover.x
    var maxX = leftover.x + leftover.w - w
    if (maxX < minX) x = output.x + Math.max(0, (output.w - w) / 2)
    else x = Math.max(minX, Math.min(x, maxX))

    var y
    if (h <= leftover.h) {
        y = leftover.y + (leftover.h - h) / 2
        y = Math.max(leftover.y, Math.min(y, leftover.y + leftover.h - h))
    } else {
        // Ultra-short viewport fallback: keep the floor-sized overlay inside
        // the usable output rather than spilling off the bottom edge.
        var outMaxY = output.y + output.h - h
        y = outMaxY < output.y ? output.y
            : Math.max(output.y, Math.min(leftover.y, outMaxY))
    }
    return { x: Math.round(x), y: Math.round(y) }
}
