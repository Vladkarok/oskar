import QtQuick
import "Config.js" as ConfigFile
import "UiStrings.js" as UiStrings

// The settings interface: the one object the settings surfaces read
// values from and send changes to. It holds the maintainer defaults, the
// sparse user overrides, the effective values merged from them, and the
// reset and write rules (Config.js owns each rule; this object only
// applies them to the live map). It never writes a file: a change asks
// for a commit (commitRequested), and the panel publishes the next map,
// re-applies and saves — so the follow-theme hold and the save stay in one
// place on the panel side. Every writer here stands down while the
// configuration is malformed (`healthy`); the panel's save keeps its own
// refusal to write over malformed text. The resolved colours come
// in from the keyboard's Theme facade, which holds the overrides as its
// top precedence tier.
QtObject {
    id: settings

    // ---- facts in ----
    property var defaults: ConfigFile.maintainerDefaults()
    property var overrides: ({})
    // A malformed external edit of config.json, or of state.json; the
    // popover shows both, and the first stands every writer down.
    property string configurationError: ""
    property string stateError: ""
    // The seat's installed layouts and the active one: what the UI
    // language follows and what the language row offers.
    property var layoutCodes: []
    property string activeLayoutCode: ""
    // A sound setting of ON whose effect cannot play: the sound row says
    // why ("install ffmpeg", "install qt6-multimedia", or "unavailable").
    property bool soundUnavailable: false
    property string soundUnavailableReason: ""
    // The colour now in force for each appearance field (override, or the
    // resolved token when none). Real color properties, so a binding over
    // effectiveColor() rebinds when an override lands: a JS map would not
    // notify. The border's is the colour it has, or would have while it is
    // switched off.
    property color keyBackground: "transparent"
    property color controlKeyBackground: "transparent"
    property color panelBackground: "transparent"
    property color textColor: "transparent"
    property color accentColor: "transparent"
    property color borderColor: "transparent"

    // ---- effective values ----
    //
    // Override, else the maintained default; written only by apply(), and
    // by the two choosers below ahead of their own commit.
    property string mode: defaults.mode
    property string sizePreset: defaults.sizePreset
    property string superMark: defaults.superMark
    property bool sound: defaults.sound
    // On, the Omarchy theme answers every appearance field and stored
    // appearance overrides are dormant; off, they apply (Theme.qml).
    property bool followTheme: defaults.followTheme
    property bool emojiCloseAfterPick: defaults.emojiCloseAfterPick
    property string emojiPageSize: defaults.emojiPageSize
    property bool emojiDrag: defaults.emojiDrag
    property bool dwellEnabled: defaults.dwellEnabled
    property int dwellDelayMs: defaults.dwellDelayMs
    // "auto" follows the active layout; en/ru/uk pin it when the seat
    // carries the layout.
    property string uiLanguage: defaults.uiLanguage
    property string inputProfile: defaults.inputProfile

    // Every control that writes the overrides file stands down while a
    // malformed external edit stands: the popover keeps showing the last
    // valid runtime values and says so, and the bad file is never
    // overwritten.
    readonly property bool healthy: settings.configurationError === ""
    // The resolved two-letter answer every tr() call site reads: override
    // over layout, English for anything not shipped.
    readonly property string uiLang: UiStrings.languageFor(
        settings.activeLayoutCode, settings.uiLanguage, settings.layoutCodes)
    // What the LANGUAGE row shows selected: the override when it is
    // representable on this seat, else Auto (a stale hand-edited value or
    // a shrunk layout list leaves it inert, not lying).
    readonly property string uiLanguageDisplay: {
        var offered = UiStrings.languageChoices(settings.layoutCodes)
        return offered.indexOf(settings.uiLanguage) !== -1
            ? settings.uiLanguage : "auto"
    }
    // Size presets only go up from `medium`, the geometry the keyboard
    // shipped with: the hit targets are already sized for touch there.
    readonly property var sizePresetOrder: ["medium", "large", "x-large"]
    readonly property var sizePresetLabels: ({ "medium": "M", "large": "L", "x-large": "XL" })

    // The next override map to publish, apply and save.
    signal commitRequested(var next)
    // The mode moved ahead of its commit: the docked pin releases there,
    // so the floating card is put where floating left it before the
    // commit's own placement pass.
    signal modeMoved()

    // Merge the overrides over the defaults into the effective values, in
    // this fixed order (each assignment notifies on its own). Returns what
    // the panel's tail acts on: whether the sound flipped, and whether
    // the look was following before this apply.
    function apply() {
        var effective = ConfigFile.merge(settings.defaults, settings.overrides, null)
        settings.mode = effective.mode
        settings.sizePreset = effective.sizePreset
        settings.superMark = effective.superMark
        var soundChanged = settings.sound !== effective.sound
        settings.sound = effective.sound
        var wasFollowing = settings.followTheme
        settings.followTheme = effective.followTheme
        settings.emojiCloseAfterPick = effective.emojiCloseAfterPick
        settings.emojiPageSize = effective.emojiPageSize
        settings.emojiDrag = effective.emojiDrag
        settings.dwellEnabled = effective.dwellEnabled
        settings.dwellDelayMs = effective.dwellDelayMs
        settings.uiLanguage = effective.uiLanguage
        settings.inputProfile = effective.inputProfile
        return { soundChanged: soundChanged, wasFollowing: wasFollowing }
    }

    // The one field-to-colour mapping: the colour rows, the custom
    // editor's "old" and rowHex all read it.
    function effectiveColor(field) {
        if (field === "keyBackground") return settings.keyBackground
        if (field === "controlKeyBackground") return settings.controlKeyBackground
        if (field === "panelBackground") return settings.panelBackground
        if (field === "textColor") return settings.textColor
        if (field === "accentColor") return settings.accentColor
        if (field === "borderColor") return settings.borderColor
        return "transparent"
    }

    // Seed colour for the custom editor: preserves a stored translucent
    // override's alpha instead of flattening it through the painted opaque key.
    function editorSeedColor(field) {
        if (ConfigFile.overrideApplies(settings.overrides, field, settings.followTheme)) {
            var ch = ConfigFile.hexToRgb(settings.overrides[field])
            if (ch) return Qt.rgba(ch.r, ch.g, ch.b, ch.a)
        }
        return settings.effectiveColor(field)
    }

    // What a colour row shows when no draft stands ({ text, square }).
    function rowHex(field) {
        return ConfigFile.rowHex(settings.overrides, field, settings.followTheme,
            ConfigFile.toHex(settings.effectiveColor(field)))
    }

    // Whether a reset would change anything: the reset chips ask this and
    // never inspect the map.
    function resetOffered(name) {
        return ConfigFile.resetOffered(settings.overrides, name,
            settings.followTheme, settings.defaults)
    }

    function setOverride(name, value) {
        if (!settings.healthy) return
        settings.commitRequested(ConfigFile.withOverride(settings.overrides,
            name, value, settings.followTheme))
    }

    // Removing an override drops its key from the sparse map, so the
    // maintained default — or the live theme token, while following —
    // shows through again, and the next write leaves the file sparse.
    function clearOverride(name) {
        if (!settings.healthy) return
        if (!ConfigFile.owns(settings.overrides, name)) return
        var next = {}
        for (var key in settings.overrides) {
            if (key !== name) next[key] = settings.overrides[key]
        }
        settings.commitRequested(next)
    }

    // Reset-all empties the whole map — every setting, including unknown
    // keys a future version wrote.
    function clearAll() {
        if (!settings.healthy) return
        settings.commitRequested({})
    }

    // With a malformed external edit standing, the mode does not move in
    // memory either, or the bar's mode button would drift the panel from
    // a file it cannot save. Choosing the standing mode writes nothing.
    function setMode(newMode) {
        if (!settings.healthy) return
        if (settings.mode === newMode) return
        settings.mode = newMode
        settings.modeMoved()
        settings.setOverride("mode", newMode)
    }

    function setSuperMark(mark) {
        if (!settings.healthy) return
        if (settings.superMark === mark) return
        settings.setOverride("superMark", mark)
    }

    // Choosing the active preset is a no-op: no movement, no config
    // write; a different one re-derives exactly once, through the
    // commit's apply.
    function chooseSizePreset(preset) {
        if (!settings.healthy) return
        if (preset === settings.sizePreset) return
        settings.sizePreset = preset
        settings.setOverride("sizePreset", preset)
    }
}
