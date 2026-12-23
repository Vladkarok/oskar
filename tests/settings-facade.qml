// The settings interface the settings surfaces consume: SettingsFacade.qml,
// instantiated with injected config facts and resolved colours, the way
// Panel.qml feeds it. The commit path is played by this suite: a request
// is published back as the override map and re-applied, which is what
// the panel's commitOverrides does before it saves. Nothing here loads
// the popover; the surfaces' wiring to this interface is read, not run.
import QtQuick
import ".."
import "../Config.js" as Config
import "../OverlayState.js" as OverlayState
import "harness.js" as T

QtObject {
    id: suite

    property var commits: []
    property var events: []

    property SettingsFacade facade: SettingsFacade {
        keyBackground: "#112233"
        controlKeyBackground: "#101820"
        panelBackground: "#445566"
        textColor: "#ffffff"
        accentColor: "#ff8800"
        borderColor: "#80aabbcc"
        layoutCodes: ["us", "ua"]
        activeLayoutCode: "ua"
        onCommitRequested: function (next) {
            suite.commits.push(next)
            suite.events.push("commit")
            suite.facade.overrides = next
            suite.facade.apply()
        }
        onModeMoved: suite.events.push("moved:" + suite.facade.mode)
    }

    property SettingsSurfaces surfaces: SettingsSurfaces {
        settings: suite.facade
        onHexEditBeginning: suite.events.push("disarm")
        onFocusParkRequested: function (inEditor) {
            suite.events.push(inEditor ? "park:editor" : "park:popover")
        }
        onArmFocusPrimeRequested: suite.events.push("prime:arm")
        onStopFocusPrimeRequested: suite.events.push("prime:stop")
        onClearEmojiQueryRequested: suite.events.push("emoji:clear")
        onDisarmResetAllRequested: suite.events.push("resetAll:disarm")
        onCloseLanguageMenuRequested: suite.events.push("langMenu:close")
    }

    function reset(overrides, error) {
        commits = []
        events = []
        surfaces.overlay = OverlayState.initial()
        facade.configurationError = error || ""
        facade.overrides = overrides || {}
        facade.apply()
    }

    Component.onCompleted: {
        var f = suite.facade
        var defaults = Config.maintainerDefaults()

        T.test("apply publishes the merged effective values", function () {
            suite.reset({ mode: "floating", sound: true, dwellDelayMs: 900,
                followTheme: false, uiLanguage: "en" })
            T.equal(f.mode, "floating")
            T.equal(f.sound, true)
            T.equal(f.dwellDelayMs, 900)
            T.equal(f.followTheme, false)
            T.equal(f.uiLang, "en")
            T.equal(f.sizePreset, defaults.sizePreset)
            suite.reset({})
            T.equal(f.mode, defaults.mode)
            T.equal(f.followTheme, defaults.followTheme)
            T.equal(f.uiLang, "uk")
        })

        T.test("apply reports what the panel's tail acts on", function () {
            suite.reset({ sound: false, followTheme: true })
            var step = f.apply()
            T.deepEqual(step, { soundChanged: false, wasFollowing: true })
            f.overrides = { sound: true, followTheme: false }
            step = f.apply()
            T.deepEqual(step, { soundChanged: true, wasFollowing: true })
            T.equal(f.followTheme, false)
        })

        T.test("effectiveColor is the one field-to-colour mapping", function () {
            T.equal(Config.toHex(f.effectiveColor("keyBackground")), "#112233")
            T.equal(Config.toHex(f.effectiveColor("controlKeyBackground")), "#101820")
            T.equal(Config.toHex(f.effectiveColor("panelBackground")), "#445566")
            T.equal(Config.toHex(f.effectiveColor("textColor")), "#ffffff")
            T.equal(Config.toHex(f.effectiveColor("accentColor")), "#ff8800")
            T.equal(Config.toHex(f.effectiveColor("borderColor")), "#80aabbcc")
            T.equal(f.effectiveColor("noSuchField"), "transparent")
        })

        T.test("rowHex follows Config.rowHex over the effective colour", function () {
            suite.reset({ followTheme: false, keyBackground: "#abcdef" })
            T.deepEqual(f.rowHex("keyBackground"),
                Config.rowHex({ followTheme: false, keyBackground: "#abcdef" },
                    "keyBackground", false, "#112233"))
            T.deepEqual(f.rowHex("textColor"),
                Config.rowHex({ followTheme: false, keyBackground: "#abcdef" },
                    "textColor", false, "#ffffff"))
            suite.reset({})
            T.deepEqual(f.rowHex("accentColor"),
                Config.rowHex({}, "accentColor", defaults.followTheme, "#ff8800"))
        })

        T.test("setOverride commits the next sparse map once", function () {
            suite.reset({})
            f.setOverride("sound", true)
            T.equal(suite.commits.length, 1)
            T.deepEqual(suite.commits[0],
                Config.withOverride({}, "sound", true, defaults.followTheme))
            T.equal(f.sound, true)
        })

        T.test("clearOverride drops one key and refuses a key it does not own", function () {
            suite.reset({ sound: true, mode: "floating" })
            f.clearOverride("noSuchKey")
            T.equal(suite.commits.length, 0)
            f.clearOverride("sound")
            T.equal(suite.commits.length, 1)
            T.deepEqual(suite.commits[0], { mode: "floating" })
            T.equal(f.sound, defaults.sound)
        })

        T.test("clearAll commits the empty map", function () {
            suite.reset({ sound: true, mode: "floating" })
            f.clearAll()
            T.deepEqual(suite.commits, [{}])
            T.equal(f.mode, defaults.mode)
        })

        T.test("resetOffered is Config.resetOffered over the live map", function () {
            suite.reset({ sound: !defaults.sound, followTheme: false })
            T.equal(f.resetOffered("sound"),
                Config.resetOffered(f.overrides, "sound", false, defaults))
            T.equal(f.resetOffered("sound"), true)
            T.equal(f.resetOffered("mode"), false)
        })

        T.test("a malformed external edit stands every writer down", function () {
            suite.reset({ sound: true }, "bad json")
            T.equal(f.healthy, false)
            f.setOverride("mode", "floating")
            f.clearOverride("sound")
            f.clearAll()
            f.setSuperMark("❖")
            f.setMode("floating")
            f.chooseSizePreset("x-large")
            T.equal(suite.commits.length, 0)
            T.equal(f.mode, defaults.mode)
            T.equal(f.sizePreset, defaults.sizePreset)
            suite.reset({}, "")
            T.equal(f.healthy, true)
        })

        T.test("setMode moves before it commits, and a standing mode is a no-op", function () {
            suite.reset({})
            var other = defaults.mode === "docked" ? "floating" : "docked"
            f.setMode(defaults.mode)
            T.deepEqual(suite.events, [])
            f.setMode(other)
            T.deepEqual(suite.events, ["moved:" + other, "commit"])
            T.equal(suite.commits[0].mode, other)
        })

        T.test("chooseSizePreset and setSuperMark write only a change", function () {
            suite.reset({})
            f.chooseSizePreset(defaults.sizePreset)
            f.setSuperMark(defaults.superMark)
            T.equal(suite.commits.length, 0)
            f.chooseSizePreset("x-large")
            T.equal(f.sizePreset, "x-large")
            T.equal(suite.commits[0].sizePreset, "x-large")
        })

        T.test("the language row shows a representable override, else auto", function () {
            suite.reset({ uiLanguage: "uk" })
            T.equal(f.uiLanguageDisplay, "uk")
            suite.reset({ uiLanguage: "ru" })
            T.equal(f.uiLanguageDisplay, "auto")
        })

        var u = suite.surfaces

        T.test("surfaces: a hex entry disarms the search first, arms focus prime, and parks focus", function () {
            suite.reset({})
            u.qtClipboardSafe = false
            u.beginHexEdit("textColor")
            T.deepEqual(suite.events, [])
            T.equal(u.hexEditing, false)
            T.equal(u.focusMode, "none")
            u.qtClipboardSafe = true
            u.beginHexEdit("textColor")
            T.deepEqual(suite.events, ["disarm", "prime:arm"])
            T.equal(u.hexEditing, true)
            T.equal(u.hexEditField, "textColor")
            T.equal(u.focusMode, "exclusive")
            u.focusPrimeFired()
            T.equal(u.focusMode, "on-demand")
            u.endHexEdit()
            T.equal(u.hexEditing, false)
            T.equal(u.hexEditField, "")
            T.equal(u.focusMode, "none")
            T.deepEqual(suite.events, ["disarm", "prime:arm", "park:popover", "prime:stop"])
        })

        T.test("surfaces: the custom editor snapshots the effective colour and closes through the hex release", function () {
            suite.reset({})
            u.qtClipboardSafe = true
            u.openCustomEditor("accentColor", "Accent")
            T.equal(u.customEditorField, "accentColor")
            T.equal(u.customEditorLabel, "Accent")
            T.equal(Config.toHex(u.customEditorOldColor), "#ff8800")
            u.beginHexEdit("accentColor")
            suite.events = []
            u.openCustomEditor("textColor", "Text")
            T.deepEqual(suite.events, ["park:editor", "prime:stop"])
            T.equal(u.hexEditing, false)
            T.equal(u.customEditorField, "textColor")
            T.equal(Config.toHex(u.customEditorOldColor), "#ffffff")
            u.closeCustomEditor()
            T.equal(u.customEditorField, "")
            T.equal(u.customEditorLabel, "")
        })

        T.test("surfaces: no editor opens over a malformed external edit", function () {
            suite.reset({}, "bad json")
            u.openCustomEditor("accentColor", "Accent")
            T.equal(u.customEditorField, "")
            suite.reset({}, "")
        })

        T.test("overlay coordination: mutual exclusion, solo emoji mask, click-to-arm search, Escape-twice, dismiss precedence, panel close", function () {
            suite.reset({})
            // Opening emoji page gives solo non-modal mask WITHOUT stealing focus (decisions §52).
            u.toggleEmoji()
            T.equal(u.emojiOpen, true)
            T.equal(u.emojiSearchActive, false)
            T.equal(u.overlayOpen, true)
            T.equal(u.emojiPageSolo, true)
            T.equal(u.focusMode, "none")

            // Clicking the search field arms search, activates the input shield,
            // and starts the focus prime.
            T.equal(u.emojiShield, false)
            u.armEmojiSearch()
            T.equal(u.emojiSearchActive, true)
            T.equal(u.emojiShield, true)
            T.equal(u.focusMode, "exclusive")
            u.focusPrimeFired()
            T.equal(u.focusMode, "on-demand")

            // Clicking the shield backdrop disarms search and releases focus
            // WITHOUT closing the emoji page.
            suite.events = []
            u.backdropClick()
            T.equal(u.emojiOpen, true)
            T.equal(u.emojiSearchActive, false)
            T.equal(u.emojiShield, false)
            T.equal(u.focusMode, "none")
            T.deepEqual(suite.events, ["park:popover", "prime:stop"])

            // Re-arm to verify Escape-twice behaviour still holds.
            u.armEmojiSearch()
            u.focusPrimeFired()
            T.equal(u.emojiShield, true)

            // First Escape disarms search, clears query & parks focus (page stays open, focus None).
            suite.events = []
            u.escapeEmoji()
            T.equal(u.emojiOpen, true)
            T.equal(u.emojiSearchActive, false)
            T.equal(u.emojiShield, false)
            T.equal(u.focusMode, "none")
            T.deepEqual(suite.events, ["emoji:clear", "park:popover", "prime:stop"])

            // Second Escape closes the emoji page.
            u.escapeEmoji()
            T.equal(u.emojiOpen, false)
            T.equal(u.overlayOpen, false)

            // Escape while disarmed closes the emoji page in one press.
            u.toggleEmoji()
            T.equal(u.emojiOpen, true)
            u.escapeEmoji()
            T.equal(u.emojiOpen, false)

            // Gear opens popover and closes emoji + clears armed flag + language menu.
            u.toggleEmoji()
            u.armEmojiSearch()
            T.equal(u.emojiSearchArmed, true)
            suite.events = []
            u.toggleGear()
            T.equal(u.emojiOpen, false)
            T.equal(u.emojiSearchArmed, false)
            T.equal(u.popoverOpen, true)
            T.equal(u.emojiPageSolo, false)
            T.equal(suite.events.indexOf("langMenu:close") >= 0, true)
            T.equal(suite.events.indexOf("park:popover") >= 0, true)

            // Outside click (via backdropClick) with custom editor open closes ONLY the editor, keeping popover.
            u.openCustomEditor("accentColor", "Accent")
            T.equal(u.emojiShield, false)
            u.backdropClick()
            T.equal(u.customEditorField, "")
            T.equal(u.popoverOpen, true)
            // Next outside click closes popover.
            u.backdropClick()
            T.equal(u.popoverOpen, false)
            T.equal(u.overlayOpen, false)

            // Panel close tears down every open surface and disarms reset-all + language menu.
            u.toggleGear()
            u.openCustomEditor("textColor", "Text")
            u.beginHexEdit("textColor")
            suite.events = []
            u.panelClosed()
            T.equal(u.overlayOpen, false)
            T.equal(u.hexEditing, false)
            T.equal(u.focusMode, "none")
            T.equal(suite.events.indexOf("resetAll:disarm") >= 0, true)
            T.equal(suite.events.indexOf("langMenu:close") >= 0, true)
        })

        T.test("a settled emoji pick releases the search and keeps the query; Escape clears it", function () {
            suite.reset({})
            u.toggleEmoji()
            u.armEmojiSearch()
            u.focusPrimeFired()

            suite.events = []
            u.emojiPickSettled(u.emojiArmSeq, false)
            T.equal(u.emojiOpen, true)
            T.equal(u.emojiSearchArmed, false)
            T.equal(u.focusMode, "none")
            T.deepEqual(suite.events, ["park:popover", "prime:stop"])

            // The panel disarms before it delivers, so a pick usually
            // settles on an already released search: nothing left to do.
            suite.events = []
            u.emojiPickSettled(u.emojiArmSeq, false)
            T.equal(u.emojiOpen, true)
            T.deepEqual(suite.events, [])

            u.armEmojiSearch()
            suite.events = []
            u.escapeEmoji()
            T.equal(u.emojiOpen, true)
            T.equal(suite.events.indexOf("emoji:clear") >= 0, true)
        })

        T.test("a pick settling after the search was armed again leaves that search alone", function () {
            [false, true].forEach(function (closeAfterPick) {
                suite.reset({})
                u.toggleEmoji()
                u.armEmojiSearch()
                var pickSeq = u.beginEmojiPick()
                u.armEmojiSearch()
                u.focusPrimeFired()

                suite.events = []
                u.emojiPickSettled(pickSeq, closeAfterPick)
                T.equal(u.emojiOpen, true, "page, close " + closeAfterPick)
                T.equal(u.emojiSearchArmed, true, "search, close " + closeAfterPick)
                T.equal(u.focusMode, "on-demand", "focus, close " + closeAfterPick)
                T.deepEqual(suite.events, [])

                // The page closed and opened again in between is no different.
                u.toggleEmoji()
                u.toggleEmoji()
                u.armEmojiSearch()
                u.emojiPickSettled(pickSeq, closeAfterPick)
                T.equal(u.emojiSearchActive, true, "reopened, close " + closeAfterPick)
            })
        })

        T.test("queued picks settle against the search each was made from", function () {
            suite.reset({})
            u.toggleEmoji()
            u.armEmojiSearch()
            var first = u.beginEmojiPick()
            u.armEmojiSearch()
            var second = u.emojiArmSeq
            T.equal(second !== first, true, "each arming is its own")
            u.emojiPickSettled(first, true)
            T.equal(u.emojiSearchActive, true)
            u.emojiPickSettled(second, false)
            T.equal(u.emojiSearchActive, false)
            T.equal(u.emojiOpen, true)
        })

        T.test("close after pick closes the page unless a newer search is armed", function () {
            suite.reset({})
            u.toggleEmoji()
            u.armEmojiSearch()
            suite.events = []
            u.emojiPickSettled(u.emojiArmSeq, true)
            T.equal(u.emojiOpen, false)
            T.equal(u.emojiSearchArmed, false)
            T.deepEqual(suite.events, ["park:popover", "prime:stop"])

            // Armed again and let go again: no search left to protect.
            u.toggleEmoji()
            u.armEmojiSearch()
            var pickSeq = u.beginEmojiPick()
            u.armEmojiSearch()
            u.disarmEmojiSearch(false)
            u.emojiPickSettled(pickSeq, true)
            T.equal(u.emojiOpen, false)

            // A pick from the browsed grid, no search ever armed for it.
            u.toggleEmoji()
            u.emojiPickSettled(u.emojiArmSeq, true)
            T.equal(u.emojiOpen, false)
        })

        T.test("overlay: a hex release ends the edit and drops item focus so hide cannot recapture keys", function () {
            // Ending the typed-hex exception returns the surface to
            // WlrKeyboardFocus.None and leaves no focused TextInput.
            // Custom/Cancel/outside clicks are dismissals too.
            // A hide that still leaves a hex field focused hands Qt focus
            // to a row field (beginHexEdit recaptures OSK keys) or keeps
            // the caret after the pad is gone (letters go to the last app).
            T.deepEqual(OverlayState.hexEditRelease(), {
                hexEditing: false,
                hexEditField: "",
                dropItemFocus: true
            })
        })

        T.test("overlay: a second colour square retargets the editor only through a close", function () {
            // A draft belongs to the field it was made for: an editor open
            // for another field closes (discarding the draft) before it
            // reopens, so Apply can never write one field's draft to another.
            T.equal(OverlayState.customEditorClosesFirst("", "accentColor"), false)
            T.equal(OverlayState.customEditorClosesFirst("keyBackground", "accentColor"), true)
            T.equal(OverlayState.customEditorClosesFirst("accentColor", "accentColor"), false)
        })

        T.test("overlay: beginEmojiPick releases an armed search and keeps its generation", function () {
            var open = OverlayState.toggleEmoji(OverlayState.initial()).state
            var armed = OverlayState.armEmojiSearch(open).state
            var before = JSON.stringify(armed)
            var out = OverlayState.beginEmojiPick(armed)
            T.equal(out.state.emojiOpen, true)
            T.equal(out.state.emojiSearchArmed, false)
            T.equal(out.state.emojiArmSeq, armed.emojiArmSeq)
            T.equal(out.state.focusOwner, "none")
            // No clearEmojiQuery: the tile under the pointer must stand.
            T.deepEqual(out.actions, [{ op: "parkFocus", inEditor: false },
                { op: "stopFocusPrime" }])
            T.equal(JSON.stringify(armed), before, "the input state is not mutated")

            // Browsed grid, nothing armed: nothing to release.
            out = OverlayState.beginEmojiPick(open)
            T.equal(out.state, open)
            T.deepEqual(out.actions, [])
        })

        T.test("surfaces: beginEmojiPick returns the generation emojiPickSettled expects", function () {
            suite.reset({})
            u.toggleEmoji()
            T.equal(u.beginEmojiPick(), 0, "a browsed pick, never armed")
            T.deepEqual(suite.events, [])

            u.armEmojiSearch()
            u.focusPrimeFired()
            suite.events = []
            var first = u.beginEmojiPick()
            T.equal(first, u.emojiArmSeq)
            T.equal(u.emojiSearchArmed, false)
            T.equal(u.emojiOpen, true)
            T.equal(u.focusMode, "none")
            T.deepEqual(suite.events, ["park:popover", "prime:stop"])

            // A second pick before the first settles is of the same arming.
            suite.events = []
            T.equal(u.beginEmojiPick(), first)
            T.deepEqual(suite.events, [])

            // Armed again: the late settle spares it, its own pick does not.
            u.armEmojiSearch()
            u.emojiPickSettled(first, true)
            T.equal(u.emojiSearchActive, true)
            var second = u.beginEmojiPick()
            T.equal(second !== first, true)
            u.emojiPickSettled(second, true)
            T.equal(u.emojiOpen, false)
        })

        T.test("custom colour editor snapshots oldColor before notifying open and cycles through empty when switching fields", function () {
            suite.reset({})
            f.keyBackground = "#112233"
            f.panelBackground = "#445566"
            var seen = []
            var spy = function () {
                seen.push({
                    field: u.customEditorField,
                    oldColor: Config.toHex(u.customEditorOldColor)
                })
            }
            u.customEditorFieldChanged.connect(spy)
            try {
                u.openCustomEditor("keyBackground", "Key")
                T.deepEqual(seen, [{ field: "keyBackground", oldColor: "#112233" }],
                    "oldColor must already be snapshotted when customEditorField opens")

                seen = []
                u.openCustomEditor("panelBackground", "Panel")
                T.deepEqual(seen, [
                    { field: "", oldColor: "#112233" },
                    { field: "panelBackground", oldColor: "#445566" }
                ], "switching fields must cycle through closed first, then snapshot the new field")
            } finally {
                u.customEditorFieldChanged.disconnect(spy)
            }

            // openPopover closes emoji and opens popover.
            u.closeCustomEditor()
            u.toggleEmoji()
            T.equal(u.emojiOpen, true)
            u.openPopover()
            T.equal(u.emojiOpen, false)
            T.equal(u.popoverOpen, true)

            // Opening emoji while editing a colour field clears hexEditing
            // and parks focus cleanly, leaving emoji search disarmed.
            u.openCustomEditor("keyBackground", "Key")
            u.beginHexEdit("keyBackground")
            suite.events = []
            u.toggleEmoji()
            u.endHexEdit()
            T.equal(u.emojiOpen, true)
            T.equal(u.emojiSearchActive, false)
            T.equal(u.hexEditing, false)
            T.equal(u.customEditorField, "")
            T.equal(u.focusMode, "none")
            T.equal(suite.events.indexOf("park:editor") >= 0, true)
        })

        T.test("custom editor seed preserves translucent override alpha", function () {
            suite.reset({ followTheme: false, keyBackground: "#80204060" })
            f.keyBackground = "#283848"
            u.openCustomEditor("keyBackground", "Key")
            T.equal(Config.toHex(u.customEditorOldColor).toLowerCase(), "#80204060")
        })

        Qt.exit(T.report("settings-facade"))
    }
}
