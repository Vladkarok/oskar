import QtQuick
import QtTest
import qs.Commons
import qs.Commons as Commons
import "../.."
import "../../Config.js" as Config

// The colours Theme.qml really hands the keyboard and the cards, judged by
// WCAG contrast over whole palettes. tests/config.qml covers the helpers one
// by one; here they are composed the way the facade composes them, with the
// shell's shipped fill weights. The stubs' Color and Style are repainted for
// each row; `Commons.Color`, because QtQuick has a `Color` of its own.
// Run: qmltestrunner -import tests/quick/stubs \
//        -import tests/quick/theme-contrast-stubs -input tests/quick/theme-contrast.qml
TestCase {
    id: suite
    name: "ThemeContrast"

    // WCAG AA for text, and the large-text floor a held key is kept to: a
    // press is a momentary fill that Theme.qml only promises stays legible.
    readonly property real text: 4.5
    readonly property real pressed: 3.0

    Component { id: themeComponent; Theme {} }

    readonly property var tokyoNight: ["#1a1b26", "#a9b1d6", "#7aa2f7"]
    readonly property var warmPaper: ["#f2efe9", "#2c2a26", "#3b6ea5"]
    readonly property var blackRed: ({ panelBackground: "#000000",
        textColor: "#ffffff", accentColor: "#ff0000" })
    readonly property var whiteRed: ({ panelBackground: "#ffffff",
        textColor: "#000000", accentColor: "#ff0000" })

    // theme: [background, foreground, accent]; custom: the user's overrides,
    // in force with following off.
    function palettes() {
        return [
            { tag: "tokyo night", theme: tokyoNight },
            { tag: "warm paper", theme: warmPaper },
            { tag: "high contrast dark", theme: ["#000000", "#ffffff", "#ffff00"] },
            { tag: "high contrast light", theme: ["#ffffff", "#000000", "#0000ff"] },
            { tag: "black, red accent", theme: ["#000000", "#ffffff", "#ff0000"] },
            { tag: "white, red accent", theme: ["#ffffff", "#000000", "#ff0000"] },
            { tag: "black, accent is the panel", theme: ["#000000", "#ffffff", "#000000"] },
            { tag: "white, accent is the panel", theme: ["#ffffff", "#000000", "#ffffff"] },
            { tag: "black, mid-grey accent", theme: ["#000000", "#ffffff", "#777777"] },
            { tag: "custom black and red on dark", theme: tokyoNight, custom: blackRed },
            { tag: "custom white and red on dark", theme: tokyoNight, custom: whiteRed },
            { tag: "custom white and red on light", theme: warmPaper, custom: whiteRed },
            { tag: "custom black keys on light", theme: warmPaper,
                custom: withKeys(blackRed, "#000000"), ownKeys: true },
            { tag: "custom white keys on dark", theme: tokyoNight,
                custom: withKeys(whiteRed, "#ffffff"), ownKeys: true },
            { tag: "custom translucent red accent", theme: tokyoNight,
                custom: { panelBackground: "#000000", textColor: "#ffffff",
                    accentColor: "#80ff0000" } },
            { tag: "custom black and red on light", theme: warmPaper,
                custom: blackRed }
        ]
    }

    function withKeys(custom, fill) {
        return { panelBackground: custom.panelBackground, textColor: custom.textColor,
            accentColor: custom.accentColor, keyBackground: fill,
            controlKeyBackground: fill }
    }

    function themeFor(row) {
        Commons.Color.background = row.theme[0]
        Commons.Color.foreground = row.theme[1]
        Commons.Color.accent = row.theme[2]
        return createTemporaryObject(themeComponent, suite,
            { overrides: row.custom || {}, follow: !row.custom })
    }

    function init() {
        Style.hoverFillAlpha = 0.08
        Style.pressedFillAlpha = 0.22
    }

    function atLeast(ink, fill, floor, what) {
        var ratio = Config.contrastRatio(ink, fill)
        verify(ratio >= floor, what + ": " + ratio.toFixed(2) + ":1, needs "
            + floor + " (" + ink + " on " + fill + ")")
    }

    function painted(base, overlay) {
        var c = Config.compositeOnto(base, overlay)
        return Qt.rgba(c.r, c.g, c.b, 1)
    }

    function hexOf(color) { return Config.toHex(color).toLowerCase() }

    // A row that silently kept the previous palette would pass everything.
    function test_the_palette_is_the_rows_own_data() { return palettes() }
    function test_the_palette_is_the_rows_own(row) {
        var t = themeFor(row)
        var custom = row.custom || {}
        compare(hexOf(t.panelBackground), custom.panelBackground || row.theme[0])
        compare(hexOf(t.keyForeground), custom.textColor || row.theme[1])
        compare(hexOf(t.accent), custom.accentColor || row.theme[2])
    }

    function test_glyphs_on_typing_keys_data() { return palettes() }
    function test_glyphs_on_typing_keys(row) {
        var t = themeFor(row)
        atLeast(t.keyForeground, t.typingKeyFill, text, "rest")
        atLeast(t.keyForeground, t.keyHoverFill, text, "hover")
        atLeast(t.keyForeground, t.keyActiveFill, pressed, "press")
    }

    function test_glyphs_on_control_keys_data() { return palettes() }
    function test_glyphs_on_control_keys(row) {
        var t = themeFor(row)
        atLeast(t.keyForeground, t.controlKeyFill, text, "rest")
        atLeast(t.keyForeground, t.controlKeyHoverFill, text, "hover")
        atLeast(t.keyForeground, t.controlKeyActiveFill, pressed, "press")
    }

    function test_glyphs_on_landmark_keys_data() { return palettes() }
    function test_glyphs_on_landmark_keys(row) {
        var t = themeFor(row)
        atLeast(t.keyForeground, t.landmarkKeyFill, text, "rest")
        atLeast(t.keyForeground, t.landmarkKeyHoverFill, text, "hover")
        atLeast(t.keyForeground, t.landmarkKeyActiveFill, pressed, "press")
    }

    // The shifted symbol of a stacked cap, drawn on typing keys only.
    function test_secondary_legends_data() { return palettes() }
    function test_secondary_legends(row) {
        var t = themeFor(row)
        atLeast(t.secondaryKeyInk, t.typingKeyFill, text, "rest")
        atLeast(t.secondaryKeyInk, t.keyHoverFill, text, "hover")
        atLeast(t.secondaryKeyInk, t.keyActiveFill, pressed, "press")
    }

    function test_dead_key_legends_data() { return palettes() }
    function test_dead_key_legends(row) {
        var t = themeFor(row)
        // The accent where it reads on all three, else the glyphs' own ink.
        var accent = painted(t.typingKeyFill, t.accent)
        var reads = [t.typingKeyFill, t.keyHoverFill, t.popupsBackground]
            .every(function (fill) { return Config.contrastRatio(accent, fill) >= text })
        compare(hexOf(t.deadKeyInk), hexOf(reads ? accent : t.keyForeground))
        atLeast(t.deadKeyInk, t.popupsBackground, text, "hold strip")
        atLeast(t.deadKeyInk, t.typingKeyFill, text, "rest")
        atLeast(t.deadKeyInk, t.keyHoverFill, text, "hover")
    }

    function test_custom_mid_grey_panel_keeps_typing_keys_readable_data() {
        return [
            { tag: "hover 0.08", hover: 0.08 },
            { tag: "hover 0.16", hover: 0.16 }
        ]
    }
    function test_custom_mid_grey_panel_keeps_typing_keys_readable(data) {
        Style.hoverFillAlpha = data.hover
        var t = themeFor({
            theme: warmPaper,
            custom: { panelBackground: "#404040", textColor: "#cccccc",
                accentColor: "#7aa2f7" }
        })
        atLeast(t.keyForeground, t.typingKeyFill, text, "rest")
        atLeast(t.keyForeground, t.keyHoverFill, text, "hover")
        atLeast(t.keyForeground, t.keyActiveFill, pressed, "press")
        atLeast(t.secondaryKeyInk, t.typingKeyFill, text, "secondary rest")
        atLeast(t.secondaryKeyInk, t.keyHoverFill, text, "secondary hover")
        atLeast(t.deadKeyInk, t.typingKeyFill, text, "dead rest")
        atLeast(t.deadKeyInk, t.keyHoverFill, text, "dead hover")
    }

    function test_low_contrast_custom_panel_never_degrades_below_fromKey() {
        var t = themeFor({
            theme: ["#0a0a0a", "#8c8c8c", "#7aa2f7"],
            custom: { panelBackground: "#414141", textColor: "#8c8c8c",
                accentColor: "#7aa2f7" }
        })
        // Panel (#414141) vs fg (#8c8c8c) is below 4.5:1; typingKeyStep
        // must keep the higher-contrast dark-theme key instead of washing it
        // out toward the grey panel.
        verify(Config.contrastRatio(t.keyForeground, t.typingKeyFill) >= 4.0,
            "low-contrast custom panel degraded typing key contrast to "
            + Config.contrastRatio(t.keyForeground, t.typingKeyFill).toFixed(2))
    }

    function test_locked_key_ink_data() { return palettes() }
    function test_locked_key_ink(row) {
        var t = themeFor(row)
        atLeast(t.lockedInk, painted(t.panelBackground, t.accent), text, "locked")
    }

    function test_card_hints_data() { return palettes() }
    function test_card_hints(row) {
        var t = themeFor(row)
        atLeast(t.cardHintColor, t.cardSurfaceColor, text, "hint")
        atLeast(t.keyForeground, t.cardSurfaceColor, text, "text")
        // A theme's extreme hover weight must not wash the card out.
        Style.hoverFillAlpha = 1
        atLeast(t.cardHintColor, t.cardSurfaceColor, text, "hint, hover weight 1")
    }

    // An edge or status hint, not body text: accentInkOn's own 2.2 floor.
    function test_accent_on_the_panel_data() { return palettes() }
    function test_accent_on_the_panel(row) {
        var t = themeFor(row)
        atLeast(t.safeAccentOnPanel, t.panelBackground, 2.2, "accent")
        var accent = painted(t.panelBackground, t.accent)
        compare(hexOf(t.safeAccentOnPanel),
            hexOf(Config.contrastRatio(accent, t.panelBackground) >= 2.2
                ? accent : t.keyForeground))
    }

    // Derived fills keep the keys apart from the panel and from each other;
    // the user's own key colours are drawn as given.
    function test_key_fills_stand_apart_data() { return palettes() }
    function test_key_fills_stand_apart(row) {
        var t = themeFor(row)
        if (row.ownKeys) {
            compare(hexOf(t.typingKeyFill), row.custom.keyBackground)
            compare(hexOf(t.controlKeyFill), row.custom.controlKeyBackground)
            return
        }
        var light = Config.relativeLuminance(t.panelBackground)
            > Config.relativeLuminance(t.keyForeground)
        atLeast(t.controlKeyFill, t.panelBackground, 1.12, "control on panel")
        atLeast(t.typingKeyFill, t.controlKeyFill, light ? 1.25 : 1.15,
            "typing against control")
    }

    // Judging a translucent fill by its own channels would mean nothing.
    function test_every_judged_colour_is_opaque_data() { return palettes() }
    function test_every_judged_colour_is_opaque(row) {
        var t = themeFor(row)
        var names = ["typingKeyFill", "keyHoverFill", "keyActiveFill",
            "controlKeyFill", "controlKeyHoverFill", "controlKeyActiveFill",
            "landmarkKeyFill", "landmarkKeyHoverFill", "landmarkKeyActiveFill",
            "cardSurfaceColor", "popupsBackground", "secondaryKeyInk",
            "deadKeyInk", "lockedInk", "cardHintColor", "safeAccentOnPanel"]
        for (var i = 0; i < names.length; i++)
            compare(t[names[i]].a, 1, names[i])
    }
}
