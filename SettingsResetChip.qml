import QtQuick
import qs.Commons
import "InputProfile.js" as InputProfile
import "UiStrings.js" as UiStrings

// Per-override reset: a borderless muted glyph, accent under the pointer,
// shown only while resetting would change something (Config.resetOffered,
// through settings.resetOffered). Pure chrome over the settings interface —
// the click calls clearOverride and nothing else; no persistence policy
// lives here.
Item {
    id: resetChip

    // The chrome tokens (the popover's live Omarchy theme), the settings
    // interface (resetOffered, clearOverride, healthy) and the surfaces'
    // input affordances.
    property var tokens
    property SettingsFacade settings: null
    property SettingsSurfaces surfaces: null
    property string overrideName: ""
    // False while the row it belongs to is inert (a setting that cannot
    // apply right now): the glyph stays where it is and takes no clicks.
    property bool active: true
    // Excluded on the dwellEnabled row so a click-free user cannot accidentally
    // clear dwellEnabled and lock themselves out (decisions §128).
    property bool allowDwell: true
    // Raised after the clear ran, so a host row can reconcile its own draft
    // with the now-restored effective value.
    signal resetClicked()

    readonly property bool touchMode: !!(surfaces && surfaces.inputAfford
        && surfaces.inputAfford.minChromeTargetPx > 0)
    width: InputProfile.touchTarget(tokens.space(24),
        touchMode ? tokens.space(34) : 0)
    height: width
    visible: settings.resetOffered(resetChip.overrideName)

    // The Material "restore" icon from the Nerd Font set Omarchy itself
    // depends on (ttf-jetbrains-mono-nerd-basic): the theme face draws it
    // when it carries it, fontconfig falls back to that font when not. The
    // plain U+21BA is absent from the monospace faces and fell back to an
    // unrelated hook.
    Text {
        anchors.centerIn: parent
        text: String.fromCodePoint(0xF0450)
        color: resetChipArea.pressed || resetChipArea.containsMouse
            ? tokens.accent : tokens.muted
        font.family: tokens.fontFamily
        font.pixelSize: Math.round(tokens.fontBody * 1.25)
    }

    MouseArea {
        id: resetChipArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        Accessible.role: Accessible.Button
        Accessible.name: UiStrings.tr("access.resetSetting", settings.uiLang)
        enabled: settings.healthy && resetChip.active
        onPressed: resetDwell.latch()
        onClicked: {
            settings.clearOverride(resetChip.overrideName)
            resetChip.resetClicked()
        }
    }
    DwellTrigger {
        id: resetDwell
        active: resetChip.allowDwell && !!(surfaces && surfaces.dwellActive)
        hovered: resetChipArea.containsMouse
        canTrigger: resetChipArea.enabled && !resetChipArea.pressed
        delayMs: surfaces ? surfaces.dwellDelayMs : 800
        accentColor: tokens.accent
        onTriggered: {
            settings.clearOverride(resetChip.overrideName)
            resetChip.resetClicked()
        }
    }
    HoverTooltip {
        text: UiStrings.tr("access.resetSetting", settings.uiLang)
        // Text chrome: hidden under touch (tooltipTextChrome enforced).
        hovered: surfaces && surfaces.inputAfford
            ? resetChipArea.containsMouse
                && surfaces.inputAfford.tooltipHoverShows
            : resetChipArea.containsMouse
    }
}
