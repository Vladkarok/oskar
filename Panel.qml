import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import QtQuick
import qs.Commons
import qs.Ui
import "ClipboardPaste.js" as ClipboardPaste
import "GapsNudge.js" as GapsNudge
import "Config.js" as ConfigFile
import "EmojiPage.js" as EmojiGrid
import "InputProfile.js" as InputProfile
import "LanguageControl.js" as LanguageControl
import "Placement.js" as Placement
import "UiStrings.js" as UiStrings
import "HintLine.js" as HintLine

Item {
    id: root

    // Omarchy injects the plugin shell API via `shell` (`shell.bar`: position,
    // barHidden, barSize, barSizeFor(screenName)); `hostShell` stays as an alias
    // for standalone test harnesses.
    property var shell: null
    property var hostShell: null
    readonly property var activeBar: (root.shell && root.shell.bar)
        ? root.shell.bar
        : (root.hostShell && root.hostShell.bar ? root.hostShell.bar : null)
    property var panelManifest: null
    property bool opened: false  // Omarchy shell-IPC: isPluginOpen reads it
    // The surface maps only once the summon has chosen its output. The
    // pointer's output arrives from an asynchronous probe, and a window
    // mapped on `opened` alone draws one to three frames on whatever
    // output it had last before it moves — the second-monitor flash.
    // Reset on every close, so the next summon starts unmapped too; the
    // fallback timer below keeps a failed probe from hiding the panel.
    property bool placed: false
    // The settings overlay maps after the keyboard panel swaps its first
    // visible frame so the two PanelWindows do not serialize their initial
    // scenegraph syncs on the GUI thread while opening. Reset on close,
    // bypassed immediately if an overlay is already requested, and guarded
    // by overlayDeferFallback if a compositor never emits frameSwapped.
    property bool panelPainted: false
    property bool depsOk: true

    // ---- configuration ----
    //
    // Configuration has three non-overlapping roles: complete shipped
    // defaults in Config.js, sparse choices in config.json, and geometry in
    // state.json. Both writable files are watched below; no polling is used.
    readonly property string configDir: (Quickshell.env("XDG_CONFIG_HOME")
        || ((Quickshell.env("HOME") || "") + "/.config")) + "/oskar"
    readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME")
        || ((Quickshell.env("HOME") || "") + "/.local/state")) + "/oskar"
    readonly property string configPath: configDir + "/config.json"
    readonly property string statePath: stateDir + "/state.json"
    // Defaults, overrides, the effective values and the write rules live
    // in the settings interface (SettingsFacade, below); these names are
    // its live values under the panel's own vocabulary.
    property alias userOverrides: settingsFacade.overrides
    // Reset-all's armed confirm must never outlive the overrides it was
    // armed against: whatever empties the map — the confirm chip, a per-row
    // reset, an external reload — disarms it here, so the widened confirm
    // row can never linger hidden until close.
    onUserOverridesChanged: {
        if (Object.keys(root.userOverrides).length === 0)
            settingsLayerHost.disarmResetAll()
        settingsLayerHost.syncColourRows()
    }
    property var geometryState: ConfigFile.stateDefaults()
    property alias configurationError: settingsFacade.configurationError
    property alias stateError: settingsFacade.stateError
    // Whether config.json has been applied, and whether state.json has been
    // read (or found missing or malformed): until then the shipped
    // follow_theme and the empty state are not the user's word, and the
    // Custom look's held theme is neither taken nor dropped (syncThemeHold).
    property bool settingsKnown: false
    property bool stateKnown: false
    // The per-path save-failure notice state (the list, its history and
    // the mark/landed transitions) lives in PrivateSaves below; the panel
    // keeps only the hint line's own derivation.
    readonly property bool saveFailedNotice: saves.saveFailedPaths.length > 0

    // Geometry. Docked — the default, because it needs no positioning
    // decision from someone who just installed the plugin — reserves a
    // full-width strip along the bottom edge so windows move up instead of
    // being covered; floating overlays and is dragged around. `center` is
    // geometry state; `size_preset` is a user preference. They
    // intentionally persist to different files even though both affect the
    // floating card.
    property alias mode: settingsFacade.mode
    property var floatingCenter: null
    property alias sizePreset: settingsFacade.sizePreset

    // Size presets: chosen from a direct M/L/XL chooser, not a resize
    // handle. `medium` is the geometry the
    // keyboard shipped with and the smallest of the three — the presets only
    // go up, because the hit targets are already sized for touch at `medium`
    // and a smaller preset would trade that away. An unknown name in the
    // config file lands on `medium`, which is what the chips' label
    // fallback in the settings popover already does.
    readonly property var sizePresetScales: ConfigFile.SIZE_PRESET_SCALES
    readonly property real sizeScale: root.sizePresetScales[root.sizePreset] || 1.0

    // The custom editor's suggestions: up to four theme-derived
    // colours — background, foreground,
    // accent, muted — with maintained fallbacks and duplicates removed,
    // resolved through Config.js. A suggestion fills the editor's draft;
    // Apply writes the resolved colour as an explicit override, so a later
    // theme change never silently rewrites a choice made here.
    readonly property var colorSwatches: ConfigFile.recommendedSwatches({
        background: chromeTokens.background,
        foreground: chromeTokens.foreground,
        accent: chromeTokens.themeAccent,
        muted: chromeTokens.muted
    })


    property alias emojiCloseAfterPick: settingsFacade.emojiCloseAfterPick
    property alias emojiPageSize: settingsFacade.emojiPageSize
    // The emoji page's free drag: off by default — off IS today's page,
    // computed leftover-centre placement and no affordance. Override, else
    // the maintained default, the same plain preference shape as the
    // picking pair above.
    property alias emojiDrag: settingsFacade.emojiDrag
    // The Super cap's mark: the word by default, a chosen mark otherwise.
    // Override, else the maintained default — the same plain preference
    // shape as the mode and the emoji app.
    property alias superMark: settingsFacade.superMark
    // Dwell-to-type: off by default, the delay bounded by Dwell.js's
    // window and validated to the same bounds at the file. Override, else
    // the maintained default — the same plain preference shape as the mode
    // and the Super mark.
    property alias dwellEnabled: settingsFacade.dwellEnabled
    property alias dwellDelayMs: settingsFacade.dwellDelayMs
    // The UI's language: "auto" follows the active layout, en/ru/uk/it pin
    // it, offered when the seat carries the layout. `uiLang` is the
    // resolved two-letter answer every tr() call site reads — override
    // over layout, English for anything we do not ship, the
    // searchPlaceholder rule generalised.
    property alias uiLanguage: settingsFacade.uiLanguage
    readonly property string uiLang: settingsFacade.uiLang
    // The input profile: which pointer world the panel answers as. The
    // setting is auto/mouse/touch; the OBSERVATION is monotonic PER SUMMON
    // — the first synthesized (touch/pen) mouse event any panel surface
    // sees flips touchObserved, and a HIDDEN panel forgets it — a touch on
    // one monitor must not park release-typing on another for the whole
    // session. Within a summon it never decays — a touchscreen laptop's stray
    // mouse click must not flap the profile back — and with dwell ENABLED
    // auto never flips at all (the a11y guard; the explicit setting is the
    // deliberate switch). The resolution and everything it switches is
    // InputProfile.js's pure table (tests/input-profile.qml); this is the
    // one fact only the live panel can hold.
    property alias inputProfile: settingsFacade.inputProfile
    property bool touchObserved: false
    readonly property string effectiveInputProfile: InputProfile.resolve(
        root.inputProfile, root.touchObserved, root.dwellEnabled)
    readonly property var inputAfford: InputProfile.affordances(
        root.effectiveInputProfile)
    readonly property bool chromeDwellActive: root.dwellEnabled
        && root.inputAfford.dwellPossible === true

    // Chrome hit targets: invisible growth toward the profile's 44px touch
    // floor (zero in mouse mode, byte-identical to shipped geometry). Under
    // touch, inter-chip gaps widen so every 30px chip reaches a full
    // non-overlapping 44px horizontal target without changing dragBar height
    // or docked exclusive-zone reservation.
    readonly property real chromeGap: inputAfford.minChromeTargetPx > 0
        ? Math.max(keyboard.cellGap, tokens.space(14)) : keyboard.cellGap
    readonly property var chromeHitGrow30: InputProfile.chromeHitGrowth(
        tokens.space(30), root.chromeGap,
        keyboard.cellGap * 2, keyboard.cellGap,
        inputAfford.minChromeTargetPx)
    readonly property var chromeHitGrow28: InputProfile.chromeHitGrowth(
        tokens.space(28), root.chromeGap,
        keyboard.cellGap * 2 + 1, keyboard.cellGap + 1,
        inputAfford.minChromeTargetPx)

    /// The one writer of the observation. Every MouseArea that handles a
    /// press reports its event's `source` — synthesized means a finger (or
    /// a pen: a hover-less pointer gets the touch affordances too), and
    /// one sighting is the whole lesson. Explicit profiles read the fact
    /// nowhere; auto reads it everywhere.
    function observePointerSource(source) {
        if (touchObserved) return
        if (!InputProfile.isTouchSource(source)) return
        touchObserved = true
        console.log("[oskar] input profile: touch events observed "
            + "(auto resolves to touch until the panel hides)")
    }
    // Colour-field entry and the armed emoji search are the panel's only TWO
    // sanctioned keyboard-focus exceptions, coordinated by `OverlayState.js`
    // through `settingsSurfaces`.
    readonly property bool hexEditing: settingsSurfaces.hexEditing
    readonly property string hexEditField: settingsSurfaces.hexEditField
    readonly property string customEditorField: settingsSurfaces.customEditorField
    function openCustomEditor(field, label) { settingsSurfaces.openCustomEditor(field, label) }
    function closeCustomEditor() { settingsSurfaces.closeCustomEditor() }
    readonly property bool emojiOpen: settingsSurfaces.emojiOpen
    readonly property bool emojiSearchActive: settingsSurfaces.emojiSearchActive
    readonly property var emojiUsage: geometryState.emojiUsage || []
    readonly property string emojiSkinTone: geometryState.emojiSkinTone || ""
    // The emoji page's remembered centre: persisted UI state beside the
    // floating card's centre, on the same
    // write path. Kept, never erased — turning the setting off returns
    // to computed placement without forgetting where the hand left the
    // page, so flipping it back on restores the remembered spot.
    readonly property var emojiCenter: geometryState.emojiCenter || null
    // The remembered layout group: persisted UI state (not an override),
    // the restart fallback LayoutDevices reads when no live device
    // evidence exists.
    readonly property int rememberedLayoutGroup: typeof geometryState.layoutGroup === "number"
        && geometryState.layoutGroup >= 0 ? Math.floor(geometryState.layoutGroup) : 0
    readonly property string rememberedLayoutDevice:
        typeof geometryState.layoutDevice === "string"
            ? geometryState.layoutDevice : ""

    function toggleEmojiPage() {
        var opening = !root.emojiOpen
        settingsSurfaces.toggleEmoji()
        if (opening) keyboard.setMainPage()
    }

    // A focus change while the page stands disarms the search — the
    // client the owner clicked becomes the keys' target until the search
    // field is clicked again. Hyprland announces focus changes as the
    // `activewindow` raw event (there is no activeToplevel property-change
    // signal to connect to).
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (!event || !event.name) return
            var eventName = String(event.name)
            if (eventName === "activewindow") {
                // The class half of the compositor's own focus stream:
                // `activewindow>>CLASS,TITLE`, and an empty one (focus
                // moved to a layer surface) must not erase
                // the memory — activeToplevel is already null there, and
                // the memory is exactly what carries the pick's target
                // through an armed search.
                var focusClass = String(event.data || "").split(",")[0]
                if (focusClass) root.lastClientClass = focusClass
            }
            if (eventName !== "activewindow" || !root.emojiOpen) return
            // Deferred out of the event dispatch: running a state change
            // inside a bound-signal frame on this path can crash the shell
            // with a SIGSEGV, and there is no reason for it to run inside
            // one. Capture the arm generation so a late callback cannot disarm
            // a fresher search click.
            var armGen = settingsSurfaces.emojiArmSeq
            Qt.callLater(function () {
                if (root.emojiSearchActive && settingsSurfaces.emojiArmSeq === armGen) {
                    settingsSurfaces.disarmEmojiSearch(false)
                    console.log("[oskar] emoji search disarmed: focus moved to",
                        root.focusedClientClass() || "an unnamed client")
                }
            })
        }
    }

    function applyEmojiSearchInput(action, text) {
        if (action === "escape") {
            if (root.emojiSearchActive)
                console.log("[oskar] emoji search disarmed by Esc")
            settingsSurfaces.escapeEmoji()
            return
        }
        emojiPage.applySearchKey(action, text)
    }

    // Every geometryState write goes through here: the current state copied
    // whole and patched, so a field this function has never heard of — a new
    // one, or another writer's keys under `unknown` — is carried rather than
    // dropped (a missed field desyncs keyboards across restarts).
    function mergedGeometryState(overrides) {
        return Object.assign({}, root.geometryState, overrides)
    }

    function recordEmojiSuccess(emoji) {
        root.geometryState = root.mergedGeometryState({
            emojiUsage: EmojiGrid.usageAfterSuccess(root.emojiUsage, emoji)
        })
        root.saveState()
    }

    function chooseEmojiSkinTone(tone) {
        if (ConfigFile.EMOJI_SKIN_TONES.indexOf(tone) < 0
            || tone === root.emojiSkinTone) return
        root.geometryState = root.mergedGeometryState({ emojiSkinTone: tone })
        root.saveState()
    }

    // The helper acknowledged a configure: its world, group included, now
    // matches the panel's. Persisted as the restart fallback — a majority
    // of sleeping keyboards must not outvote it after a shell restart.
    // The seat named a (safe) keyboard as its last typist: persist the
    // identity — a shell restart re-picks `main` by enumeration order, and
    // the named tier reading the LIVE device is worth more than any
    // remembered group.
    function recordLayoutDevice(name) {
        var next = String(name || "")
        if (next === "" || next === root.rememberedLayoutDevice) return
        root.geometryState = root.mergedGeometryState({ layoutDevice: next })
        root.saveState()
    }

    function recordLayoutGroup(group) {
        var next = (typeof group === "number" && group >= 0)
            ? Math.floor(group) : 0
        if (next === root.rememberedLayoutGroup) return
        root.geometryState = root.mergedGeometryState({ layoutGroup: next })
        root.saveState()
    }

    // Unified 75 ms focus-prime timer for both sanctioned keyboard-focus
    // exceptions (colour-field entry and armed emoji search — decisions §29, §52).
    Timer {
        id: focusPrimeTimer
        interval: 75
        repeat: false
        onTriggered: settingsSurfaces.focusPrimeFired()
    }

    // The resize anchors. Docked is a bottom-anchored full-width strip, so
    // a preset change preserves bottom-centre by construction: the
    // window's height binding follows the keyboard and the compositor
    // moves the top edge, never the bottom (see the PanelWindow below).
    // Floating keeps the card CENTRE: the top-left is rederived from the
    // saved centre by Placement.placeCard, which clamps only enough
    // to keep the complete card on its output. The chips live in the
    // settings popover, which stays open through a choice — a settings
    // surface is dismissed, not spent, by using it —
    // so choosing the active preset is simply a no-op: no movement, no
    // config write; a different preset re-derives exactly once, through
    // the commit's applyEffectiveSettings (SettingsFacade.chooseSizePreset).

    // Key click sound: the freedesktop sound theme's event sound, off by
    // default — the stated use case is watching a film, and the mouse already
    // makes a click.
    property alias sound: settingsFacade.sound
    property alias followTheme: settingsFacade.followTheme
    // Whether Hyprland draws window borders (Config.hyprBorderShown), read
    // on every open and after every config reload; null until answered.
    property var hyprBorderShown: null
    // A flip moves every colour at once; the rows' hex fields follow.
    onFollowThemeChanged: settingsLayerHost.syncColourRows()
    // Absolute path of the PCM copy the click effect plays; empty until
    // resolved or when the theme has no such event.
    property string soundFile: ""
    // A sound setting of ON with an effect that cannot play is never silent
    // about it: a failed theme lookup or a missing QtMultimedia raises this
    // and the sound row says "unavailable" at the switch itself — one
    // mechanism, where the setting lives. Cleared by a successful resolve
    // and irrelevant while the switch is off.
    property alias soundUnavailable: settingsFacade.soundUnavailable
    property alias soundUnavailableReason: settingsFacade.soundUnavailableReason

    // Every colour, font, radius and spacing the panel draws with comes from
    // here, and from nowhere else. Following the theme is what a
    // plain binding through it already does — the shell reassigns the shared
    // tokens on a theme switch and the keyboard redraws where it stands, with
    // no restart, no keymap compile and no reconnection, because none of that
    // is on this path. `follow_theme: false` is the one thing that needs code.
    // The sparse override map rides in as the facade's top precedence tier:
    // the popover writes overrides, the facade resolves
    // override over token over shipped fallback, and no panel property or
    // second reader stands between them.
    Theme {
        id: tokens
        follow: root.followTheme
        overrides: root.userOverrides
        hyprBorderShown: root.hyprBorderShown
    }

    // The settings surfaces' own chrome: the live Omarchy theme, always.
    // The popover and the custom editor are shell chrome, not the keyboard,
    // so they never take the keyboard's overrides or its frozen snapshot;
    // the values their rows show still come from `tokens` and the panel.
    Theme {
        id: chromeTokens
        follow: true
        overrides: ({})
    }

    // The settings interface the settings surfaces consume. Its effective
    // values are the panel's (the aliases above); its write requests come
    // back here, to the one commit path that publishes, re-applies and
    // saves.
    SettingsFacade {
        id: settingsFacade
        layoutCodes: keyboard.layoutCodes
        activeLayoutCode: keyboard.activeLayoutCode
        keyBackground: tokens.typingKeyFill
        controlKeyBackground: tokens.controlKeyFill
        panelBackground: tokens.panelBackground
        textColor: tokens.textColor
        accentColor: tokens.accent
        borderColor: tokens.cardBorderColorSpec && tokens.cardBorderColorSpec.color
            ? tokens.cardBorderColorSpec.color : "transparent"
        onCommitRequested: function (next) { root.commitOverrides(next) }
        // The docked pin releases on a mode change, so the card falls back
        // to whatever x/y it last had; put it where floating left it.
        onModeMoved: root.applyFloatingPosition()
    }

    // The settings surfaces' UI state, and the requests that leave the
    // settings overlay.
    SettingsSurfaces {
        id: settingsSurfaces
        settings: settingsFacade
        inputAfford: root.inputAfford
        touchObserved: root.touchObserved
        colorSwatches: root.colorSwatches
        dwellActive: root.chromeDwellActive
        dwellDelayMs: root.dwellDelayMs
        onFocusParkRequested: function (inEditor) {
            if (inEditor) editorFocusSink.forceActiveFocus()
            else popoverFocusSink.forceActiveFocus()
        }
        onArmFocusPrimeRequested: focusPrimeTimer.restart()
        onStopFocusPrimeRequested: focusPrimeTimer.stop()
        onClearEmojiQueryRequested: emojiPage.query = ""
        onDisarmResetAllRequested: settingsLayerHost.disarmResetAll()
        onCloseLanguageMenuRequested: languageMenu.close()
        onPasteRequested: root.pasteCurrentContent()
        // If an overlay is requested before the keyboard's first frame swaps,
        // latch panelPainted so closing the overlay right away cannot hide and
        // remap settingsLayer within the same open.
        onOverlayOpenChanged: {
            if (overlayOpen && root.opened && root.placed && !root.panelPainted) {
                overlayDeferFallback.stop()
                root.panelPainted = true
            }
        }
    }

    Process {
        id: borderSizeRead
        command: ["hyprctl", "-j", "getoption", "general:border_size"]
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: root.hyprBorderShown = ConfigFile.hyprBorderShown(this.text)
        }
    }

    function readHyprBorder() {
        borderSizeRead.running = false
        borderSizeRead.running = true
    }

    // An edit to the Hyprland config (border_size) reaches an open panel
    // without a reopen.
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event && String(event.name) === "configreloaded") root.readHyprBorder()
        }
    }

    function probeDependencies() {
        depProbe.running = true
        lifecycleProbe.running = true
    }

    function setupDependencies() {
        if (depSetup.running) return
        depSetup.running = true
    }

    // ---- helper lifecycle actions ----
    //
    // Retry runs the one command the spec names, detached like every other
    // process spawn here, and lets the socket client's existing repair path
    // (rebuild when the socket file exists, hello, configure) do the
    // reconnecting — no poll behind the button. Copy hands the install
    // command to the compositor clipboard through Quickshell's own
    // clipboardText; nothing is ever installed, built or elevated by the
    // panel itself.
    //
    // The copied command is the lifecycle command: one
    // `oskar setup` converges registration, plugin enable and the
    // unit — and exists both for the package (/usr/bin) and after any
    // source install.sh run (~/.local/bin). Only a never-installed source
    // checkout lacks it, and exactly there the checkout's own install.sh
    // is the honest command; the probe picks once at startup.
    property bool lifecycleCommandAvailable: false
    readonly property string installCommand: root.lifecycleCommandAvailable
        ? "oskar setup"
        : "bash '" + (Quickshell.env("HOME") || "").replace(/'/g, "'\\''")
            + "/.config/omarchy/plugins/io.github.vladkarok.oskar/install.sh'"

    // Starting goes through `oskar start`, which starts oskar.service only
    // when the unit systemd resolves is OSKar's. A source checkout (or an
    // `omarchy plugin add` clone) carries bin/oskar in the plugin
    // directory; the package's payload does not, and installs the command
    // as /usr/bin/oskar — named by full path, because PATH may put another
    // program called oskar first. A non-zero exit reports back on the hint line.
    Process {
        id: retryProcess
        property bool sawExit: false
        command: ["bash", "-c",
            "d=\"$HOME/.config/omarchy/plugins/io.github.vladkarok.oskar\"; "
            + "if [ -f \"$d/bin/oskar\" ]; then exec bash \"$d/bin/oskar\" start; "
            + "elif [ -x /usr/bin/oskar ]; then exec /usr/bin/oskar start; "
            + "else exit 127; fi"]
        onExited: (exitCode, exitStatus) => {
            sawExit = true
            if (exitCode !== 0 || exitStatus !== 0)
                root.flashRefused(UiStrings.tr("hint.retryFailed", root.uiLang))
        }
        onRunningChanged: {
            if (!running && !sawExit)
                root.flashRefused(UiStrings.tr("hint.retryFailed", root.uiLang))
        }
    }

    function retryService() {
        if (retryProcess.running) return
        retryProcess.sawExit = false
        retryProcess.running = true
    }

    function copyInstallCommand() {
        var cmd = root.installCommand
        if (root.hintState.action === "update")
            cmd += " && omarchy-restart-shell"
        Quickshell.clipboardText = cmd
    }

    // Current-content paste. Never writes
    // CLIPBOARD. A panel-local input (colour field, armed emoji search) takes
    // the paste itself; otherwise the helper sends the proven paste chord
    // at whoever already has focus.
    readonly property bool pasteEnabled: root.hexEditing || root.emojiSearchActive
        || keyboard.inputReady
    // Clipboard observation, peek, local-paste reads and emoji transactions
    // live in `ClipboardHost.qml` behind `ClipboardPaste.js`; these aliases
    // keep the panel's header/canary surface unchanged.
    readonly property var chip: clipboardHost.chip
    readonly property string clipboardKind: clipboardHost.clipboardKind
    readonly property bool clipboardContentGone: clipboardHost.clipboardContentGone
    // Last non-empty focused class: refreshed from Hyprland `activewindow`.
    property string lastClientClass: ""

    function focusedClientClass() {
        var top = Hyprland.activeToplevel
        var cls = ""
        if (top && top.lastIpcObject)
            cls = String(top.lastIpcObject["class"] || "")
        if (cls) root.lastClientClass = cls
        return cls || root.lastClientClass
    }

    function currentPasteTarget() {
        return ClipboardPaste.pasteTargetFor(root.emojiSearchActive,
            root.hexEditing, root.hexEditField,
            root.customEditorField !== "")
    }

    function pasteCurrentContent() { clipboardHost.pasteCurrentContent() }
    function refreshClipboardPreview() { clipboardHost.refreshPreview() }
    function startClipboardPeek() { clipboardHost.startPeek() }
    function endClipboardPeek() { clipboardHost.endPeek() }

    function insertLocalClipboardText(text) {
        if (root.hexEditing) {
            if (root.customEditorField !== "") settingsLayerHost.editorInsertHexText(text)
            else settingsLayerHost.popoverInsertHexText(text)
            return
        }
        emojiPage.pasteIntoSearch(text)
    }

    // The hint line's state (HintLine.js): the table that ranks the
    // transient click answers over the helper lifecycle kind, the standing
    // save-failure notice and the held starting notice. The panel owns the
    // facts and the translation; the bar's bindings stay dumb mirrors of
    // this one object ({text, accent, action}), evaluated once per state
    // change.
    //
    // It lives on the panel root on purpose: QML resolves bare names only
    // against the component's root object, so the same table defined on the
    // drag bar would silently blank every hint binding that used it.
    readonly property var hintLine: HintLine.state({
        kind: keyboard.lifecycleKind,
        saveFailed: root.saveFailedNotice,
        startingElapsedMs: root.startingElapsedMs,
        // The queue-cap flash's flag lives in the delivery component; it
        // keeps its own timer and its own slot above the general flash.
        pickRefused: clipboardHost.emojiPickRefused,
        // The general transient channel (flashRefused): the newest
        // refusal or one-shot notice, already translated by its caller.
        refusedText: root.refusedHint,
        clipboardGone: root.clipboardContentGone
    })
    readonly property var hintState: ({
        text: hintLine.id !== "" ? UiStrings.tr(hintLine.id, root.uiLang) : hintLine.text,
        accent: hintLine.accent,
        action: hintLine.action
    })

    // The starting hold (HintLine.STARTING_HOLD_MS) is timed here and
    // judged in HintLine.startingNoticeDue. Falling out of the starting
    // state clears the elapsed time immediately — a notice that outlived
    // its state would be worse than a late one.
    // Cleared when the STATE leaves, not when the timer stops. A one-shot
    // Timer sets `running` false immediately after `triggered`, so clearing on
    // `runningChanged` undid the value in the same turn that set it and the
    // notice could never paint at all — the delay deleted the thing it was
    // meant to delay. Verified under Qt 6: the two handlers run back to back
    // and the value is set for zero frames.
    readonly property bool helperStarting: keyboard.lifecycleKind === "starting"
    property int startingElapsedMs: 0
    onHelperStartingChanged: if (!helperStarting) startingElapsedMs = 0
    Timer {
        interval: HintLine.STARTING_HOLD_MS
        running: root.helperStarting
        onTriggered: root.startingElapsedMs = interval
    }

    // Cursor hiding is owned by CursorPolicy (CursorPolicy.qml
    // + CursorPolicy.js), not by the panel's presentation code: one
    // serialized lifecycle for probe, override and restore, so a close that
    // lands before the probe answers cannot leave a session override
    // behind. The binding drives it whatever writer flips
    // `opened` — the bar toggle, close(), or the shell itself.
    CursorPolicy {
        id: cursorPolicy
        targetOpened: root.opened
    }

    function open(payloadJson) {  // Omarchy shell-IPC: summon calls this
        root.opened = true  // and isPluginOpen reads it back
    }

    // Local workaround for a Hyprland limitation (measured at scale 2):
    // the docked panel's exclusive zone registers (reserved = the strip's
    // height) and NEW tiled windows respect it, but Hyprland does not
    // relayout the windows that were tiled while the panel was closed —
    // their bottoms stay behind the strip until something else forces a
    // layout. One config keyword write forces it: GapsNudge.js reads
    // general:gaps_out in whatever form Hyprland answers, moves one number
    // by one, and the restore on the next tick writes the exact original
    // text back; every write is judged by reading the value back. An
    // answer it does not understand writes nothing.
    //
    // One chain at a time: a nudge arriving while the chain is busy is
    // QUEUED and re-runs from the chain's end (a rapid open-close-open
    // must not leave tiled windows under the strip), never started in the
    // +1 window, where its read would capture the nudged value as the
    // original.
    property bool relayoutBusy: false
    property bool relayoutPending: false
    property var relayoutNudge: GapsNudge.initial()
    Timer {
        id: relayoutKickoff
        interval: 150
        repeat: false
        onTriggered: relayoutProbe.running = true
    }
    Process {
        id: relayoutProbe
        command: ["hyprctl", "getoption", "-j", "general:gaps_out"]
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: root.runRelayoutStep(GapsNudge.start(this.text))
        }
    }
    Process {
        id: relayoutSet
        command: []
        // Whatever hyprctl answered, the chain reads the value back.
        onExited: root.runRelayoutStep(GapsNudge.written(root.relayoutNudge))
    }
    Process {
        id: relayoutCheck
        command: ["hyprctl", "getoption", "-j", "general:gaps_out"]
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: root.runRelayoutStep(
                GapsNudge.readBack(root.relayoutNudge, this.text))
        }
    }
    Timer {
        id: relayoutRestore
        interval: 60
        repeat: false
        onTriggered: root.runRelayoutStep(GapsNudge.restoreDue(root.relayoutNudge))
    }
    function runRelayoutStep(step) {
        root.relayoutNudge = step.state
        if (step.log) {
            if (step.log.level === "error") console.error(step.log.text)
            else if (step.log.level === "warn") console.warn(step.log.text)
            else console.log(step.log.text)
        }
        if (step.action === "write") {
            relayoutSet.command = ["hyprctl", "keyword", "general:gaps_out", step.value]
            relayoutSet.running = true
        } else if (step.action === "read") {
            relayoutCheck.running = true
        } else if (step.action === "wait") {
            relayoutRestore.restart()
        } else {
            root.relayoutBusy = false
            if (root.relayoutPending) {
                root.relayoutPending = false
                nudgeHyprlandRelayout()
            }
        }
    }

    // The map itself, once the output is chosen (or given up on). The
    // relayout nudge follows the zone (zoneReserved below), which a
    // docked panel gains here: the exclusive zone the tiled windows
    // reflow against registers only with a mapped surface.
    function showPlaced() {
        placementFallback.stop()
        if (!root.opened || root.placed) return
        root.placed = true
        if (!root.panelPainted) overlayDeferFallback.restart()
    }
    Timer {
        id: overlayDeferFallback
        interval: 200
        repeat: false
        onTriggered: if (root.opened && root.placed) root.panelPainted = true
    }
    // A probe that never answers (hyprctl missing, a parse failure) must
    // not leave the panel summoned and unmapped: after this window the
    // panel shows on whatever output it already had, as it always did.
    Timer {
        id: placementFallback
        interval: 300
        repeat: false
        onTriggered: root.showPlaced()
    }

    // Whether the mapped panel reserves its strip at the screen edge. The
    // zone arriving and the zone leaving are equally lazy, and both happen
    // on open, on close and on a mode switch while open (the header chip,
    // the Mode row, an external edit): every change of this, either way,
    // nudges.
    readonly property bool zoneReserved: ConfigFile.reservesZone(
        root.opened && root.placed, root.mode)
    onZoneReservedChanged: root.nudgeHyprlandRelayout()

    function nudgeHyprlandRelayout() {
        if (root.relayoutBusy) {
            root.relayoutPending = true
            return
        }
        root.relayoutBusy = true
        relayoutKickoff.restart()
    }

    function close() {  // Omarchy shell-IPC: hide calls this
        root.opened = false  // the shell's toggle pairs the two
    }

    function flip() {
        root.opened = !root.opened  // local toggle (bar hotkey pairs via shell)
    }

    // ---- which output, and where on it ----
    //
    // Both modes open on the monitor the pointer is on and then stay there
    // until closed or dragged. Deliberately not bound to Hyprland's focused
    // monitor: that would move the panel — and, docked, reflow the windows on
    // two outputs — every time the user alt-tabs. The pointer is asked once,
    // at the moment of opening, and once more when a drag ends.
    //
    // The pointer's position comes from `hyprctl cursorpos`; Wayland gives a
    // client no way to ask where the cursor is, and hyprctl is already a
    // dependency of the layout tracker.
    //
    // `why` is what the answer is for: "open" or "drag". The newest ask wins
    // the probe, so a drag still waiting when the panel is reopened is saved
    // here, before the open can move the card.
    property string pointerAsk: ""

    function moveToPointerScreen(why) {
        if (root.pointerAsk === "drag" && why !== "drag") root.dropCard(null)
        root.pointerAsk = why
        cursorProbe.request(why)
    }

    // The probe settled: `pointer` is {x, y}, or null when hyprctl failed,
    // timed out or answered something else. A failed open does nothing here
    // (placementFallback maps the panel where it was); a failed drag keeps
    // the card's own output and is still saved.
    function pointerAnswered(why, pointer) {
        root.pointerAsk = ""
        if (why === "drag") {
            root.dropCard(pointer)
            return
        }
        if (!pointer) return
        var pointerScreen = root.screenAt(pointer.x, pointer.y)
        if (pointerScreen) panel.screen = pointerScreen
        root.applyFloatingPosition()
        root.showPlaced()
    }

    function screenAt(x, y) {
        var screens = Quickshell.screens
        for (var i = 0; i < screens.length; i++) {
            var candidate = screens[i]
            if (x >= candidate.x && x < candidate.x + candidate.width
                && y >= candidate.y && y < candidate.y + candidate.height)
                return candidate
        }
        return null
    }

    // Where the card and the emoji page sit is one pure decision
    // (Placement.js): every trigger below gathers the same facts and
    // writes back what it answers, so the clamp, the drag guard and the
    // re-clamp before a save hold on every path. A null answer leaves the
    // surface where it is.
    function applyFloatingPosition() {
        var topLeft = Placement.placeCard({
            mode: root.mode,
            center: root.floatingCenter,
            dragging: dragArea.drag.active,
            card: { w: card.width, h: card.height },
            output: { w: panel.width, h: panel.height }
        })
        if (!topLeft) return
        card.x = topLeft.x
        card.y = topLeft.y
    }

    function rememberFloatingPosition() {
        var step = Placement.saveCard({
            card: { x: card.x, y: card.y, w: card.width, h: card.height },
            saved: root.floatingCenter
        })
        if (!step.save) return
        root.floatingCenter = step.center
        root.geometryState = root.mergedGeometryState(
            { center: root.floatingCenter })
        root.saveState()
    }

    // A drag can end with the pointer over a different output; ending
    // there hands the panel to that output and drops the card under the
    // pointer (Placement.handOffCard), which is what "drag it to the other
    // monitor" has to mean here.
    function finishDrag() {
        if (root.mode === "floating") root.moveToPointerScreen("drag")
    }

    function dropCard(pointer) {
        // Docked meanwhile: the card is pinned to the strip, and that is not
        // a place the hand chose.
        if (root.mode !== "floating") return
        var pointerScreen = pointer ? root.screenAt(pointer.x, pointer.y) : null
        if (pointerScreen && pointerScreen !== panel.screen) {
            panel.screen = pointerScreen
            var topLeft = Placement.handOffCard(pointer,
                { x: pointerScreen.x, y: pointerScreen.y,
                  w: pointerScreen.width, h: pointerScreen.height },
                { x: card.x, y: card.y, w: card.width, h: card.height })
            card.x = topLeft.x
            card.y = topLeft.y
        }
        root.rememberFloatingPosition()
    }

    // ---- the emoji page's placement ----
    //
    // The page's x/y are applied here, never bound: a strip drag writes
    // them directly and would destroy any binding (the card's own
    // lesson). No cross-output hand-off for the page: it rides the
    // settings layer, one output at a time, and the release keeps
    // whatever the clamp left in this one.
    function applyEmojiPosition() {
        var topLeft = Placement.placePage({
            open: root.emojiOpen,
            dragging: emojiPage.dragActive,
            dragEnabled: root.emojiDrag,
            center: root.emojiCenter,
            page: { w: emojiPage.width, h: emojiPage.height },
            overlay: settingsLayerHost.overlayBox,
            computed: settingsLayerHost.emojiPlace
        })
        if (!topLeft) return
        emojiPage.x = topLeft.x
        emojiPage.y = topLeft.y
    }

    function rememberEmojiPosition() {
        var step = Placement.savePage({
            page: { x: emojiPage.x, y: emojiPage.y,
                    w: emojiPage.width, h: emojiPage.height },
            bounds: emojiPage.dragBounds || { x: 0, y: 0,
                w: settingsLayer.width, h: settingsLayer.height },
            saved: root.emojiCenter
        })
        if (step.topLeft) {
            emojiPage.x = step.topLeft.x
            emojiPage.y = step.topLeft.y
        }
        if (!step.save) return
        root.geometryState = root.mergedGeometryState(
            { emojiCenter: step.center })
        root.saveState()
    }

    // Placement is applied on open (a fresh open re-anchors from the
    // remembered centre, clamped into whatever the current visible area
    // is — a monitor change or a different leftover must not strand it)
    // and re-derived on every change that would otherwise leave stale
    // x/y: the card's own moves, the layer's resizes and the
    // page's size changes.
    onEmojiOpenChanged: {
        if (root.emojiOpen) root.applyEmojiPosition()
    }

    function applyEffectiveSettings() {
        // Mode, size, sound and follow-theme are panel properties; the
        // appearance fields resolve reactively in the Theme facade, which
        // holds the overrides as its top precedence tier — no imperative
        // appearance step is wanted here, because a resolved binding is what
        // keeps a following keyboard live across shell theme switches even
        // with some fields pinned.
        var step = settingsFacade.apply()
        // A follow-theme flip is immediate, open or hidden: stopping
        // freezes the tokens at the look they then have, and re-enabling
        // releases that snapshot so a later stop freezes the tokens as they
        // are then — each stop holds its own moment, never a replay of an
        // older look. The first apply is load, not a stop: nothing is
        // frozen before the shell has read the theme's files (Theme.qml).
        var stopped = root.settingsKnown && step.wasFollowing && !root.followTheme
        root.settingsKnown = true
        root.syncThemeHold(stopped)
        if (step.soundChanged && root.sound) root.resolveSoundFile()
        // External mode and preset edits take the same placement path as GUI
        // changes, including clamping a newly enlarged floating card.
        root.applyFloatingPosition()
        // The emoji page's placement re-derives with the settings that
        // can move it: a page-size edit while the page stands, a drag
        // setting flipped by an external edit.
        root.applyEmojiPosition()
    }

    function loadOverrides(text) {
        var result = ConfigFile.reloadOverrides(root.userOverrides, text)
        root.configurationError = result.error
        if (result.error) return
        root.userOverrides = result.value
        root.applyEffectiveSettings()
    }

    function loadState(text) {
        var result = ConfigFile.reloadState(root.geometryState, text)
        root.stateError = result.error
        root.stateKnown = true
        if (result.error) {
            root.syncThemeHold(false)
            return
        }
        root.geometryState = result.value
        root.floatingCenter = result.value.center
        root.applyFloatingPosition()
        root.syncThemeHold(false)
    }

    // The Custom look's held theme follows one rule (Config.themeHoldStep)
    // over the facts it depends on: the settings, the state file and the
    // open. Run whenever one of them changes. A theme held in memory is
    // kept in state.json too, so the next session restores it rather than
    // freezing whatever theme is current then.
    function syncThemeHold(stopped) {
        var saved = root.geometryState.themeSnapshot || null
        var step = ConfigFile.themeHoldStep({
            settingsKnown: root.settingsKnown, follow: root.followTheme,
            stopped: stopped === true, opened: root.opened,
            held: tokens.held !== null, stateKnown: root.stateKnown,
            saved: saved !== null
        })
        if (step === "release") {
            tokens.release()
            if (saved !== null) root.storeThemeSnapshot(null)
        } else if (step === "restore") {
            tokens.restore(saved)
        } else if (step === "freeze" || step === "persist") {
            if (step === "freeze") tokens.freeze()
            // A snapshot the file cannot carry stays in memory only.
            var file = ConfigFile.serializeThemeSnapshot(tokens.held)
            if (file !== null) root.storeThemeSnapshot(file)
        }
    }

    function storeThemeSnapshot(snapshot) {
        root.geometryState = root.mergedGeometryState({ themeSnapshot: snapshot })
        root.saveState()
    }

    // Missing files are a normal first run: defaults stand, no error.
    // The FileViews are the only place that can tell a missing file from an
    // existing one — `text()` reads empty for both — so the distinction is
    // made here, on loadFailed, and the parse functions are only ever handed
    // text from a file that exists. An existing-but-unreadable file
    // (permissions, not a file) keeps the malformed semantics instead:
    // last valid runtime, inline error, no overwrite.
    function missingOverrides() {
        root.configurationError = ""
        root.userOverrides = {}
        root.applyEffectiveSettings()
    }

    function missingState() {
        root.stateError = ""
        root.stateKnown = true
        root.geometryState = ConfigFile.stateDefaults()
        root.floatingCenter = null
        root.applyFloatingPosition()
        root.syncThemeHold(false)
    }

    // The apply-and-save tail every override write shares: publish the next
    // sparse map, let the reactive Theme resolution and the panel's own
    // settings follow from it, persist atomically. One home, so the write
    // path cannot drift between the controls that use it.
    function commitOverrides(next) {
        root.userOverrides = next
        root.applyEffectiveSettings()
        root.saveOverrides()
    }

    // Never replace malformed external text. Once the user fixes it, the
    // watched FileView reloads it and writes become available again.
    function saveOverrides() {
        if (root.configurationError) return
        saves.makeConfigDir()
    }

    function saveState() {
        if (root.stateError) return
        saves.makeStateDir()
    }

    function resolveSoundFile() {
        // Stop first: a Process that is already running ignores `running =
        // true` and would keep the previous lookup's command (see the same
        // dance in Keyboard.qml for the keycap pipeline). Optimistic until
        // the lookup answers: the row must not say "unavailable" while the
        // resolve is merely in flight.
        root.soundUnavailable = false
        root.soundUnavailableReason = ""
        soundResolve.running = false
        soundResolve.running = true
    }

    function playKeyClick() {
        var effect = clickSound.item
        if (effect) effect.play()
    }

    // Hooked to the state rather than to open/close/toggle, because the shell
    // can raise the panel by setting `opened` directly and those hooks would
    // never run.
    onOpenedChanged: {
        if (root.opened) {
            // With `follow_theme: false` the tokens are held at the look of
            // the moment that state began: restored from state.json when an
            // earlier session saved it, else frozen now if nothing has
            // been taken yet (syncThemeHold; Theme.qml owns the why of
            // here-not-at-load).
            root.syncThemeHold(false)
            root.readHyprBorder()
            root.refreshClipboardPreview()
            root.panelPainted = false
            overlayDeferFallback.stop()
            root.placed = false
            placementFallback.restart()
            root.moveToPointerScreen("open")
            return
        }
        root.panelPainted = false
        overlayDeferFallback.stop()
        root.placed = false
        placementFallback.stop()
        settingsSurfaces.panelClosed()
        // No clipboard text outlives the panel being open.
        root.endClipboardPeek()
        // Locked Shift is genuinely held down at the device, so closing the
        // panel has to let go of it before the keyboard disappears.
        keyboard.releaseModifiers()
        // The touch observation is per-SUMMON, not per-process: a hidden
        // panel is a session
        // boundary, since the panel is summoned dozens of times a day, and a touch on one monitor must
        // not park release-typing on another for the whole session.
        touchObserved = false
    }

    ClipboardHost {
        id: clipboardHost
        opened: root.opened
        uiLang: root.uiLang
        pasteEnabled: root.pasteEnabled
        pastePacing: keyboard.pastePacing
        pasteFlow: keyboard.pasteFlow
        currentPasteTarget: () => root.currentPasteTarget()
        focusedClientClass: () => root.focusedClientClass()
        flashRefused: (text, ms) => root.flashRefused(text, ms)
        pasteChordStart: (wmClass, done) => keyboard.pasteCurrent(wmClass, done)
        insertLocalText: (text) => root.insertLocalClipboardText(text)

        onPickSettled: function (emoji, armSeq) {
            root.recordEmojiSuccess(emoji)
            settingsSurfaces.emojiPickSettled(armSeq, root.emojiCloseAfterPick)
        }
    }

    DictationHost {
        id: dictationHost
        active: root.panelPainted
        onFailed: root.flashRefused(UiStrings.tr("hint.dictationFailed", root.uiLang), 3000)
    }

    // One transient channel for refused clicks and one-shot notices: a
    // refused click must be VISIBLE, in both modes — the paste chip
    // refused under a transaction, the language chip refused under a
    // standing overlay, the share scheduler's give-up, a failed pick.
    // A newer flash replaces a standing one; the duration is the
    // caller's (refusals read fast, informational notices get their
    // beat).
    property string refusedHint: ""
    Timer {
        id: refusedHintTimer
        interval: 1500
        repeat: false
        onTriggered: root.refusedHint = ""
    }
    function flashRefused(text, ms) {
        root.refusedHint = text
        refusedHintTimer.interval = ms > 0 ? ms : 1500
        refusedHintTimer.restart()
    }

    // The share scheduler's give-up, made visible: journal-only would be
    // silence, and the symptom — layouts
    // flipping on focus change — is one of the most visible
    // misbehaviours the panel has. Informational, so it gets a longer
    // beat than a refusal.
    Connections {
        target: keyboard
        function onKeymapShareGivenUp() {
            root.flashRefused(UiStrings.tr("hint.shareFailed", root.uiLang),
                4000)
        }
    }

    // Reports {"x": n, "y": n} in compositor coordinates, which is the same
    // space Quickshell's screens are laid out in. A failure leaves the panel on
    // whatever output it already had rather than guessing at one. No shell and
    // no `head -c`: the answer is two integers.
    BoundedRead {
        id: cursorProbe
        command: ["setsid", "hyprctl", "cursorpos", "-j"]
        timeoutMs: 1000
        killUnstarted: false
        onAnswered: (why, exitCode, text) =>
            root.pointerAnswered(why, exitCode === 0 ? root.parsePointer(text) : null)
        onRedrive: (why) => cursorProbe.request(why)
        onTimedOut: (why) => {
            cursorProbe.retire()
            root.pointerAnswered(why, null)
        }
    }

    function parsePointer(text) {
        try {
            var pointer = JSON.parse(text)
            if (pointer && typeof pointer.x === "number" && typeof pointer.y === "number")
                return pointer
        } catch (error) {}
        return null
    }

    // The FileViews above load their files synchronously at creation, so the
    // parsed overrides and state are already applied by the time this runs.
    Component.onCompleted: {
        root.probeDependencies()
        // Answered before the first open, so that open draws the border
        // Hyprland's setting says rather than dropping it a frame later.
        root.readHyprBorder()
    }

    // Blocking, atomic writes leave either the old file or the complete new
    // one. FileView's change notification gives external editors an immediate
    // reload path without a timer. blockLoading makes the first load
    // synchronous at creation, so onLoaded/onLoadFailed have both run before
    // Component.onCompleted — the initial state is settled there, and no
    // separate text() read is wanted (a missing file would read as empty and
    // masquerade as a truncated one).
    FileView {
        id: configFile
        path: root.configPath
        blockLoading: true
        blockWrites: true
        atomicWrites: true
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.loadOverrides(text())
        onLoadFailed: function (error) {
            if (error === FileViewError.FileNotFound) root.missingOverrides()
            else root.configurationError = FileViewError.toString(error)
        }
    }

    FileView {
        id: stateFile
        path: root.statePath
        blockLoading: true
        blockWrites: true
        atomicWrites: true
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.loadState(text())
        onLoadFailed: function (error) {
            if (error === FileViewError.FileNotFound) root.missingState()
            else root.stateError = FileViewError.toString(error)
        }
    }

    // The private saves' machinery — the 700/600 dir makers, the one
    // umask-077 temp+rename writer with its queue and retry, and the
    // per-path failure notices — in PrivateSaves.qml (the structural
    // split's step three). The paths and the maps are bound IN live so
    // the dir makers' exits serialize the newest, exactly as the
    // monolith did; the stand-off guards ride with them (a malformed
    // external edit stops the write inside the component at the same
    // guard line, while the panel's own save entries keep their copy
    // above).
    PrivateSaves {
        id: saves

        configDir: root.configDir
        configPath: root.configPath
        stateDir: root.stateDir
        statePath: root.statePath
        configError: root.configurationError
        stateError: root.stateError
        // Bound live: a dir maker's exit serializes whatever the panel
        // holds at that moment — the monolith's own timing.
        userOverrides: root.userOverrides
        geometryState: root.geometryState
    }

    // Resolves the freedesktop sound theme's file for the click and transcodes
    // it to PCM, exactly once, when the sound is on at startup — never per
    // keystroke. The theme ships Vorbis, and Qt's SoundEffect plays
    // uncompressed WAV only, so the copy in OSKar's own runtime directory
    // ($XDG_RUNTIME_DIR/oskar, tmpfs, gone at logout) is what the effect
    // actually plays: still the theme's sound, no asset shipped, no taste to
    // defend. Looked up through XDG_DATA_HOME/XDG_DATA_DIRS like any theme
    // consumer instead of hardcoding /usr/share, with the event id and the
    // search paths passed as arguments so nothing from the environment is
    // spliced into the command. The event is the theme's `bell` — the sound
    // Unix already attaches to keys — chosen from the theme rather than
    // defended as a taste.
    //
    // The runtime directory is the helper's too: created 0700 here when the
    // helper has not made it yet, and used only when it is a real directory
    // of this user's with no group/other bits (the helper's own rule). The
    // WAV is transcoded to a fresh temp name inside it and renamed over
    // keyclick.wav: rename replaces whatever is at the name — a symlink
    // included — and never writes through it.
    Process {
        id: soundResolve
        property string eventId: "bell"
        command: ["bash", "-c",
            // The env expansions ride through a bash array split on
            // ':' with quoting intact (the audit: the old word-split
            // glob-expanded the values); no XDG_RUNTIME_DIR means no
            // session — the sound is skipped rather than guessed into
            // a world-writable /tmp.
            "[[ -n \"$4\" ]] || exit 1; "
            // Split on ':' with read -ra: a ':'→' '
            // substitution + word splitting would break any XDG entry
            // that itself contains a space.
            + "bases=(); IFS=':' read -ra _dirs <<< \"$2:$3\"; "
            + "for _d in \"${_dirs[@]}\"; do [[ -n \"$_d\" ]] && bases+=(\"$_d\"); done; "
            + "for base in \"${bases[@]}\"; do "
            + "file=$base/sounds/freedesktop/stereo/$1.oga; "
            + "if [ -f \"$file\" ]; then "
            + "dir=$4/oskar; "
            + "[[ -e \"$dir\" || -L \"$dir\" ]] || mkdir -m 700 -- \"$dir\" 2>/dev/null; "
            + "[[ -d \"$dir\" && ! -L \"$dir\" && -O \"$dir\" ]] || exit 4; "
            + "[[ $(stat -c %a -- \"$dir\") == 700 ]] || exit 4; "
            + "command -v ffmpeg >/dev/null || exit 2; "
            + "tmp=$(mktemp -p \"$dir\" .keyclick.XXXXXX) || exit 3; "
            + "if ! ffmpeg -nostdin -v error -y -i \"$file\" -f wav \"$tmp\"; then rm -f -- \"$tmp\"; exit 3; fi; "
            + "mv -fT -- \"$tmp\" \"$dir/keyclick.wav\" || { rm -f -- \"$tmp\"; exit 3; }; "
            + "printf '%s' \"$dir/keyclick.wav\"; exit 0; "
            + "fi; "
            + "done; exit 1",
            "oskar-sound", soundResolve.eventId,
            Quickshell.env("XDG_DATA_HOME") || ((Quickshell.env("HOME") || "") + "/.local/share"),
            Quickshell.env("XDG_DATA_DIRS") || "/usr/local/share:/usr/share",
            Quickshell.env("XDG_RUNTIME_DIR") || ""]
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                root.soundUnavailable = false
                root.soundUnavailableReason = ""
                root.soundFile = text.trim()
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode === 1) {
                root.soundUnavailable = true
                root.soundUnavailableReason = "noThemeSound"
                console.warn("[oskar] no '" + soundResolve.eventId
                    + "' event found in the freedesktop sound theme; the key click stays silent")
                return
            }
            if (exitCode === 2) {
                root.soundUnavailable = true
                root.soundUnavailableReason = "ffmpeg"
                console.warn("[oskar] ffmpeg is not installed; the key click stays silent")
                return
            }
            if (exitCode === 4) {
                root.soundUnavailable = true
                root.soundUnavailableReason = "runtimeDir"
                console.warn("[oskar] $XDG_RUNTIME_DIR/oskar is not a private"
                    + " directory of this user's; the key click stays silent")
                return
            }
            if (exitCode !== 0 || exitStatus !== 0) {
                root.soundUnavailable = true
                root.soundUnavailableReason = "decode"
                console.warn("[oskar] could not decode the '" + soundResolve.eventId
                    + "' event sound; the key click stays silent")
                return
            }
            console.log("[oskar] key click sound:", root.soundFile)
        }
    }

    // The click effect lives behind a Loader so a system without
    // qt6-multimedia loses only the sound: a bare `import QtMultimedia` in
    // the panel would refuse to load the whole component instead.
    Loader {
        id: clickSound
        active: root.sound && root.soundFile !== ""
        source: "KeyClickSound.qml"
        onLoaded: item.filePath = root.soundFile
        onStatusChanged: {
            if (status === Loader.Error) {
                root.soundUnavailable = true
                root.soundUnavailableReason = "multimedia"
                console.warn("[oskar] QtMultimedia is not available; the key click sound stays off")
            }
        }
    }

    Process {
        id: depProbe
        // Typing and the seat (devices, layout switches, the keymap share)
        // go through the helper daemon, which has no external commands to
        // check for. The panel's window geometry still asks hyprctl (the
        // cursor position, the docked gaps), which comes with the package
        // the install button below pulls in.
        command: ["bash", "-c", "command -v hyprctl >/dev/null"]
        onExited: (exitCode, exitStatus) => {
            root.depsOk = exitCode === 0 && exitStatus === 0
        }
    }

    Process {
        id: unitProbe
        property bool sawExit: false
        // Whether the helper's user unit exists at all: exit 0 = not-found,
        // exit 1 = installed unit, exit 2 = systemctl error (keeps retrying
        // instead of misclassifying an error as installed).
        command: ["bash", "-c",
            "st=$(systemctl --user show oskar.service -p LoadState --value 2>/dev/null) || exit 2; "
            + "[ -n \"$st\" ] || exit 2; "
            + "[ \"$st\" = not-found ]"]
        onExited: (exitCode, exitStatus) => {
            sawExit = true
            unitProbeWatchdog.stop()
            if (exitStatus === 0 && exitCode === 0) {
                root.serviceMissing = true
                root.unitKnownInstalled = false
            } else if (exitStatus === 0 && exitCode === 1) {
                root.serviceMissing = false
                root.unitKnownInstalled = true
            }
            root.unitProbeSettled = true
        }
        onRunningChanged: {
            if (running) {
                sawExit = false
                unitProbeWatchdog.restart()
            } else {
                unitProbeWatchdog.stop()
                // Failed spawn (no onExited) must not trap first-run in "starting".
                if (!sawExit) root.unitProbeSettled = true
            }
        }
    }
    Timer {
        id: unitProbeWatchdog
        interval: 3000
        repeat: false
        onTriggered: {
            if (unitProbe.running) unitProbe.running = false
            root.unitProbeSettled = true
        }
    }
    // The unit probe's answer: the user unit is not installed at all
    // (systemd LoadState not-found). The keyboard reads it IN, for its
    // lifecycle kind.
    property bool serviceMissing: false
    // False until the first unit probe exits or a helper connects, preventing
    // a brief "not running" flash before "not installed" lands.
    property bool unitProbeSettled: false
    // Once the unit is known to exist, a stopped helper needs no more
    // probes until the next connection; only a missing unit keeps asking.
    property bool unitKnownInstalled: false
    // Asks at once and then every few seconds while the helper is disconnected —
    // driven directly off disconnected state (never lifecycleKind) so probing
    // runs while lifecycleKind holds in "starting".
    Timer {
        interval: 5000
        repeat: true
        triggeredOnStart: true
        running: !keyboard.inputReady && !keyboard.serviceConnected
            && !keyboard.serviceIncompatible
        onTriggered: {
            if (unitProbe.running) return
            if (root.unitProbeSettled && !root.serviceMissing && root.unitKnownInstalled)
                return
            unitProbe.running = true
        }
    }
    Connections {
        target: keyboard
        function onServiceConnectedChanged() {
            if (keyboard.serviceConnected) {
                root.serviceMissing = false
                root.unitKnownInstalled = false
                root.unitProbeSettled = true
            }
        }
    }

    Process {
        id: lifecycleProbe
        // One startup check for the installed lifecycle command (ticket
        // 32): present as /usr/bin/oskar from the package and as
        // ~/.local/bin/oskar after any source install.sh. Reruns are
        // pointless — installation paths do not appear mid-session.
        command: ["bash", "-c",
            "test -x /usr/bin/oskar || test -x \"$HOME/.local/bin/oskar\""]
        onExited: (exitCode, exitStatus) => {
            root.lifecycleCommandAvailable = exitCode === 0 && exitStatus === 0
        }
    }

    Process {
        id: depSetup
        // The app-id is omitted: xdg-terminal-exec resolves the
        // preferred terminal on its own and the title is enough context.
        command: ["xdg-terminal-exec",
            "--title=Fetch OSKar components",
            "omarchy", "pkg", "add", "hyprland"]
        onExited: (exitCode, exitStatus) => {
            root.depsOk = false
            root.probeDependencies()
        }
    }



    // The height the docked strip needs. In docked mode it is also the
    // window's height and therefore the space the compositor reserves for it;
    // in floating mode the window is anchored to all four edges and the
    // compositor sizes it, so the property is ignored there.
    readonly property real cardHeight: keyboard.implicitHeight + keyboard.cellGap * 2 + dragBar.height
        + (depBanner.visible ? depBanner.height + keyboard.cellGap : 0)
        + tokens.popupPadding / 2

    PanelWindow {
        id: panel
        // The shell contract's one surface flag, gated on the summon's
        // output choice (`placed`) so the first frame is on the right one.
        visible: root.opened && root.placed
        // Docked releases the top edge so the window is exactly the strip at
        // the bottom and its height (and with it the reserved space) follows
        // the keyboard; floating keeps the full-screen transparent overlay
        // the card is dragged around in.
        anchors {
            top: root.mode !== "docked"
            bottom: true
            left: true
            right: true
        }
        implicitHeight: root.cardHeight
        color: "#00000000"
        mask: Region {
            item: card
        }

        // The surface has no size until it is mapped, and it changes size again
        // when the panel moves to an output of a different shape — both of
        // which are when a remembered floating position has to be re-applied
        // and re-clamped.
        onWidthChanged: root.applyFloatingPosition()
        onHeightChanged: root.applyFloatingPosition()

        // Never take keyboard focus: the app being typed into keeps it, and
        // the helper's keystrokes land there. Colour-field entry and the
        // armed emoji search are the exceptions, and both live on the
        // settings overlay, not here.
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        WlrLayershell.namespace: "io.github.vladkarok.oskar"
        WlrLayershell.layer: WlrLayer.Overlay
        // Docked reserves its height along the bottom edge — windows move up
        // rather than being covered, and closing the panel hands the space
        // back (a hidden layer surface reserves nothing). Fullscreen windows
        // ignore layer-shell exclusive zones, so a fullscreen film is
        // overlaid instead; that is the accepted behaviour, not a bug.
        // Floating reserves nothing, exactly as before.
        //
        // The reservation is exact by construction, never transiently wrong:
        // ExclusionMode.Auto derives the zone from this
        // window's own geometry, the bottom anchor keeps the window's bottom
        // edge fixed while `implicitHeight` rebinds, and the layer-shell
        // surface commits the new size and its zone together — so at every
        // commit the reserved space equals the visible strip, and a preset
        // change moves the top edge only. Non-fullscreen tiled windows can
        // therefore never sit under the visible panel; whether a client
        // keeps its internal bottom scroll on resize is its own policy.
        exclusionMode: root.mode === "docked" ? ExclusionMode.Auto : ExclusionMode.Ignore

        // Signals when the keyboard panel has swapped its first visible frame
        // so settingsLayer can map immediately afterwards without blocking the
        // keyboard's first frame on the GUI thread.
        Connections {
            target: card.Window.window
            enabled: root.opened && root.placed && !root.panelPainted
            function onFrameSwapped() {
                overlayDeferFallback.stop()
                Qt.callLater(function () {
                    if (root.opened && root.placed) root.panelPainted = true
                })
            }
        }

        // Mirrors the reference `.keyboard-container`: solid panel
        // background, subtle border, and padding equal to the key gap.
        // Corner rounding follows Omarchy's shared style token — except when
        // docked, where the strip is flush against the bottom edge of the
        // output and two rounded corners would cut visible notches out of a
        // full-width bar; docked is flat.
        // No title bar — the reference has none; its ✕ lives in the
        // key grid itself.
        BorderSurface {
            id: card
            width: root.mode === "docked" ? panel.width
                : Math.min(panel.width - tokens.popupPadding, keyboard.implicitWidth + keyboard.cellGap * 2) + tokens.popupPadding
            height: root.cardHeight
            x: Math.round((panel.width - width) / 2)
            y: panel.height - height - tokens.spacingLg
            radius: root.mode === "docked" ? 0 : tokens.panelRadius
            color: tokens.panelBackground
            borderSpec: tokens.cardBorderSpec

            // Docked pins the card into the strip it fills. Re-asserted here
            // rather than bound inline, because dragging in floating mode
            // writes x/y directly and destroys whatever binding was there —
            // a plain inline binding would leave the docked strip stranded
            // wherever it was last dragged.
            Binding { target: card; property: "x"; value: 0; when: root.mode === "docked" }
            Binding { target: card; property: "y"; value: 0; when: root.mode === "docked" }

            // A preset or theme change resizes the floating card through a
            // chain of bindings (scale, gaps, grid layout) that settles only
            // after the chooser's synchronous re-derivation has run, so the
            // anchored top-left has to be rederived against the SETTLED size
            // — clamping to a half-laid-out width left the card a few pixels
            // off its output edge. Idempotent for an unchanged centre, and a
            // no-op while a drag is held: whatever resizes the card
            // mid-drag — an external config reload, not just the chooser —
            // must not steal the placement from the hand (Placement.placeCard's
            // drag guard).
            onXChanged: { root.applyFloatingPosition(); root.applyEmojiPosition() }
            onYChanged: { root.applyFloatingPosition(); root.applyEmojiPosition() }
            onWidthChanged: { root.applyFloatingPosition(); root.applyEmojiPosition() }
            onHeightChanged: { root.applyFloatingPosition(); root.applyEmojiPosition() }

            Item {
                id: dragBar
                width: parent.width
                height: tokens.space(30) + keyboard.cellGap * 3
                // In docked mode on wide screens, align the header clusters
                // with the centred keyboard grid instead of stranding them in
                // empty side wings. Zero in floating mode and on narrow widths.
                readonly property real dockedInset: root.mode === "docked"
                    ? Math.max(0, Math.floor((width - (keyboard.gridWidthUnits + keyboard.cellGap * 4)) / 2))
                    : 0

                // The drag handle: a rounded bar along the floating header's
                // top edge — alive while hovered/grabbed/dragged, hidden when docked.
                DragLine {
                    visible: root.mode === "floating"
                    tokens: tokens
                    grabbed: dragArea.pressed
                    carried: dragArea.drag.active
                    hovered: dragArea.containsMouse
                    edgeGap: keyboard.cellGap
                    shortenBy: tokens.space(6)
                    thickness: Math.max(2, Math.round(keyboard.cellGap * 0.45))
                    liftBy: Math.round(keyboard.cellGap * 0.25)
                }

                MouseArea {
                    id: dragArea
                    anchors { fill: parent }
                    hoverEnabled: true
                    // Docked is a fixed full-width strip; dragging it off the
                    // bottom edge would fight what the mode means. Floating
                    // is dragged by its bar as before.
                    cursorShape: root.mode === "docked" ? Qt.ArrowCursor : Qt.SizeAllCursor
                    drag.target: root.mode === "docked" ? null : card
                    drag {
                        axis: Drag.XAndYAxis
                        minimumX: 0
                        maximumX: panel.width - card.width
                        minimumY: 0
                        maximumY: panel.height - card.height
                    }
                    // Where the drag lands is state worth keeping,
                    // and a drag the compositor takes away mid-gesture still
                    // leaves the card somewhere — same reasoning as the cancel
                    // path on the key caps. No key can be held by this
                    // MouseArea: it covers the bar, which has no caps in it.
                    onPressed: function (mouse) { root.observePointerSource(mouse.source) }
                    onReleased: root.finishDrag()
                    onCanceled: root.finishDrag()
                }

                // The panel's one status line. A swap, not an addition: the
                // line cannot change the card's height, so no failure state
                // ever churns the docked reservation. Text and colour both
                // mirror hintState on the panel
                // root above. When the chips stand beside it, the text
                // shifts left by half the whole notice's width — chips plus
                // the margin to the text — so the notice as a group sits
                // centred.
                // Current-content paste sits on the card (pasteButton below)
                // so its z can outrank the settings/editor dismiss layers.
                // The notice group's RIGHT boundary is noticeEdge below —
                // never an anchor to pasteButton itself, which lives one
                // hierarchy up and cannot be anchored to legally: a
                // cross-hierarchy anchor there emits a QML warning on every
                // re-evaluation.

                // The notice group's right boundary, placed by a plain x
                // binding at the left edge of the rightmost chip that is
                // visible — the paste chip when it stands, else the optional
                // dictation chip when visible, else the MODE chip, left of
                // dismiss —
                // minus the gap. pasteButton.x is in CARD coordinates (its
                // parent), so dragBar.x converts it into this space;
                // dictationBtn and modeChip are siblings and need no conversion. An Item
                // placed by x, not an anchor line: the hint and the chips
                // anchor to THIS sibling unconditionally, no visibility
                // flip can retarget them, and moving the boundary
                // re-evaluates only this binding.
                Item {
                    id: noticeEdge
                    width: 0
                    height: 0
                    x: (pasteButton.visible ? pasteButton.x - dragBar.x
                        : (dictationBtn.visible ? dictationBtn.x : modeChip.x))
                        - Math.max(keyboard.cellGap * 2, root.chromeGap)
                }

                Text {
                    id: hintText
                    anchors {
                        left: langCtl.right
                        leftMargin: keyboard.cellGap * 2
                        right: noticeEdge.left
                        // The chips' width plus their gap when they stand;
                        // JS margins, never an anchor retarget.
                        rightMargin: serviceActions.visible
                            ? serviceActions.width + keyboard.cellGap * 2 : 0
                        verticalCenter: langCtl.verticalCenter
                    }
                    visible: hintState.text !== ""
                    text: hintState.text
                    color: hintState.accent ? tokens.safeAccentOnPanel : tokens.muted
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBodySmall
                    elide: Text.ElideRight
                    horizontalAlignment: Text.AlignRight
                    z: 1
                }

                // The lifecycle affordances, drawn beside the state they
                // belong to. Anchored to the notice boundary so appearing
                // and leaving moves the hint, not the reserved centre
                // place: no height change, no docked reservation churn.
                // Retry is the solid chip — the one action that fixes
                // "not running" — and starts the user unit detached; the
                // socket client's existing repair path reconnects from
                // there. Copy is the outlined chip and exists only on a
                // protocol mismatch, where starting cannot help until the
                // helper is reinstalled; it hands the install command to
                // the clipboard and never runs anything. The chip is
                // deliberately terse: text plus chips must fit the bar at
                Row {
                    id: serviceActions
                    anchors.right: noticeEdge.left
                    anchors.verticalCenter: hintText.verticalCenter
                    spacing: root.chromeGap
                    visible: hintState.action !== undefined
                    z: 2

                    Rectangle {
                        width: copyLabel.implicitWidth + keyboard.cellGap * 3
                        height: tokens.space(28)
                        radius: tokens.cornerRadius
                        visible: hintState.action === "update"
                            || hintState.action === "install"
                        color: copyArea.pressed ? Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                            : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                        border.color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                        border.width: tokens.normalBorderWidth

                        Text {
                            id: copyLabel
                            anchors { centerIn: parent }
                            text: UiStrings.tr("action.copy", root.uiLang)
                            color: tokens.foreground
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                            font.bold: true  // hint  // heading  // emphasized cap  // section label
                        }

                        MouseArea {
                            id: copyArea
                            anchors { fill: parent }
                            hoverEnabled: true
                            // The 28px failure-path chips grow
                            // like the standing chrome (zero in mouse).
                            anchors.leftMargin: -root.chromeHitGrow28.left
                            anchors.rightMargin: -root.chromeHitGrow28.right
                            anchors.topMargin: -root.chromeHitGrow28.up
                            anchors.bottomMargin: -root.chromeHitGrow28.down
                            onPressed: copyDwell.latch()
                            onClicked: function (mouse) {
                                root.observePointerSource(mouse.source)
                                root.copyInstallCommand()
                            }
                        }
                        DwellTrigger {
                            id: copyDwell
                            active: root.chromeDwellActive
                            hovered: copyArea.containsMouse
                            canTrigger: copyArea.enabled && !copyArea.pressed
                            delayMs: root.dwellDelayMs
                            accentColor: tokens.accent
                            onTriggered: root.copyInstallCommand()
                        }
                    }

                    Rectangle {
                        width: retryLabel.implicitWidth + keyboard.cellGap * 3
                        height: tokens.space(28)
                        radius: tokens.cornerRadius
                        // Nothing to start while no unit is installed.
                        visible: hintState.action !== undefined
                            && hintState.action !== "install"
                        color: retryArea.pressed ? tokens.accent : tokens.foreground

                        Text {
                            id: retryLabel
                            anchors { centerIn: parent }
                            text: UiStrings.tr("action.retry", root.uiLang)
                            color: tokens.background
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                            font.bold: true  // emphasized cap
                        }

                        MouseArea {
                            id: retryArea
                            anchors { fill: parent }
                            hoverEnabled: true
                            // Growth + observation, copyArea's
                            // own rule.
                            anchors.leftMargin: -root.chromeHitGrow28.left
                            anchors.rightMargin: -root.chromeHitGrow28.right
                            anchors.topMargin: -root.chromeHitGrow28.up
                            anchors.bottomMargin: -root.chromeHitGrow28.down
                            onPressed: retryDwell.latch()
                            onClicked: function (mouse) {
                                root.observePointerSource(mouse.source)
                                root.retryService()
                            }
                        }
                        DwellTrigger {
                            id: retryDwell
                            active: root.chromeDwellActive
                            hovered: retryArea.containsMouse
                            canTrigger: retryArea.enabled && !retryArea.pressed
                            delayMs: root.dwellDelayMs
                            accentColor: tokens.accent
                            onTriggered: root.retryService()
                        }
                    }
                }

                // The settings gear. Leftmost on purpose: the
                // popover it opens is anchored at its own top-left, so the
                // compact panel of controls drops under the gear and over
                // the grid without ever reaching past the card's right edge.
                // While the popover is open the card-local dismiss area
                // (settingsDismiss below) covers the bar, so a second click
                // on the gear lands there and closes the popover — the same
                // everywhere-outside contract the old chooser kept.
                Rectangle {
                    id: settingsGear
                    anchors {
                        left: parent.left
                        leftMargin: dragBar.dockedInset + keyboard.cellGap * 2
                        bottom: parent.bottom
                        bottomMargin: keyboard.cellGap
                    }
                    width: tokens.space(30)
                    height: tokens.space(30)
                    radius: tokens.cornerRadius
                    color: gearArea.pressed ? tokens.accent
                        : settingsLayerHost.popoverVisible ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                        : gearArea.containsMouse ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                        : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    border.color: Util.alpha(
                        settingsLayerHost.popoverVisible || gearArea.containsMouse
                            ? tokens.accent : tokens.foreground,
                        tokens.pressedFillAlpha)
                    border.width: tokens.normalBorderWidth
                    z: 2

                    // Drawn hollow monochrome gear: ring + 8 outer teeth leave
                    // a genuinely transparent center hole on every opaque,
                    // translucent, hover or press chip fill.
                    Item {
                        id: gearGlyph
                        anchors { centerIn: parent }
                        width: tokens.space(14)
                        height: tokens.space(14)
                        readonly property color ink: gearArea.pressed
                            ? tokens.lockedInk
                            : settingsLayerHost.popoverVisible || gearArea.containsMouse
                                ? tokens.safeAccentOnPanel : tokens.foreground
                        Repeater {
                            model: [0, 45, 90, 135, 180, 225, 270, 315]
                            Item {
                                anchors.fill: parent
                                rotation: modelData
                                Rectangle {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    y: 0
                                    width: Math.max(2, Math.round(gearGlyph.width * 0.18))
                                    height: Math.max(2, Math.round(gearGlyph.height * 0.22))
                                    radius: Math.max(1, width / 2)
                                    color: gearGlyph.ink
                                }
                            }
                        }
                        Rectangle {
                            anchors { centerIn: parent }
                            width: Math.round(gearGlyph.width * 0.72)
                            height: width
                            radius: width / 2
                            color: "#00000000"
                            border.color: gearGlyph.ink
                            border.width: Math.max(2, Math.round(gearGlyph.width * 0.20))
                        }
                    }

                    ChromeChip {
                        id: gearArea
                        text: UiStrings.tr("tooltip.settings", root.uiLang)
                        grow: root.chromeHitGrow30
                        hoverShows: root.inputAfford.tooltipHoverShows
                        dwellActive: root.chromeDwellActive
                        dwellDelayMs: root.dwellDelayMs
                        dwellAccent: tokens.accent
                        onActivated: function (source) {
                            root.observePointerSource(source)
                            settingsSurfaces.toggleGear()
                        }
                    }
                }

                Rectangle {
                    id: langCtl
                    // The control's shape follows the installed layout count:
                    // one layout hides it — an inert chip is
                    // noise and a false affordance; two toggle directly, the
                    // shape this bar always had; three or more open the
                    // chooser. Grey keeps its old meaning: hidden is
                    // "nothing to switch", not "nobody safe to move".
                    property string shape: LanguageControl.controlState(
                        keyboard.layoutCodes.length,
                        keyboard.switchKeyboards.length)
                    visible: shape !== "hidden"
                    anchors {
                        left: settingsGear.right
                        leftMargin: shape === "hidden" ? 0 : root.chromeGap
                        bottom: parent.bottom
                        bottomMargin: keyboard.cellGap
                    }
                    // Collapsed to nothing when hidden, not just invisible:
                    // the hint text anchors to this rectangle's RIGHT edge,
                    // and anchors ignore `visible` — a kept width would
                    // leave a phantom gap and elide the hint that much
                    // sooner on a one-layout seat.
                    width: shape === "hidden"
                        ? 0
                        : Math.min(langRow.implicitWidth + keyboard.cellGap * 3,
                            Math.max(tokens.space(96), Math.round(dragBar.width * 0.28)))
                    height: tokens.space(30)
                    radius: tokens.cornerRadius
                    // Reads as disabled while the panel has no safe device to
                    // switch (see SeatFollow.reading).
                    // Keyed on the SAME thing that gates the click — the
                    // filtered switch set — because greying on a different
                    // fact made the cap lie: it drew disabled while a click
                    // still moved every device on the seat.
                    color: keyboard.switchKeyboards.length === 0 ? Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                        : langHit.containsMouse ? (langHit.pressed ? tokens.accent : Util.alpha(tokens.foreground, tokens.hoverFillAlpha))
                        : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    border.color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                    border.width: tokens.normalBorderWidth
                    z: 2

                    Row {
                        id: langRow
                        anchors { centerIn: parent }
                        spacing: tokens.space(3)
                        readonly property real maxRowWidth: Math.max(0,
                            langCtl.width - keyboard.cellGap * 2)

                        Text {
                            id: langName
                            width: Math.min(implicitWidth, Math.max(0,
                                langRow.maxRowWidth
                                - (langChevron.visible ? langChevron.implicitWidth + langRow.spacing : 0)))
                            elide: Text.ElideRight
                            text: keyboard.activeLayoutName
                            // Same fact as the fill above: the label must not read
                            // live while the fill reads disabled, or the other way.
                            color: keyboard.switchKeyboards.length > 0 ? tokens.foreground : tokens.muted
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                            font.bold: true  // hint
                        }

                        Text {
                            id: langChevron
                            visible: langCtl.shape === "menu"
                            text: "\u25be"
                            color: keyboard.switchKeyboards.length > 0 ? tokens.foreground : tokens.muted
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                            font.bold: true
                        }
                    }

                    ChromeChip {
                        id: langHit
                        text: keyboard.activeLayoutName
                        tooltipText: ""
                        grow: root.chromeHitGrow30
                        enabled: keyboard.switchKeyboards.length > 0
                        hoverShows: false
                        holdHelp: false
                        dwellActive: root.chromeDwellActive
                        dwellDelayMs: root.dwellDelayMs
                        dwellAccent: tokens.accent
                        onActivated: function (source) {
                            root.observePointerSource(source)
                            if (langCtl.shape !== "menu") {
                                keyboard.stepLayout()
                                return
                            }
                            // Close Settings and/or the custom colour editor
                            // cleanly before opening the chooser; keep working
                            // when Emoji Page is open so 3+ layout users can
                            // switch search languages just like 2-layout users.
                            if (settingsSurfaces.customEditorField !== "")
                                settingsSurfaces.closeCustomEditor()
                            if (settingsSurfaces.popoverOpen)
                                settingsSurfaces.closePopover()
                            languageMenu.open()
                        }
                    }
                }

                // Optional dictation toggle chip (decisions §123): shown only
                // when Omarchy's configured dictation backend (superwhisper,
                // voxtype, hex, …) is actually installed; collapsed to zero
                // width otherwise so it adds no chrome or layout shift.
                Rectangle {
                    id: dictationBtn
                    visible: dictationHost.available
                    anchors {
                        right: modeChip.left
                        rightMargin: dictationHost.available ? root.chromeGap : 0
                        bottom: parent.bottom
                        bottomMargin: keyboard.cellGap
                    }
                    width: dictationHost.available ? tokens.space(30) : 0
                    height: tokens.space(30)
                    radius: tokens.cornerRadius
                    color: dictationHost.busy
                        ? Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                        : dictationHit.pressed ? tokens.accent
                        : dictationHit.containsMouse
                            ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                            : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    border.color: Util.alpha(
                        dictationHit.containsMouse && !dictationHost.busy
                            ? tokens.accent : tokens.foreground,
                        tokens.pressedFillAlpha)
                    border.width: tokens.normalBorderWidth
                    opacity: dictationHost.busy ? 0.55 : 1
                    z: 2

                    // Drawn microphone, matching pasteGlyph's pattern so the
                    // icon never depends on Nerd Font glyphs in the theme font.
                    Item {
                        id: dictationGlyph
                        anchors { centerIn: parent }
                        width: tokens.space(14)
                        height: tokens.space(16)
                        readonly property color ink: dictationHit.pressed && !dictationHost.busy
                            ? tokens.background
                            : dictationHit.containsMouse && !dictationHost.busy
                                ? tokens.accent : tokens.foreground
                        readonly property real stroke: Math.max(1.2, tokens.space(1.4))

                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            y: 0
                            width: Math.max(4, Math.round(parent.width * 0.42))
                            height: Math.max(6, Math.round(parent.height * 0.52))
                            radius: width / 2
                            color: dictationGlyph.ink
                        }
                        Item {
                            anchors.horizontalCenter: parent.horizontalCenter
                            y: Math.round(parent.height * 0.34)
                            width: Math.max(8, Math.round(parent.width * 0.78))
                            height: Math.max(5, Math.round(parent.height * 0.38))
                            clip: true
                            Rectangle {
                                anchors.horizontalCenter: parent.horizontalCenter
                                y: -Math.round(parent.height * 0.55)
                                width: parent.width
                                height: Math.round(parent.height * 1.55)
                                radius: width / 2
                                color: "#00000000"
                                border.color: dictationGlyph.ink
                                border.width: dictationGlyph.stroke
                            }
                        }
                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            y: Math.round(parent.height * 0.70)
                            width: dictationGlyph.stroke
                            height: Math.max(2, Math.round(parent.height * 0.22))
                            color: dictationGlyph.ink
                        }
                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            y: Math.round(parent.height * 0.88)
                            width: Math.max(6, Math.round(parent.width * 0.52))
                            height: dictationGlyph.stroke
                            radius: height / 2
                            color: dictationGlyph.ink
                        }
                    }

                    ChromeChip {
                        id: dictationHit
                        text: UiStrings.tr("access.dictation", root.uiLang)
                        tooltipText: UiStrings.tr("tooltip.dictation",
                            root.uiLang, [dictationHost.backend])
                        grow: root.chromeHitGrow30
                        enabled: !dictationHost.busy
                        hoverShows: root.inputAfford.tooltipHoverShows
                        dwellActive: root.chromeDwellActive
                        dwellDelayMs: root.dwellDelayMs
                        dwellAccent: tokens.accent
                        onActivated: function (source) {
                            root.observePointerSource(source)
                            dictationHost.toggle()
                        }
                    }
                }

                // No size button in the header. The chip shows the
                // CURRENT mode (the language chip's idiom — a label that
                // states where you are, not a mystery icon), one click
                // toggles through the same setMode the Settings row uses
                // (health guard and floating-position restore included),
                // and the Settings row stays for discoverability.
                Rectangle {
                    id: modeChip
                    anchors {
                        right: dismissBtn.left
                        // Wider separation before Close so a near-miss on Mode
                        // never dismisses the keyboard.
                        rightMargin: Math.max(keyboard.cellGap * 2, root.chromeGap)
                        bottom: parent.bottom
                        bottomMargin: keyboard.cellGap
                    }
                    width: modeChipRow.implicitWidth + keyboard.cellGap * 3
                    height: tokens.space(30)
                    radius: tokens.cornerRadius
                    color: modeChipHit.pressed ? tokens.accent
                        : modeChipHit.containsMouse
                            ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                            : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    border.color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                    border.width: tokens.normalBorderWidth

                    Row {
                        id: modeChipRow
                        anchors { centerIn: parent }
                        spacing: tokens.space(5)
                        readonly property color ink: modeChipHit.pressed
                            ? tokens.background : tokens.foreground

                        // Compact dock/float pictogram so the chip communicates
                        // geometry even without reading or hovering.
                        Rectangle {
                            width: tokens.space(12)
                            height: tokens.space(10)
                            anchors.verticalCenter: parent.verticalCenter
                            radius: Math.max(1, tokens.space(1.5))
                            color: "#00000000"
                            border.color: modeChipRow.ink
                            border.width: Math.max(1, tokens.normalBorderWidth)
                            Rectangle {
                                visible: root.mode === "docked"
                                anchors {
                                    left: parent.left
                                    right: parent.right
                                    bottom: parent.bottom
                                    margins: 1
                                }
                                height: Math.max(3, Math.round(parent.height * 0.38))
                                color: modeChipRow.ink
                            }
                            Rectangle {
                                visible: root.mode !== "docked"
                                anchors { centerIn: parent }
                                width: Math.max(4, Math.round(parent.width * 0.52))
                                height: Math.max(3, Math.round(parent.height * 0.42))
                                radius: 1
                                color: modeChipRow.ink
                            }
                        }

                        Text {
                            id: modeChipLabel
                            anchors.verticalCenter: parent.verticalCenter
                            text: UiStrings.tr(root.mode === "docked"
                                ? "settings.mode.docked" : "settings.mode.floating",
                                root.uiLang)
                            color: modeChipRow.ink
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBodySmall
                            font.bold: true  // hint
                        }
                    }

                    // Text chrome: tooltip is hidden under touch (hoverShows
                    // gate) and has no hold arm (the label already states the
                    // current mode).
                    ChromeChip {
                        id: modeChipHit
                        text: UiStrings.tr("mode.chip.tooltip", root.uiLang)
                        grow: root.chromeHitGrow30
                        hoverShows: root.inputAfford.tooltipHoverShows
                        holdHelp: false
                        cursorShape: Qt.PointingHandCursor
                        dwellActive: root.chromeDwellActive
                        dwellDelayMs: root.dwellDelayMs
                        dwellAccent: tokens.accent
                        onActivated: function (source) {
                            root.observePointerSource(source)
                            settingsFacade.setMode(
                                root.mode === "docked" ? "floating" : "docked")
                        }
                    }
                }

                Rectangle {
                    id: dismissBtn
                    anchors {
                        right: parent.right
                        rightMargin: dragBar.dockedInset + keyboard.cellGap * 2
                        bottom: parent.bottom
                        bottomMargin: keyboard.cellGap
                    }
                    width: tokens.space(30)
                    height: tokens.space(30)
                    radius: tokens.cornerRadius
                    color: dismissHit.pressed ? tokens.urgent
                        : dismissHit.containsMouse ? Util.alpha(tokens.urgent, tokens.hoverFillAlpha)
                        : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    border.color: dismissHit.containsMouse ? Util.alpha(tokens.urgent, tokens.pressedFillAlpha) : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                    border.width: tokens.normalBorderWidth
                    z: 2

                    Text {
                        id: dismissGlyph
                        anchors { centerIn: parent }
                        text: "\u00d7"
                        color: dismissHit.containsMouse ? tokens.urgent : tokens.foreground
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                    }

                    ChromeChip {
                        id: dismissHit
                        text: UiStrings.tr("tooltip.closeKeyboard", root.uiLang)
                        grow: root.chromeHitGrow30
                        hoverShows: root.inputAfford.tooltipHoverShows
                        dwellActive: root.chromeDwellActive
                        dwellDelayMs: root.dwellDelayMs
                        dwellAccent: tokens.urgent
                        onActivated: function (source) {
                            root.observePointerSource(source)
                            root.close()  // dismiss
                        }
                    }
                }
            }

            Keyboard {
                id: keyboard
                theme: tokens
                uiScale: root.sizeScale
                // What the Super cap draws: the panel resolves
                // override over default; the keyboard picks the arm with the
                // pure choice in KeyboardLayout.js, so an unknown value and
                // an absent Omarchy font both land on the word, never a
                // blank cap.
                superMark: root.superMark
                // Whether the helper's user unit exists at all: the
                // panel's unit probe answers it, the lifecycle kind reads it.
                serviceMissing: root.serviceMissing
                unitProbing: !root.unitProbeSettled
                // Dwell-to-type: the caps' rest-to-type
                // behaviour and its delay, resolved override over default
                // above and handed down as one voice — the keyboard owns
                // the machine, the panel owns the setting.
                dwellEnabled: root.dwellEnabled
                dwellDelayMs: root.dwellDelayMs
                // The input profile: the panel resolves the
                // setting over the observation (InputProfile.resolve) and
                // hands the EFFECTIVE profile down — the keyboard owns the
                // typing semantics, the panel owns the fact. The caps'
                // presses report their source back so a touch anywhere on
                // the grid teaches auto, the same fact the header chips
                // observe.
                effectiveInputProfile: root.effectiveInputProfile
                onPointerSourceObserved: function (source) {
                    root.observePointerSource(source)
                }
                // The persisted group feeds LayoutDevices' restart
                // fallback; every acknowledged configure refreshes it.
                rememberedLayoutGroup: root.rememberedLayoutGroup
                rememberedLayoutDevice: root.rememberedLayoutDevice
                onGroupConfirmed: function (group) {
                    root.recordLayoutGroup(group)
                }
                onLayoutDeviceNamed: function (name) {
                    root.recordLayoutDevice(name)
                }
                // The ☺ cap toggles the panel's own emoji page: open on
                // press, dismiss on a second press. The keyboard stays
                // mapped and clickable underneath — that is the point.
                onEmojiCapActivated: root.toggleEmojiPage()
                // While the page stands AND the search is armed the
                // keys feed it and reach nothing else — a focus
                // change disarms, a click on the field re-arms. The binding
                // (not an assignment) is what ends the interception on every
                // close route — the page dies with emojiOpen by whatever
                // hand closed it. The Esc cap closes the page like the ☺ cap
                // does; every other intercepted key only moves the query.
                searchMode: root.emojiSearchActive
                emojiOpen: root.emojiOpen
                onSearchInput: function (action, text) {
                    root.applyEmojiSearchInput(action, text)
                }
                // Everything the card spends on its own padding is width the
                // grid cannot have, so a large preset on a narrow output
                // shrinks to fit rather than running off the card.
                availableWidth: panel.width - tokens.popupPadding - keyboard.cellGap * 2
                anchors {
                    horizontalCenter: parent.horizontalCenter
                    top: parent.top
                    topMargin: dragBar.height + keyboard.cellGap
                }
                onDismissalAsked: root.close()
                // The click follows the press, wherever the press came from in
                // the grid — letters, arrows, modifiers, caps. UI actions
                // (close, language, emoji) are not keystrokes and stay quiet.
                onKeyPressed: root.playKeyClick()
            }

            Rectangle {
                id: depBanner
                visible: !root.depsOk
                anchors {
                    horizontalCenter: parent.horizontalCenter
                    top: keyboard.bottom; bottomMargin: 0  // strip begins here
                    topMargin: keyboard.cellGap
                }
                width: keyboard.gridWidthUnits
                height: tokens.space(36)
                radius: tokens.cornerRadius
                color: tokens.popupsBackground
                border.color: tokens.accent
                border.width: tokens.normalBorderWidth

                Text {
                    anchors {
                        left: parent.left
                        leftMargin: tokens.spacingMd
                        verticalCenter: parent.verticalCenter
                    }
                    text: UiStrings.tr(depSetup.running
                        ? "banner.deps.fetching" : "banner.deps.missing",
                        root.uiLang)
                    color: tokens.foreground
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBodySmall
                }

                Rectangle {
                    anchors {
                        right: parent.right
                        rightMargin: tokens.spacingSm
                        verticalCenter: parent.verticalCenter
                    }
                    width: setupText.implicitWidth + tokens.spacingLg
                    height: tokens.space(28)
                    radius: tokens.cornerRadius
                    color: setupHit.pressed ? tokens.accent : tokens.foreground

                    Text {
                        id: setupText
                        anchors { centerIn: parent }
                        text: UiStrings.tr(depSetup.running
                            ? "banner.deps.busy" : "banner.deps.setup",
                            root.uiLang)
                        color: tokens.background
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                    }

                    MouseArea {
                        id: setupHit
                        anchors { fill: parent }
                        enabled: !depSetup.running
                        onClicked: root.setupDependencies()
                    }
                }
            }


            // Current-content paste: the reserved top-centre
            // header place. Empty CLIPBOARD hides the chip. Text shows a
            // single-line preview elided to the chip width; content a
            // password manager marked secret shows a neutral label; other
            // non-text keeps the clipboard glyph. Click pastes CLIPBOARD without writing
            // it. Settings live on a separate overlay with a hole over this
            // card, so the chip does not fight a dismiss mask. Hex insert
            // reads CLIPBOARD via wl-paste, not Quickshell.clipboardText.
            Rectangle {
                id: pasteButton
                anchors {
                    horizontalCenter: dragBar.horizontalCenter
                    bottom: dragBar.bottom
                    bottomMargin: keyboard.cellGap
                }
                // Yield the centre header to error/recovery notices whenever
                // paste itself is disabled (e.g. helper stopped), so messages
                // like "oskar.service не запущено" never truncate behind a
                // greyed-out Paste chip.
                visible: root.clipboardKind !== "empty"
                    && (root.pasteEnabled || !hintText.visible)
                // The rest label: kind and size, never content.
                readonly property var restLabel: ClipboardPaste.chipLabel(root.chip)
                // Cap the centred paste chip to the symmetric room between the
                // left cluster (gear/language) and right cluster (dictation/mode)
                // so it elides instead of overlapping neighbours on narrow cards.
                readonly property real maxCenterWidth: Math.max(tokens.space(30),
                    Math.min(tokens.space(240), Math.floor(2 * Math.min(
                        (dictationBtn.visible ? dictationBtn.x : modeChip.x)
                            - dragBar.width / 2 - root.chromeGap,
                        dragBar.width / 2
                            - (langCtl.visible ? langCtl.x + langCtl.width
                                : settingsGear.x + settingsGear.width)
                            - root.chromeGap))))
                width: root.clipboardKind === "text" || root.clipboardKind === "hidden"
                    ? Math.min(Math.max(tokens.space(30),
                        pasteLabel.implicitWidth + tokens.space(16)),
                        maxCenterWidth)
                    : tokens.space(30)
                height: tokens.space(30)
                radius: tokens.cornerRadius
                color: !root.pasteEnabled ? Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    : pasteArea.pressed ? tokens.accent
                    : pasteArea.containsMouse ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                    : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                border.color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                border.width: tokens.normalBorderWidth
                z: 6
                opacity: root.pasteEnabled ? 1 : 0.55

                Text {
                    id: pasteLabel
                    visible: root.clipboardKind === "text" || root.clipboardKind === "hidden"
                    anchors { centerIn: parent }
                    width: Math.min(implicitWidth, parent.width - tokens.space(12))
                    // Content a password manager marked secret was never
                    // read, and text is shown only in the peek (the
                    // tooltip), so the chip's width never follows content.
                    text: pasteButton.restLabel
                        ? UiStrings.tr(pasteButton.restLabel.id, root.uiLang,
                            pasteButton.restLabel.args)
                        : ""
                    // PlainText, always (the security audit): AutoText
                    // renders rich clipboard content — a text/plain
                    // payload with a remote <img> made the preview issue
                    // a network request. A preview displays data; it
                    // never interprets it.
                    textFormat: Text.PlainText
                    color: pasteArea.containsMouse && root.pasteEnabled
                        ? tokens.accent : tokens.foreground
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBodySmall
                    elide: Text.ElideRight
                    wrapMode: Text.NoWrap
                    maximumLineCount: 1
                }

                // Drawn clipboard, not a font glyph: the header's other
                // icons are unicode, but a clipboard is not reliably in
                // the theme font and must not blank.
                Item {
                    id: pasteGlyph
                    visible: root.clipboardKind === "other"
                    anchors { centerIn: parent }
                    width: tokens.space(14)
                    height: tokens.space(16)

                    Rectangle {
                        anchors { horizontalCenter: parent.horizontalCenter }
                        y: parent.height * 0.16
                        width: parent.width * 0.72
                        height: parent.height * 0.78
                        radius: Math.max(1, tokens.space(2))
                        color: "#00000000"
                        border.color: pasteArea.containsMouse && root.pasteEnabled
                            ? tokens.accent : tokens.foreground
                        border.width: tokens.normalBorderWidth
                        // Document lines inside the board so it unmistakably
                        // reads as a clipboard rather than a battery icon.
                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            y: Math.round(parent.height * 0.36)
                            width: Math.max(4, Math.round(parent.width * 0.52))
                            height: Math.max(1, tokens.normalBorderWidth)
                            color: pasteArea.pressed && root.pasteEnabled
                                ? tokens.background
                                : pasteArea.containsMouse && root.pasteEnabled
                                    ? tokens.accent : tokens.foreground
                        }
                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            y: Math.round(parent.height * 0.62)
                            width: Math.max(3, Math.round(parent.width * 0.40))
                            height: Math.max(1, tokens.normalBorderWidth)
                            color: pasteArea.pressed && root.pasteEnabled
                                ? tokens.background
                                : pasteArea.containsMouse && root.pasteEnabled
                                    ? tokens.accent : tokens.foreground
                        }
                    }
                    Rectangle {
                        anchors { horizontalCenter: parent.horizontalCenter }
                        y: 0
                        width: parent.width * 0.46
                        height: parent.height * 0.28
                        radius: Math.max(1, tokens.space(1))
                        color: pasteArea.containsMouse && root.pasteEnabled
                            ? tokens.accent : tokens.foreground
                    }
                }

                ChromeChip {
                    id: pasteArea
                    text: UiStrings.tr("access.paste", root.uiLang)
                    // The peek's text while it lasts, the chip's name before
                    // the read lands (and for every other kind).
                    tooltipText: root.chip.peek !== "" ? root.chip.peek
                        : UiStrings.tr("tooltip.paste", root.uiLang)
                    grow: root.chromeHitGrow30
                    enabled: root.pasteEnabled
                    hoverShows: root.inputAfford.tooltipHoverShows
                    // Deliberately excluded from dwell: hovering the paste chip
                    // invites peeking the clipboard preview and must never
                    // unexpectedly paste potentially sensitive text (decisions §128).
                    dwellActive: false
                    // On touch a hold peeks and releasing it pastes nothing;
                    // in mouse mode hover peeks and a long press still pastes.
                    readonly property bool holdPeeks: !root.inputAfford.tooltipHoverShows
                    holdActsOnRelease: !holdPeeks
                    onHoldStarted: if (holdPeeks) root.startClipboardPeek()
                    onHoldEnded: if (holdPeeks) root.endClipboardPeek()
                    onSourceObserved: function (source) { root.observePointerSource(source) }
                    // The mouse peek: while the pointer rests on the chip.
                    // Always end on leave so switching from mouse to touch
                    // mid-hover never leaves a stale peek open.
                    onContainsMouseChanged: {
                        if (!containsMouse) {
                            root.endClipboardPeek()
                            return
                        }
                        if (root.inputAfford.tooltipHoverShows)
                            root.startClipboardPeek()
                    }
                    onActivated: function (source) {
                        root.observePointerSource(source)
                        root.pasteCurrentContent()
                    }
                }
            }

            // The >=3-layout chooser, card-local like the paste
            // chip so its z outranks keys and bar. The catch area underneath
            // eats the everywhere-outside click — the same contract the
            // settings popover keeps with its own layer.
            MouseArea {
                anchors { fill: parent }
                enabled: languageMenu.opened
                z: 39
                onClicked: languageMenu.close()
            }

            Rectangle {
                id: languageMenu
                property bool opened: false
                property var entries: []
                property real anchorX: 0
                function open() {
                    // Rebuilt from live state every time: a configure that
                    // ran while it stood closed must not leave a stale list,
                    // and the active flag is the group at open time.
                    rowWidth = tokens.space(110)
                    langFlickable.contentY = 0
                    entries = LanguageControl.menuEntries(
                        keyboard.layoutCodes, keyboard.layoutTitles,
                        keyboard.groupCursor)
                    anchorX = langCtl.mapToItem(card, 0, 0).x
                    opened = true
                }
                function close() { opened = false }

                visible: opened && root.opened
                z: 40
                x: Math.max(keyboard.cellGap,
                    Math.min(anchorX, parent.width - width - keyboard.cellGap))
                // Drops INTO the card over the grid, under the bar — the
                // settings popover's own pattern. Anything placed above the
                // chip is outside the card, and the panel window's input
                // mask is the card rect: docked, a menu up there renders
                // off-surface and vanishes; floating, it renders but sits
                // outside the mask, so its rows cannot even be clicked.
                y: dragBar.height + keyboard.cellGap
                // Precompute full-width row width from the longest label so
                // every row fills the menu edge-to-edge with no dead clicks,
                // clamped to the card width so long names never overflow.
                property real rowWidth: tokens.space(110)
                readonly property real rowHeight: InputProfile.touchTarget(
                    tokens.space(32),
                    root.inputAfford.minChromeTargetPx > 0 ? tokens.space(44) : 0)
                width: Math.min(rowWidth + keyboard.cellGap * 4,
                    Math.max(tokens.space(110), parent.width - keyboard.cellGap * 2))
                readonly property real maxCardRoom: Math.max(rowHeight,
                    card.height - y - keyboard.cellGap * 3)
                height: Math.min(menuList.childrenRect.height,
                    Math.min(rowHeight * 6 + Math.round(keyboard.cellGap * 2.5),
                        maxCardRoom))
                    + keyboard.cellGap * 2
                radius: tokens.cornerRadius
                color: tokens.popupsBackground
                border.color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                border.width: tokens.normalBorderWidth

                Flickable {
                    id: langFlickable
                    anchors {
                        fill: parent
                        leftMargin: keyboard.cellGap * 2
                        rightMargin: keyboard.cellGap * 2
                        topMargin: keyboard.cellGap
                        bottomMargin: keyboard.cellGap
                    }
                    clip: true
                    contentWidth: width
                    contentHeight: menuList.height
                    interactive: contentHeight > height

                    Column {
                        id: menuList
                        width: parent.width
                        spacing: keyboard.cellGap / 2

                        Repeater {
                            model: languageMenu.entries
                            Rectangle {
                                property var entry: modelData
                                // Live, not the flag baked at open(): the group
                                // can move while the menu stands — a physical
                                // switch, a shell widget — and both the armed
                                // row and the click guard must follow the seat,
                                // not the moment the menu opened.
                                property bool current: entry.group
                                    === keyboard.groupCursor
                                width: menuList.width
                                height: languageMenu.rowHeight
                                radius: tokens.cornerRadius
                                // The current group reads as armed: accent fill,
                                // knocked-out text — the locked-modifier idiom.
                                color: current ? tokens.accent
                                    : menuRowHit.containsMouse
                                        ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                                        : "transparent"
                                MouseArea {
                                    id: menuRowHit
                                    anchors { fill: parent }
                                    hoverEnabled: true
                                    Accessible.role: Accessible.Button
                                    Accessible.name: current
                                        ? UiStrings.tr("access.currentLayout",
                                            root.uiLang, [entry.title])
                                        : UiStrings.tr("access.switchTo",
                                            root.uiLang, [entry.title])
                                    onPressed: function (mouse) {
                                        menuRowDwell.latch()
                                        root.observePointerSource(mouse.source)
                                    }
                                    onClicked: function (mouse) {
                                        root.observePointerSource(mouse.source)
                                        languageMenu.close()
                                        if (!current)
                                            keyboard.switchToGroup(entry.group)
                                    }
                                }
                                DwellTrigger {
                                    id: menuRowDwell
                                    active: root.chromeDwellActive && languageMenu.opened
                                    hovered: menuRowHit.containsMouse
                                    canTrigger: !menuRowHit.pressed
                                    delayMs: root.dwellDelayMs
                                    accentColor: current ? tokens.background : tokens.accent
                                    onTriggered: {
                                        languageMenu.close()
                                        if (!current)
                                            keyboard.switchToGroup(entry.group)
                                    }
                                }
                                Text {
                                    id: menuRowLabel
                                    anchors {
                                        verticalCenter: parent.verticalCenter
                                        left: parent.left
                                        leftMargin: keyboard.cellGap
                                        right: parent.right
                                        rightMargin: keyboard.cellGap
                                    }
                                    text: entry.title
                                    elide: Text.ElideRight
                                    color: current ? tokens.background
                                        : tokens.foreground
                                    font.family: tokens.fontFamily
                                    font.pixelSize: tokens.fontBodySmall
                                    font.bold: current
                                    function growMenu() {
                                        var needed = Math.ceil(implicitWidth + keyboard.cellGap * 3)
                                        if (needed > languageMenu.rowWidth)
                                            languageMenu.rowWidth = needed
                                    }
                                    Component.onCompleted: growMenu()
                                    onImplicitWidthChanged: growMenu()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // One settings overlay: separate PanelWindows for the popover/editor
    // fail to remap after the first hide (gear opens once, then needs a
    // shell restart), so this window stays mapped while the keyboard is
    // open; the mask is
    // empty until settings open, then leftover ∪ the card so Custom on
    // the band still receives clicks without a bounding-box over keys.
    PanelWindow {
        id: settingsLayer
        visible: root.opened && root.placed
            && (root.panelPainted || settingsSurfaces.overlayOpen)
        screen: panel.screen
        color: "#00000000"
        anchors { top: true; bottom: true; left: true; right: true }
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "io.github.vladkarok.oskar.settings"
        WlrLayershell.layer: WlrLayer.Overlay
        // Two sanctioned exceptions, never at once: a colour field being
        // typed and the armed emoji search.
        // Each primes Exclusive for 75 ms to acquire the compositor's
        // focus, then settles OnDemand; every other state — disarmed
        // search, closed page, unedited colours — is None, so every
        // disarm path (the activewindow watcher, a delivered pick, the
        // Esc caps, physical Escape, page close) restores the
        // never-takes-focus contract by binding, not by bookkeeping.
        // Hex editing wins the tie: opening it disarms the search.
        WlrLayershell.keyboardFocus: settingsSurfaces.focusMode === "on-demand"
            ? WlrKeyboardFocus.OnDemand
            : settingsSurfaces.focusMode === "exclusive"
                ? WlrKeyboardFocus.Exclusive
                : WlrKeyboardFocus.None

        // A resize of the overlay (a screen change) is one of the facts
        // the emoji page's placement re-derives from — the remembered
        // centre clamps into whatever the current visible area is.
        onWidthChanged: root.applyEmojiPosition()
        onHeightChanged: root.applyEmojiPosition()

        // The settings content itself — the leftover geometry engine,
        // the input mask, the everywhere-outside dismiss area, the
        // settings popover and the custom colour editor — lives in
        // SettingsLayer.qml. This
        // window keeps what only a window can hold: the surface flags,
        // the focus contract above, and the mask binding below, fed
        // from the component. The emoji page and the two focus sinks
        // stay direct children here: the page is not a settings
        // surface (it keeps z: 1 over the host's z: 0 base, exactly as
        // it stood over the dismiss area), and the sinks are
        // endHexEdit's parking spots.
        mask: settingsLayerHost.inputMask

        SettingsLayer {
            id: settingsLayerHost
            anchors.fill: parent
            z: 0
            barPosition: (root.activeBar && root.activeBar.position)
                ? String(root.activeBar.position) : "top"
            barHidden: !!(root.activeBar && root.activeBar.barHidden)
            barSize: {
                var bar = root.activeBar
                if (bar) {
                    if (typeof bar.barSizeFor === "function" && panel.screen)
                        return bar.barSizeFor(panel.screen.name)
                    if (bar.barSize > 0) return bar.barSize
                }
                return chromeTokens.barHeight
            }
            onOverlayBoxChanged: root.applyEmojiPosition()
            settings: settingsFacade
            surfaces: settingsSurfaces
            tokens: tokens
            chrome: chromeTokens
            card: card
            emojiPage: emojiPage
        }

        Item {
            id: popoverFocusSink
            width: 0
            height: 0
        }

        Item {
            id: editorFocusSink
            width: 0
            height: 0
        }

        // The panel's own emoji page, hosted by the
        // same leftover-centre mechanism as the card and the editor. The
        // keyboard underneath stays live — the page rides the overlay
        // window, never the key grid.
        EmojiPage {
            id: emojiPage
            tokens: tokens
            surfaces: settingsSurfaces
            wlClipboardMissing: clipboardHost.wlClipboardMissing
            pageSize: root.emojiPageSize
            usageRecords: root.emojiUsage
            skinTone: root.emojiSkinTone
            layoutCode: keyboard.activeLayoutCode
            tooltipHoverShows: root.inputAfford.tooltipHoverShows === true
            minTargetPx: root.inputAfford.minChromeTargetPx || 0
            dwellActive: root.chromeDwellActive
            dwellDelayMs: root.dwellDelayMs
            uiLang: root.uiLang
            hostWidth: settingsLayerHost.leftoverBox.w
            hostHeight: settingsLayerHost.leftoverBox.h
            fullOverlayHeight: settingsLayerHost.overlayBox.h
            // Placement is the panel's (applyEmojiPosition) — x/y are
            // written, never bound, because a strip drag would destroy
            // any binding (the card's own lesson). The drag's clamp is
            // the LAYER below the top bar, not the leftover: free placement
            // may cover the keyboard band.
            dragEnabled: root.emojiDrag
            dragBounds: settingsLayerHost.overlayBox
            onDragSettled: root.rememberEmojiPosition()
            onWidthChanged: root.applyEmojiPosition()
            onHeightChanged: root.applyEmojiPosition()
            z: 1
            visible: root.emojiOpen
            searchArmed: settingsSurfaces.emojiSearchArmed
            onSearchArmRequested: {
                settingsSurfaces.armEmojiSearch()
                keyboard.setMainPage()
            }
            onSearchDisarmRequested: settingsSurfaces.disarmEmojiSearch(false)
            // The page's presses join the input-profile
            // observation, the caps' and the header chips' own rule.
            onPointerSourceObserved: function (source) {
                root.observePointerSource(source)
            }
            onEmojiChosen: function (entry, applyTone) {
                var delivered = applyTone
                    ? EmojiGrid.entryForTone(entry, root.emojiSkinTone,
                        EmojiGrid.allEntries()) : entry
                if (root.emojiSearchActive) settingsSurfaces.disarmEmojiSearch(false)
                clipboardHost.requestEmojiPick(delivered.emoji, root.focusedClientClass(),
                    settingsSurfaces.emojiArmSeq)
            }
            onSkinToneChosen: function (tone) { root.chooseEmojiSkinTone(tone) }
            onDismissed: settingsSurfaces.closeEmoji()
            // Escape from the search TextInput, or routed physical typing on
            // Qt < 6.12.1 where TextInput stays read-only.
            onPhysicalSearchInput: function (action, text) {
                root.applyEmojiSearchInput(action, text)
            }
        }
    }
}
