import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import qs.Commons
import "KeyboardLayout.js" as Layout
import "ModifierReducer.js" as Modifiers
import "HoldColumn.js" as HoldColumn
import "InputProfile.js" as InputProfile
import "CapPress.js" as CapPress
import "KeyboardSession.js" as Session
import "Config.js" as ConfigFile
import "SeatFollow.js" as SeatFollow
import "ChordAcks.js" as ChordAcks
import "HelperReplies.js" as HelperReplies
import "ShareQueue.js" as ShareQueue
import "LanguageControl.js" as LanguageControl

Item {
    id: root
    implicitWidth: grid.implicitWidth + 0
    // Pinned to the taller of the two pages rather than to whichever is on
    // screen. Docked mode reserves this height, so letting it follow the
    // current page would shove every window on the output up and down each time
    // &123 is pressed. The grid is anchored to the bottom, so the command row —
    // modifiers, space, arrows, and the page key itself — stays under the
    // pointer across a switch and the slack appears at the top.
    readonly property int maxPageRows: Math.max(Layout.rows.length,
        Layout.symbolRows("").length)
    implicitHeight: maxPageRows * capRowHeight + (maxPageRows - 1) * cellGap
    signal dismissalAsked()
    // Emitted for every keystroke-shaped press — letters, arrows, modifier
    // clicks, Caps Lock — and never for the panel's own UI actions. The panel
    // plays the key click sound on it.
    signal keyPressed()
    // The ☺ cap was pressed. The panel answers by toggling its own emoji
    // page — the only picker there is; the external-picker machinery this
    // signal once armed is gone.
    signal emojiCapActivated()

    // While the emoji page stands (searchMode, wired from the panel's
    // emojiOpen), the keys feed its search instead of typing to the focused
    // client: one intercepted press arrives here as an action — "char" with
    // the character the cap drew (Layout.charUnderModifiers, so what you see
    // is what the search gets, in every configured layout and group),
    // "backspace", "space", or "escape" from the Esc cap. The panel applies
    // it to the page's query; Escape closes the page. The helper receives
    // nothing for an intercepted press.
    signal searchInput(string action, string text)
    // The panel's emoji-page state, mirrored. Binding, not assignment: the
    // page closing by any route — cap, Escape, leftover click, gear, the
    // panel itself — ends the interception with it.
    property bool searchMode: false
    onSearchModeChanged: {
        // Entering search folds any hold/menu/rest; leaving search folds any
        // in-progress search dwell so a query character never leaks into the
        // focused client window.
        capPressFold(searchMode ? "search" : "rest")
    }

    // ---- the hold column ----
    //
    // A character cap whose keymap position carries extra levels (3-4)
    // defers its typing from mouse-press to mouse-release. The press
    // starts a hold timer and sends NOTHING — no stray character, and no
    // compositor repeat can start, because repeat belongs to a key that
    // went down and a deferred cap never sends a press line
    // before the threshold. A release before the threshold sends the
    // usual press+release pair (one character, today's chord rules,
    // current latches); the threshold firing opens the column menu, and
    // the release after it is spent — nothing was ever down. Caps
    // without a column never enter this state at all. The pure decisions
    // (which levels a position offers, which caps defer) live in
    // HoldColumn.js; the whole press lifecycle — the defer, the
    // threshold, the release, the rest below — is CapPress.js with
    // tests/cap-press.qml, and this is its state, its timers and the
    // chrome.
    //
    // The menu carries its own baked copies of the held cap and delegate,
    // because the grid the delegate lives in can rebuild under a standing
    // menu and the menu's pick must still name the position that was
    // held. Those live in HoldMenu.qml; these two forward its surface
    // under the names the hosted keyboard's integration leg probes
    // (tools/integration/hold_column.py reads holdMenuOpen and
    // holdMenuEntries, and calls pickHoldEntry and closeHoldMenu).
    property var capPress: CapPress.initial()
    readonly property bool capHoldPending: CapPress.holdPending(capPress)
    readonly property bool holdMenuOpen: holdMenu.menuOpen
    readonly property var holdMenuEntries: holdMenu.entries

    // ---- dwell-to-type ----
    //
    // Hover a cap for the configured delay and it types — press+release
    // as one click, exactly the pair a physical press and release of that
    // cap send — and resting PAST the type on a cap whose position
    // carries a hold column opens the hold menu: the menu deadline is
    // the delay plus the hold column's own hold window, one vocabulary. The pure
    // clock (thresholds, which caps dwell at all — the chrome exclusions)
    // is Dwell.js with tests/dwell.qml, driven by CapPress.js; this is
    // the chrome: hover events in, one deadline timer, the returned
    // actions mapped onto the press paths that already exist.
    //
    // Off by default; the panel resolves the setting pair over the
    // maintained defaults and hands both down. A rest in progress dies
    // when either changes — the next hover re-arms with the new value.
    property bool dwellEnabled: false
    property int dwellDelayMs: 800
    onDwellEnabledChanged: if (!dwellEnabled) capPressFold("rest")
    onDwellDelayMsChanged: capPressFold("rest")

    // ---- the input profile ----
    //
    // Which pointer world this keyboard answers as. The panel resolves
    // the setting over the OBSERVATION (InputProfile.resolve — auto flips
    // to touch at the first synthesized press anywhere on the panel, per
    // summon: a hidden panel forgets, dwell enabled guards it off) and
    // hands the effective profile down; the
    // caps report their presses' `source` back so the fact is panel-wide.
    // Everything the profile switches is InputProfile.js's pure table
    // (tests/input-profile.qml): in mouse every value is byte-today; in
    // touch every character cap types on RELEASE with slide-off cancel
    // (37's machinery generalized), dwell never arms, and a sliding
    // finger is never stolen by our own surfaces.
    property string effectiveInputProfile: "mouse"
    signal pointerSourceObserved(var source)
    readonly property var profileAfford: InputProfile.affordances(
        effectiveInputProfile)
    onEffectiveInputProfileChanged: capPressFold("rest")

    // The size preset's multiplier on top of the theme's own scaling.
    // Everything the grid measures in pixels goes through it, so
    // a preset changes the whole keyboard proportionally — key height, gaps and
    // glyphs together — rather than stretching keys into letterboxes.
    property real uiScale: 1.0
    // How much width the panel can actually give the grid. A preset larger than
    // the output shrinks to fit instead of overflowing the card off-screen.
    // Zero means unconstrained (nothing has measured yet).
    property real availableWidth: 0

    // The panel's Theme facade over Omarchy's shared style tokens.
    // Passed in rather than reading `Color`/`Style` here, so that
    // `follow_theme` is decided in one place and the grid cannot end up
    // half-frozen.
    required property Theme theme

    // ---- Design tokens, copied 1:1 from the reference HTML/CSS ----
    readonly property real cellGap: Math.max(1, Math.round(root.theme.spacingMd * uiScale))
    readonly property real capRowHeight: root.theme.space(42) * uiScale
    // Key radius is the facade's resolved 0–24 value at medium, scaled by
    // the size preset so 24 stays a circle at L/XL. Panel
    // radius is a separate pixel control and does not use this.
    readonly property real capCorner: ConfigFile.effectiveKeyRadius(
        root.theme.capCorner, uiScale)
    readonly property real containerMaxWidth: availableWidth > 0
        ? Math.min(root.theme.space(820) * uiScale, availableWidth)
        : root.theme.space(820) * uiScale
    // Rows fill the same total width as the container minus its own
    // padding (which equals the gap), exactly like the CSS container's
    // `padding: var(--gap)` around `.keyboard-grid`.
    readonly property real gridWidthUnits: containerMaxWidth - 2 * cellGap

    // ---- Shared grid pitch ----
    //
    // Every row is laid out on one cell size: a cap spans `w` cells, each
    // `cellPitch` wide including one gap, so its drawn width is
    // `w * cellPitch - cellGap`. This replaces the per-row proportional flex
    // that row sums of 13.95–17.25 units fed, and which rendered command-row
    // keys and arrows about 20% narrower than the letters above them. With
    // every row declared to the same gridUnits — the tables in
    // KeyboardLayout.js, guarded below — columns align across rows by
    // construction, all rows end flush at both edges
    // (`gridUnits * cellPitch - cellGap == gridWidthUnits`), key sizes are
    // uniform between rows the way the Windows 11 touch keyboard's are, and
    // every width being a multiple of 0.5 keeps all rows' vertical gap lines
    // on one half-unit lattice: adjacent rows' gap lines are offset by
    // exactly half a unit, so every gap lands mid-key of the neighbouring
    // rows instead of on top of one.
    readonly property real gridUnits: 15.5
    readonly property real cellPitch: (root.gridWidthUnits + root.cellGap) / root.gridUnits

    // ---- Hit geometry ----
    //
    // The gaps are visual only. A cap is drawn at its own size, but the area
    // that answers the mouse reaches to the midpoint of the gap on every side
    // it shares with a neighbour, so the grid tiles and a click between two
    // caps lands on one of them instead of nowhere. This is a mouse-driven
    // keyboard; a miss costs a correction.
    //
    // Non-overlap is by construction, not by hope, and that is the whole of
    // the design. Neighbours in a row are exactly `cellGap` apart and each
    // claims `cellGap / 2` of it, so the two areas meet on a line and share no
    // area. Rows are `cellGap` apart in the Column and split it the same way,
    // which makes the row bands disjoint in y before the caps inside them are
    // considered at all. So the grid is a partition: a row band, then a column
    // within it. The line itself is not a tie either — `QQuickItem::contains`
    // is half-open, excluding the far edge, so a coordinate exactly on a
    // boundary belongs to the right (or lower) neighbour and to nothing else.
    // Nothing here is decided by stacking order, which is the failure this has
    // to avoid: two areas over one point would pick a winner by sibling order
    // and read as a random wrong character.
    //
    // Hover follows the hit area, so the cap that owns a gap lights up while
    // the pointer is in it. That is the intent, not a side effect: it is how
    // the user sees where the boundary is.
    readonly property real halfGap: cellGap / 2
    // What the outermost caps claim on their outward side. The card's padding
    // around the grid equals the gap (see `gridWidthUnits` above), so this hands the
    // border strip to the caps against it and stops exactly where the card's
    // own chrome starts — the drag bar sits `cellGap` above the top row, so the
    // top row's area meets it rather than stealing from it.
    readonly property real edgeOutset: cellGap

    // The three key fills are the facade's resolved tokens: an explicit key
    // background override pins the resting fill, and hover/press are a
    // modest mix of that resting cap toward the theme foreground either
    // way (Theme.qml owns that derivation and the precedence).
    readonly property color keyBg: root.theme.typingKeyFill
    readonly property color hoverFill: root.theme.keyHoverFill
    readonly property color pressFill: root.theme.keyActiveFill
    readonly property color controlKeyBg: root.theme.controlKeyFill
    readonly property color controlHoverFill: root.theme.controlKeyHoverFill
    readonly property color controlPressFill: root.theme.controlKeyActiveFill
    readonly property color landmarkKeyBg: root.theme.landmarkKeyFill
    readonly property color landmarkHoverFill: root.theme.landmarkKeyHoverFill
    readonly property color landmarkPressFill: root.theme.landmarkKeyActiveFill
    readonly property color capEdge: root.theme.cardBorderColor
    readonly property color landmarkEdge: Util.alpha(root.theme.safeAccentOnPanel, 0.55)
    readonly property color accentColor: Util.alpha(root.theme.safeAccentOnPanel, root.theme.pressedFillAlpha)
    // The three modifier states, told apart by fill weight rather than by two
    // shades of one colour: idle is the ordinary key, latched is
    // an accent tint under a thick accent outline, locked is solid accent with
    // the label knocked out.
    readonly property color latchedFill: root.theme.selectedAccentFill
    readonly property color lockedFill: root.theme.accent
    readonly property color lockedText: root.theme.lockedInk
    // Glyph colour: the facade's resolved text token (override, else the
    // theme's foreground); the dim text is the facade's muted, which steps
    // a custom text colour toward the panel.
    readonly property color inkMain: root.theme.textColor
    readonly property color textDim: root.theme.muted
    // Contrast-floored secondary legend ink for shifted glyphs and hold dots so
    // available secondary symbols stay readable on both dark and light themes.
    readonly property color textSecondary: root.theme.secondaryKeyInk
    readonly property color textHighlightColor: root.theme.textColor
    readonly property string glyphTypeface: root.theme.fontFamily
    readonly property int keyBorderWidth: root.theme.normalBorderWidth
    // Doubled rather than taken straight from focusBorderWidth, which falls
    // back to the normal width on themes that do not set it — a latched
    // outline the same thickness as an idle one is not a distinguishable state.
    readonly property int latchedBorderWidth: Math.max(2 * keyBorderWidth, root.theme.focusBorderWidth)
    readonly property int capGlyphSize: Math.max(1, Math.round(root.theme.fontBody * uiScale))
    readonly property int capGlyphSmall: Math.max(1, Math.round(root.theme.fontBodySmall * uiScale))
    // Super's mark: one arm of the
    // settings choice draws. `superMark` is the effective setting the panel
    // passes in; the pure choice in KeyboardLayout.js names the arm. The
    // Omarchy arm draws U+E900 / family `omarchy`, the same
    // request the bar menu launcher makes, only after the packaged TTF is
    // present, because Qt.fontFamilies(), FontLoader, fontInfo.family and a
    // zero-width paint miss or substitute this private family. A missing
    // font, like an unknown setting string, lands on the word arm: a mark
    // the system cannot render is never a blank cap.
    property string superMark: "word"
    readonly property string superMarkArm: Layout.superMarkArm(
        root.superMark, root.omarchyFontPresent)
    FileView {
        id: omarchyIconFontFile
        path: "/usr/share/fonts/omarchy/omarchy.ttf"
        preload: true
        blockLoading: true
        printErrors: false
        property bool present: false
        onLoaded: present = true
        onLoadFailed: function (error) {
            present = error !== FileViewError.FileNotFound
        }
    }
    readonly property bool omarchyFontPresent: omarchyIconFontFile.present
    readonly property int superLogoSize: Math.max(root.capGlyphSize,
        Math.round(root.capRowHeight * 0.5))

    // Every modifier's idle/latched state, Shift's additional locked state,
    // and Caps' dedicated boolean state, owned by the reducer. The panel
    // draws it; transitions and lines are the module's.
    property var modifierState: Modifiers.initialState()
    // The scalar modifier projections caps read, apart from `modifierState`
    // itself. `modifierState` is a new object on every press and release (its
    // `pending` key moves), so reading it directly re-evaluated modifier-cap
    // bindings twice per typed key; scalar properties notify only on change.
    readonly property bool capsOn: !!modifierState.caps
    readonly property bool fnOn: !!modifierState.fn
    onFnOnChanged: rebuildRowModel()
    readonly property string shiftMod: modifierState.shift
    readonly property string ctrlMod: modifierState.ctrl
    readonly property string altMod: modifierState.alt
    readonly property string altgrMod: modifierState.altgr
    readonly property string logoMod: modifierState.logo
    readonly property bool shiftOn: shiftMod === "latched" || shiftMod === "locked"
    readonly property bool altgrOn: altgrMod === "latched" || altgrMod === "locked"
    readonly property bool altgrLayerActive: altgrOn
        && Layout.raltSelectsLevel3(capsFacts)
    // Bound from Panel.qml so the ☺ cap highlights while the Emoji Page is open.
    property bool emojiOpen: false
    property string activeLayoutCode: "us"
    property var layoutCodes: ["us"]
    // The seat as the panel sees it (SeatFollow.js): the settle guard, who
    // moved, the seat request coalescer, the inventory, the anchor, the
    // switch set and the followed group. Written by running the programs
    // SeatFollow and HelperReplies return (runReplyActions), and once at
    // startup, where Component.onCompleted seeds the remembered anchor; the
    // properties below project it for the bindings and the lab legs.
    property var follow: SeatFollow.initial()
    // The active GROUP index, taken from the compositor's own
    // active_layout_index. Selects the
    // variant and kb_file group the keycap compile answers with; a repeated
    // layout code (`us,us` with distinct variants) makes code-position
    // guessing wrong, so nothing here derives the group from the code.
    readonly property int groupCursor: root.follow.group
    property var layoutTitles: ({})
    // The keyboard the switch is applied to. Switching "all" moves every device
    // on the seat, including pseudo-keyboards that never advance on their own,
    // which is how they end up sitting on different layouts from each other.
    readonly property string anchorKeyboardName: root.follow.anchor
    // The persisted identity of the keyboard the seat last typed on. Seeded
    // into anchorKeyboardName before the first refresh: a shell restart makes
    // Hyprland re-pick `main` by enumeration order, which need not match the
    // real device's active group (measured: at-translated on group 0 while
    // the real keyboard sat on group 1) — the named tier then reads the LIVE index
    // of the REAL device instead of a re-enumerated flag.
    property string rememberedLayoutDevice: ""
    signal layoutDeviceNamed(string name)
    // Every device carrying the same layout list. A language-button click
    // moves this set to one absolute group, matching the shell's layout
    // widget and converging a seat whose per-device groups drifted apart.
    readonly property var switchKeyboards: root.follow.switchSet
    // Whether the helper's positively identified keyboards (the kernel/udev
    // snapshot; a mouse's keyboard-shaped HID interface is rejected before
    // it reaches the list) have arrived yet.
    readonly property bool startupInventorySeen: root.follow.inventorySeen
    property string xkbRules: ""
    property string xkbModel: ""
    property string xkbLayouts: "us"
    property string xkbVariants: ""
    property string xkbOptions: ""
    property string xkbFile: ""
    property string activeLayoutName:
        LanguageControl.displayName(activeLayoutCode,
            layoutTitles[activeLayoutCode])
    // The keyboard session (KeyboardSession.js): connection handshake,
    // configure transactions, and the keymap-generation correlation for the
    // keycap facts. Reassigned wholesale on every transition, so every
    // binding that reads it re-fires.
    //
    // Configure transaction bookkeeping for the device-held-modifier
    // handshake. The helper drains every key it holds for us when — and only
    // when — a configure CHANGES the keymap (its same-keymap short-circuit
    // keeps holds alive across a group-only or byte-identical reconfigure),
    // and the panel must mirror that: keep the lock across a same-keymap
    // configure, drop it without re-sending releases across a changed one.
    //
    // The socket is ordered, so a reply always settles the OLDEST
    // outstanding configure — configures pipeline (an event storm around a
    // reload refreshes layouts faster than replies come back), so pairing
    // a reply with the newest sent payload would attribute the wrong
    // identity whenever two were in flight. The session owns the whole
    // ledger so the enqueue/settle/rebase/readiness rules have exactly one
    // home:
    //
    // `queue` — {payload, identity, changed, seq}, one per configure
    // written, oldest first. A `configured` reply pops the oldest and
    // applies THAT entry's consequences; a configure's own failure
    // (`err cannot configure keymap` — the only err a well-formed
    // configure can earn) drops its own entry and rebases the survivors
    // against the keymap the helper still has installed.
    // `acked` — the keymap identity the helper last acknowledged. The drain
    // question is relative to what the helper has INSTALLED: the last
    // acked identity when the queue is empty, otherwise the newest
    // queued entry's identity.
    // `sends` — a monotonic send counter, incremented when the configure is
    // WRITTEN. Chords are stamped with it at press (the pending record
    // carries it), so an equal stamp means the configure was sent before
    // the press — the helper drains it ahead of the press lines — and a
    // press stamped later happened after the send. This is also the
    // readiness answer: typing stays gated until the queue is fully
    // settled, because an outstanding configure may still be compiling
    // the keymap a press would land in.
    // The generation: every `configured` reply names the keymap install it
    // produced and every `caps` reply names the install its facts were
    // computed from. The session accepts facts only when generation AND
    // group match the acknowledged world, which is what makes a superseded
    // reply discardable and keeps the drawn caps from ever describing a
    // keymap the helper no longer has.
    property var session: Session.initial()
    // Every drawn cap's facts. There is no second source: every cap is a
    // glyph cap, so nothing spawns a compile per layout change and nothing
    // can report a keymap unavailable for a map no cap draws from. Null
    // while the acknowledged world has no facts — the built-in table then
    // draws as the gated last-resort fallback, silently (the status line
    // owns saying why).
    readonly property var capsFacts: Session.capsMap(session)
    // Set when a caps request went unanswered in a way that proves
    // disagreement (an unreadable reply, `err bad group`), and cleared only
    // by accepted facts. Panel-hint state: an honest keymap-wide unavailable,
    // never per-cap.
    property bool capsFactsFailed: false
    // Every positioned cap the panel can draw, in declaration order — the
    // position list a caps request carries. The helper resolves what the
    // panel actually shows, not every key the keymap happens to define.
    // The derivation lives in KeyboardLayout.js beside the declarations it
    // reads.
    readonly property string capsPositions: Layout.declaredPositions().join(" ")

    // How many groups the configured keymap carries — one per layout in the
    // RMLVO list, which is how libxkbcommon builds it and how the helper
    // counts the groups it pre-resolves. Clamped to xkbcommon's own maximum
    // so an over-long layout list cannot make the panel ask for a group the
    // compiled keymap does not have.
    readonly property int groupCount: {
        var listed = String(xkbLayouts || "").split(",").filter(function (code) {
            return code.trim().length > 0
        }).length
        return Math.max(1, Math.min(listed, 4))
    }
    // Which page is drawn: main or symbols. A page is not a mode and not a
    // modifier: it changes what can be seen and nothing else — not the
    // keymap, not the group, not what any modifier is holding.
    property string page: "main"
    property var rowModel: Layout.applyLanguage(pageRows(), activeLayoutCode, capsFacts)
    // A row that misses gridUnits is a defect, not a style choice: under the
    // shared pitch a short row stops short of the card's right edge and a
    // long one runs past it. A width off the half-unit lattice — anything
    // that is not a multiple of 0.5 — sums fine but puts that cap's edges
    // between everyone else's gap lines, which is the stagger defect the
    // tables exist to avoid. One loud line per offending row at rebuild
    // time, in the same spirit as reportMisses in KeyboardLayout.js.
    onRowModelChanged: {
        // A rebuild re-points every cap delegate (page switch, language
        // change, facts refresh): a same-shape model keeps the delegates
        // and moves their capData, a different shape destroys what the
        // counts drop. Either way a rest or a pending hold judged against
        // the old cap dies here, and any held key is released —
        // otherwise a rebuild under a held key never sends `up` and the
        // key repeats into the focused window until the daemon's 15s cap
        // (CapPress.invalidate's "rows"). Rows that came out identical
        // never rebuild and the live delegate keeps owning its own
        // release.
        capPressFold("rows")
        for (var i = 0; i < rowModel.length; i++) {
            var sum = 0
            for (var j = 0; j < rowModel[i].length; j++) {
                var w = rowModel[i][j].w || 1
                if ((w * 2) % 1 !== 0) {
                    console.error("[oskar] row " + i + " cap " + j + " width "
                        + w + " is not a multiple of half a unit")
                }
                sum += w
            }
            if (Math.abs(sum - gridUnits) > 0.01) {
                console.error("[oskar] row " + i + " widths sum to " + sum
                    + ", expected " + gridUnits)
            }
        }
    }

    // The page key's label names where the next press goes.
    function pageLabel() {
        return page === "main" ? "&123" : "ABC"
    }

    function pageRows() {
        if (page === "symbols") {
            return modifierState.fn
                ? Layout.symbolFunctionRows(pageLabel())
                : Layout.symbolRows(pageLabel())
        }
        var rows = Layout.mainRows(capsFacts)
        return modifierState.fn ? Layout.withFnOverlay(rows, true) : rows
    }

    // `rowModel` is the Repeater's model, and reassigning it destroys and
    // rebuilds every row and every cap delegate under it — a few hundred QML
    // objects, enough main-thread work to be seen. Compare first and only
    // reassign when the caps actually differ. The caps are flat objects of
    // primitives built from the same declarations in the same order, so
    // serialising is a sound identity test and costs far less than the
    // rebuild it avoids.
    function rebuildRowModel() {
        if (page !== "main" && page !== "symbols")
            page = "main"
        var next = Layout.applyLanguage(pageRows(), activeLayoutCode, capsFacts)
        if (JSON.stringify(next) === JSON.stringify(rowModel)) return
        rowModel = next
    }

    // Keycap facts arrive after the configure acknowledgement. `rowModel`
    // is assigned imperatively so identical rows can avoid rebuilding the
    // delegates; refresh it when the facts it draws from change.
    onCapsFactsChanged: {
        rebuildRowModel()
        // A standing menu offers the OLD facts' levels and a rest armed
        // against the old column: both fold (CapPress.invalidate's
        // "facts"); a pending hold re-reads its column at the threshold.
        capPressFold("facts")
    }

    /// The one key in and the same key out. The reducer is told, so that what
    /// the modifiers do across a switch is decided in the one place the seam
    /// covers rather than here; it holds everything where it was, which is why
    /// locked Shift is still locked and still drawn locked on the far side.
    /// Cycle: main → symbols → main. The label names the destination.
    function togglePage() {
        page = page === "main" ? "symbols" : "main"
        rebuildRowModel()
        applyModifierEvent({ type: "pageSwitch" })
    }

    function setMainPage() {
        if (page === "main") return
        page = "main"
        rebuildRowModel()
        applyModifierEvent({ type: "pageSwitch" })
    }

    /// Queues and writes one configure transaction. The session assigns the
    /// transaction's seq BEFORE the write, so a chord stamped sends ===
    /// entry.seq was pressed at or after the send — the ordering the drain
    /// decision below rests on.
    function sendConfigure(configure) {
        session = Session.reduce(session, { type: "configureSent", payload: configure })
        sendCommandUnchecked(configure)
    }

    // The file the helper publishes its installed keymap to.
    //
    // One keymap on the seat or two: with two, the compositor hands a focused
    // client whichever keyboard is active and the client's group resets on
    // every swap, so applications that do not re-read it type the previous
    // alphabet until any modifier key arrives. Pointing
    // `input:kb_file` at what the helper installed makes the compositor
    // compile the same keymap for every physical keyboard, and the swap has
    // nothing left to swap between.
    readonly property string publishedKeymap: "/oskar/keymap.xkb"
    // The share scheduler's state (ShareQueue.js): the run in flight, the
    // wish, the retry ladder's rung, and `shared`, the generation this
    // panel last pointed the compositor at (0: none).
    property var shareQueue: ShareQueue.initial()
    // The `kb_file` the USER configured, remembered across the moment this
    // panel replaces it with the published one. Without it the compositor's
    // own setting is the only record of it, and pointing `kb_file` at the
    // published keymap erases that record: the next refresh reads our path,
    // has nothing to fall back to, and the helper rebuilds from `kb_layout`
    // alone — the user's custom keymap silently dropped for the rest of the
    // session.
    property string userKeymapFile: ""
    // Whether a snapshot has SEEN the compositor carry something other
    // than the published keymap — the user's own file, or an explicit
    // empty. Once observed, the panel's knowledge is authoritative for
    // the session and the recovery seed stays out: without this flag, a
    // cleared kb_file would be resurrected from the sidecar by the next
    // published-branch snapshot and the clear would never stick (the
    // seed's own record fighting the clear).
    property bool userKeymapObserved: false
    // The compositor's own kb_file exactly as last observed, even when it
    // names a file that does not exist: the keymap is compiled without a
    // missing file, but the user's setting is still theirs, and the
    // destruction restore puts that literal value back.
    property string userKeymapLiteral: ""
    function shareKeymapWithCompositor() {
        // The scheduler is pure (ShareQueue.js): a run is launched FOR a
        // generation, a newer generation mid-run only updates the wish,
        // and success records what the run launched AND schedules the
        // pending wish, so the newest map is never left unshared with
        // nothing running and nothing retrying.
        var next = ShareQueue.acked(root.shareQueue, session.ackedGen)
        root.shareQueue = next.state
        if (next.start) startShareRun()
    }

    /// One run: the helper reads the compositor's kb_file, sets it to the
    /// published keymap and reads it back, all inside its own deadline,
    /// and puts the value it read back if anything fails. It clears first
    /// only when the setting already names the path: assigning the same
    /// path again is a no-op, and a republished file under the same name
    /// has to be re-read or the compositor keeps compiling the keymap
    /// before this one. The path
    /// comes from the same normalizing builder the identity comparison
    /// uses (Session.publishedKeymapPath), so what is SET and what is
    /// compared as "ours" cannot drift apart over an environment spelling,
    /// and it is absolute, which the helper requires. The verdict is the
    /// reply (`shareFinished`); a socket that cannot take the line has
    /// already run, or is about to run, the connection reset that ends the
    /// run.
    function startShareRun() {
        var path = Session.publishedKeymapPath(Quickshell.env("XDG_RUNTIME_DIR"))
        if (path === "") {
            // Nothing to point at: the helper publishes under the runtime
            // directory, and without one there is no published keymap.
            console.error("[oskar] could not give the compositor the published"
                + " keymap: XDG_RUNTIME_DIR is unset, so the seat carries two"
                + " keymaps and a client's layout group will reset on every"
                + " focus change (decisions §35).")
            root.shareQueue = ShareQueue.runAbandoned(root.shareQueue)
            keymapShareGivenUp()
            return
        }
        if (!root.sendCommandUnchecked("share\t" + path))
            root.shareQueue = ShareQueue.runAbandoned(root.shareQueue)
    }

    /// The run's verdict. ShareQueue.verdict classifies the reply and owns
    /// the retry ladder; this executes the action it names.
    function shareFinished(ok, reply) {
        var v = ShareQueue.verdict(root.shareQueue, ok, reply)
        root.shareQueue = v.state
        if (v.log) {
            if (v.log.level === "error") console.error(v.log.text)
            else if (v.log.level === "warn") console.warn(v.log.text)
            else console.log(v.log.text)
        }
        switch (v.action) {
        case "start":
            startShareRun()
            break
        case "retry":
            shareRetry.restart()
            break
        case "giveUp":
            keymapShareGivenUp()
            break
        }
    }

    /// The helper connection ended: the scheduler forgets everything
    /// (ShareQueue.connectionReset says why), and a pending retry must not
    /// fire an unscheduled run.
    function resetShare() {
        root.shareQueue = ShareQueue.connectionReset(root.shareQueue)
        shareRetry.stop()
    }

    Timer {
        id: shareRetry
        interval: ShareQueue.RETRY_DELAY_MS
        repeat: false
        // Fires only after the previous run's verdict arrived — a run's
        // line is answered before its retry is armed — so no two runs are
        // ever outstanding. A connection reset stops it.
        onTriggered: {
            if (root.shareQueue.running) startShareRun()
        }
    }

    // The recovery read. The helper records the user's own
    // kb_file as a sibling of its runtime directory, before the panel ever
    // points the compositor at the published one; a shell that died
    // without its destruction hook (SIGKILL, crash) has nothing in memory,
    // so the fresh panel seeds the remembered source from that file. One
    // writer (the helper), one reader (this); an absent file is nothing to
    // recover, not an error. The read is taken synchronously AT THE
    // DECISION POINT (recoverUserKeymapSource below): blockLoading makes
    // text() block until the local file is loaded, so no snapshot can
    // build a configure before the seed has landed in memory.
    FileView {
        id: userSourceSeed
        path: (Quickshell.env("XDG_RUNTIME_DIR") || "").replace(/\/+$/, "")
            + "/oskar/user-keymap-source"
        blockLoading: true
        watchChanges: false
        printErrors: false
    }

    // The existence half of the recovery. What the sidecar remembers may
    // be GONE — the restart-settle leg's private runtime dies with its
    // keymap while the record survives, and adopting a dead pointer would
    // wedge the panel in a "cannot compile" loop. The probe is pointed at
    // the remembered path and read once (blockLoading makes text() a
    // synchronous loadSync, so the decision point stays atomic); the
    // idiom matches omarchyIconFontFile's.
    FileView {
        id: rememberedKeymapProbe
        blockLoading: true
        watchChanges: false
        printErrors: false
        property bool present: false
        onLoaded: present = true
        onLoadFailed: function (error) {
            present = error !== FileViewError.FileNotFound
        }
    }

    // Idempotent: only ever fills an empty memory that has never observed
    // the compositor's own setting, so live knowledge always wins and the
    // file is only a recovery source for a shell that died before it could
    // observe anything. A remembered path that no longer exists is not a
    // user keymap: refusing it lets this configure compile
    // from the compositor's RMLVO, and the helper clears the stale record
    // on the next empty-kb_file configure — the seat heals itself instead
    // of wedging on a file nothing can compile.
    function recoverUserKeymapSource() {
        if (root.userKeymapFile !== "" || root.userKeymapObserved) return
        var remembered = String(userSourceSeed.text() || "").trim()
        if (remembered === "") return
        if (keymapSourceExists(remembered))
            root.userKeymapFile = remembered
    }

    // The one existence rule both keymap-source readers obey:
    // a path that names no file is not a keymap source, wherever it was
    // remembered from — the sidecar's record, or the compositor's own
    // setting observed live. The probe loads synchronously (blockLoading
    // makes text() a loadSync), so every caller stays atomic.
    function keymapSourceExists(path) {
        var target = String(path || "")
        if (target === "") return false
        rememberedKeymapProbe.present = false
        rememberedKeymapProbe.path = target
        // The blocking read: loads or fails synchronously, so `present`
        // already answers for this path when the next line runs.
        rememberedKeymapProbe.text()
        return rememberedKeymapProbe.present
    }

    // Whatever the compositor had before this panel pointed it at the
    // published keymap. A session that ends with the OSK closed must not be
    // left compiling every physical keyboard from a file no running process
    // owns: a stale `kb_file` cannot outlive the thing that set it, so
    // something has to put it back. The helper does it: the line is
    // written straight to the socket (no ledger — nothing will read the
    // reply), and the helper runs a line it has read even when the
    // connection closes behind it. Only an absolute path can be shared; the
    // user's own kb_file reached this panel as a file the existence probe
    // found, so a relative spelling cannot be restored faithfully and is
    // left alone with a warning.
    Component.onDestruction: {
        if (root.shareQueue.shared === 0) return
        var source = String((userKeymapObserved ? userKeymapLiteral : userKeymapFile) || "")
        if (source !== "" && source.charAt(0) !== "/") {
            console.warn("[oskar] cannot restore a relative kb_file:", source)
            return
        }
        helperLink.write("share\t" + (source === "" ? "-" : source))
    }

    /// The compositor is the single source of truth for which layout is
    /// active. It has to be, now that keys are sent as positions: the
    /// character produced is whatever the compositor's layout says, so if the
    /// panel believed something else the caps would show one alphabet while
    /// another came out. Switching outside the panel — Caps Lock, the bar
    /// indicator, a keybind — is the same event as switching inside it: both
    /// arrive as the helper's `event\tlayout`, hotplug and config reloads as
    /// `event\tdevices`, and HelperReplies turns each into a seat reading
    /// that lands here — events, never a timer.
    ///
    /// What a reading MEANS is SeatFollow.reading, pure and tested; this
    /// hands it the facts only the panel can read and runs its program. The
    /// two synchronous file reads happen HERE, at the decision point, so no
    /// reading can build its configure before the recovered keymap source
    /// has landed in memory, and only for a reading that has a keyboard to
    /// follow — a seat without one takes no kb_file decision at all.
    function followSeat(facts) {
        var runtimeDir = Quickshell.env("XDG_RUNTIME_DIR")
        var keymap = { userKeymapFile: "", kbFileExists: false }
        if (SeatFollow.hasReading(root.follow, facts.devices)) {
            recoverUserKeymapSource()
            var file = String(facts.kbFile || "")
            keymap.userKeymapFile = root.userKeymapFile
            keymap.kbFileExists = file !== ""
                && !Session.isPublishedKeymap(file, runtimeDir)
                && keymapSourceExists(file)
        }
        root.runReplyActions(SeatFollow.reading(root.follow, facts, {
            now: root.clock(),
            remembered: root.rememberedLayoutGroup,
            runtimeDir: runtimeDir,
            userKeymapFile: keymap.userKeymapFile,
            kbFileExists: keymap.kbFileExists,
            shared: root.shareQueue.shared
        }).actions)
    }

    /// The one configure a helper gets when it has no seat backend, or its
    /// seat has no readable keyboard: the defaults the panel holds, carrying the user's own keymap source when one is
    /// known — the recovery seed runs first, exactly as at a reading's
    /// decision point.
    function configureUnseated() {
        recoverUserKeymapSource()
        root.xkbFile = Session.unseatedKeymapFile(root.xkbFile, root.userKeymapFile)
        configureHeld(root.groupCursor)
    }

    /// Configures the helper from the RMLVO and kb_file the panel holds, at
    /// `group`: the reading's, or — with no seat to read — the defaults the
    /// panel started with, which is what lets typing open without one.
    function configureHeld(group) {
        var configure = "configure\t" + xkbRules + "\t" + xkbModel
            + "\t" + xkbLayouts + "\t" + xkbVariants + "\t" + xkbOptions
            + "\t" + xkbFile + "\t" + group
        // Only a configure that will CHANGE the keymap closes the typing
        // gate up front. The helper compiles and installs for that one,
        // draining every key it holds on the way in, and a press that
        // straddled it would land in a keymap neither side has agreed on.
        // A group-only configure — every ordinary language switch — does
        // none of that: the same-keymap short-circuit moves the group, the
        // socket is ordered so the move lands ahead of anything written
        // after it, and the facts for the destination group are already in
        // hand. Dropping readiness for it dimmed the whole keyboard and
        // raised the service-starting notice for the length of the round
        // trip, which is the flicker the user sees on every switch.
        if (Session.identityOf(configure) !== Session.installed(session)) {
            inputReady = false
        }
        sendConfigure(configure)
    }

    /// The panel's own wish for a fresh seat reading, through the same
    /// coalescer the helper's events use. Only on a connection whose hello
    /// was answered: anything earlier would be refused (`err hello first`),
    /// and the next hello asks anyway.
    function askSeat() {
        if (!root.session.helloOk) return
        root.runReplyActions(HelperReplies.seatWanted(root.replyState()).actions)
    }

    // The one switch primitive both language-control shapes use: move every
    // device in the switch set to one ABSOLUTE group. The chooser passes the
    // picked index; stepLayout passes the two-layout cycle. The group index
    // is the seat's truth — xkb lists can repeat a code across variants, so
    // a code is not an address — and SeatFollow.click bounds it against the
    // list as it stands NOW. (A pick still in range after a REORDER lands on
    // whatever code now owns that index — rare, and the seat still converges
    // on one group.)
    function switchToGroup(next) {
        root.runReplyActions(SeatFollow.click(root.follow, next,
            layoutCodes.length, root.clock()).actions)
    }

    function stepLayout() {
        if (layoutCodes.length < 2 || switchKeyboards.length === 0) return
        switchToGroup((groupCursor + 1) % layoutCodes.length)
    }

    Component.onCompleted: {
        // The recovery seed runs before the first snapshot can build a
        // configure (and once more at the decision point itself):
        // blockLoading makes the local read synchronous.
        recoverUserKeymapSource()
        if (root.rememberedLayoutDevice !== "")
            root.follow = SeatFollow.put(root.follow, "anchor",
                root.rememberedLayoutDevice)
        // Nothing is read here: the first reading is the helper's answer to
        // the first hello.
    }

    // One re-read per held reading. A held flip is one
    // observation; a genuine external switch persists, so a fresh snapshot
    // after the quiesce interval supplies the agreeing reading that lets
    // the guard follow it, while churn keeps re-anchoring the candidate's
    // clock and staying held. Each hold restarts this timer, and the
    // window's expiry is the ultimate bound on how long any of this runs.
    Timer {
        id: settleRecheck
        interval: SeatFollow.RECHECK_MS
        repeat: false
        onTriggered: root.askSeat()
    }

    /// Runs one event through the reducer and writes whatever it says to
    /// write. The only path modifier state changes on, so the panel cannot
    /// drift from what the seam's tests cover.
    ///
    /// The readiness gate lives at the EVENT level, never at the line level.
    /// Press-type events are refused while the helper is not ready, rather
    /// than advancing state over writes that go nowhere: a lock whose `down`
    /// was dropped would leave the cap showing a modifier the compositor
    /// never received. Caps and Fn are exceptions because they are local
    /// semantic controls and emit no protocol line; reconnecting must not
    /// delay them. Release and releaseAll events stay live for the same
    /// reason a cap's release is never gated: a key down at the device must
    /// be lifted no matter what state the panel thinks it is in, or the
    /// compositor repeats it forever.
    ///
    /// Every line the reducer emits for an ALLOWED event is then written
    /// whenever the socket exists — including the restorative `down` that
    /// puts a locked Shift back after a release lifted it around the chord.
    /// That line is press-shaped text and still rides an allowed event;
    /// classifying lines by prefix would drop it and desynchronise the lock.
    /// The invariant: the reducer decides what changes, and the transport
    /// never second-guesses a line it is handed — with the one exception the
    /// reducer is TOLD about here: a release in front of an outstanding
    /// changed configure cannot trust its restore plan. The helper processes
    /// that configure (and its drain) before these lines, so a restorative
    /// `down` would re-press a modifier after the device world lost it —
    /// locked Shift held at the device while the panel, settling the drain
    /// reply a moment later, draws idle. The chord's `up` lines still go out
    /// (a release is never dropped, and an `up` for a drained key is
    /// forwarded and dropped by the compositor); only the re-press is
    /// withheld. The reducer state itself does NOT settle here: the reply
    /// owns the settle, because the outstanding configure can still turn
    /// out to be refused — a release that erases the lock speculatively
    /// would leave the refusal nothing to lift while the helper, having
    /// never drained, re-asserts the modifier. When the socket is gone
    /// there is nothing to write and nothing is owed — the helper's
    /// disconnect release has already lifted every claim the connection
    /// held.
    function applyModifierEvent(event, lineSink) {
        var plan = CapPress.planModifierEvent(event, {
            inputReady: root.inputReady,
            pastePacing: pasteChords.pastePacing,
            hasDrainAhead: Session.hasDrainAhead(session)
        })
        if (plan.skip) return
        if (plan.abortPaced) pasteChords.abortPacedPaste()
        var outcome = Modifiers.reduce(modifierState, plan.event)
        modifierState = outcome.state
        for (var i = 0; i < outcome.lines.length; i++) {
            if (lineSink)
                lineSink(outcome.lines[i])
            else
                sendCommandUnchecked(outcome.lines[i])
        }
    }

    // The chord whose final line is out and whose helper acknowledgement
    // has not come back yet. Success is the ack of ITS OWN last command,
    // correlated through ChordAcks' outstanding-commands ledger — not the
    // first `ok` on the wire (which answers the chord's Ctrl press), and
    // not the panel's own socket write, since gating on the write instead
    // would let the next emoji's publication race a destination that has
    // not received the paste yet. The ack says the events
    // reached the compositor — nothing shorter is completion, and one
    // chord waits at a time (the transaction serializes them) behind a
    // guard timer a silent helper cannot wedge.
    property var chordAcks: ChordAcks.initial()

    // The paste chords' machinery — pasteCurrent's dispatch, the wine
    // pacer, the ack guard, the flow state — lives in PasteChords.qml
    // (the structural split's step two). The ledger above stayed HERE:
    // its one choke point (sendCommandUnchecked below) and the reply
    // dispatch that pops it are the keyboard's, so the child reads it
    // through the bound `chordAcks` property and writes every chord
    // transition back through `setChordAcks` — one home, one queue.
    PasteChords {
        id: pasteChords

        // The ledger's read half: bound from the one home, never
        // assigned in the child (an assignment would fork the queue).
        chordAcks: root.chordAcks
        // The ledger's write half: every chordStart/chordArmed/
        // chordSettled the machinery makes lands as one assignment.
        setChordAcks: (state) => { root.chordAcks = state }
        // The write choke point: every paced line, chord line and
        // compensating release crosses sendCommandUnchecked, so each
        // occupies its correlation slot — HelperLink's discipline too.
        sendChoked: (line) => root.sendCommandUnchecked(line)
        // The input gate: the paste event and the abort's compensating
        // releaseAll run through applyModifierEvent, which stays here —
        // its abort calls back into the child's abortPacedPaste.
        applyEvent: (event, sink) => root.applyModifierEvent(event, sink)
        inputReady: root.inputReady
        modifierState: root.modifierState
        // A chord guard that expires tears the connection down: the
        // helper fails its next reply write and drops the chord lines
        // still queued, so a cancelled chord can never paste late. The
        // rebuild's connectionLost settles the wait as cancelled.
        abandonLink: () => helperLink.rebuild()
    }

    // The panel's frozen surface, forwarded to the machinery's new home
    // under the names Panel.qml calls (pasteCurrent's two
    // callers; the lane gate's pastePacing/pasteFlow.phase reads).
    readonly property bool pastePacing: pasteChords.pastePacing
    readonly property var pasteFlow: pasteChords.pasteFlow

    function pasteCurrent(wmClass, completed) {
        return pasteChords.pasteCurrent(wmClass, completed)
    }

    /// Lifts locked Shift and returns every modifier to idle. The panel closing
    /// is not the compositor forgetting: locked Shift is really held at the
    /// device and must come up before the socket goes away. A paced chord
    /// still draining aborts first — its remaining lines were planned for a
    /// world this release is about to reset, and its tail (the Shift
    /// re-press) would re-hold what the close is lifting.
    function releaseModifiers() {
        if (pasteChords.pastePacing) pasteChords.abortPacedPaste()
        // The panel is closing (this runs from its close branch): a
        // pending hold, a standing menu and a rest all fold here, before
        // the releaseAll, so the close leaves none behind and no timer
        // types into whatever the user opens next.
        capPressFold("closing")
        applyModifierEvent({ type: "releaseAll" })
    }

    function shiftActive() {
        return shiftOn
    }

    function symbolLayerHeld() {
        return shiftActive()
    }

    // A letter key is one whose shifted symbol is simply the capital of its
    // base. The rule lives in KeyboardLayout.js beside the keycap pipeline it
    // serves (and is tested at the pure seam with it); the wrapper keeps this
    // file's call sites — the reducer's `letter` fact and the dual-cap test —
    // reading exactly as they always have.
    function isAlphabeticCap(capData) {
        return Layout.isLetterKey(capData)
    }

    // What this cap says it types, under the reducer's current Caps and Shift.
    // The rule is Layout.charUnderModifiers's: an exact cap (the curated page's)
    // answers only to the level it carries — never redrawing as another symbol
    // because Shift is active, which is the agreement between what a cap shows
    // and what its exact press types — letters swap on
    // Caps XOR Shift, and other paired caps shift with Shift alone.
    function charUnderModifiers(capData) {
        return Layout.charUnderModifiers(capData, capsOn, shiftOn, altgrLayerActive)
    }

    // Punctuation/number keys show both symbols stacked (like the
    // reference's `.key.dual`); plain letter keys just swap case. The
    // symbols page's dual caps carry the explicit
    // `dual` flag and are dual here even when their shifted level resolved
    // to nothing — a valid base-only cap still renders the stacked pair
    // with an empty shifted slot, never a centered impostor. Main-page caps
    // without the flag stay dual the old way: both levels resolved, and not
    // a letter.
    function isStackedPair(capData) {
        return capData.dual === true
            || (!!capData.chrShift && !isAlphabeticCap(capData))
    }

    // Input goes to the helper over a unix socket; the panel never
    // takes keyboard focus (`keyboardFocus: None` in Panel.qml), so the
    // window being typed into keeps it and the helper's keystrokes land
    // there. Nothing here spawns a process: the plugin runs inside the
    // long-lived shell, and the Omarchy guide asks plugins not to launch
    // shell processes. The first version spawned `wtype` per keystroke, and
    // could never have worked well even had it been allowed — a fresh
    // `wtype` per key uploads a synthetic keymap that XWayland ignores, so
    // keys never reached Proton games or Electron apps, and each spawn cost
    // tens of milliseconds.
    property bool inputReady: false
    // The panel's remembered layout group (LayoutDevices' restart
    // fallback): bound from the persisted state by the panel, so a shell
    // restart with no live device evidence does not fall to a majority of
    // sleeping keyboards. Confirmed groups are reported back for
    // persistence through groupConfirmed.
    property int rememberedLayoutGroup: 0
    signal groupConfirmed(int group)
    // Panel-status facts over the socket client's own states,
    // read by the panel's hint line. `serviceConnected` mirrors the live
    // socket: false before the first dial, while the loader rebuilds it, and
    // after a drop — the "not running" state, whatever the reason.
    // `serviceIncompatible` is a hello answered in another protocol version
    // (or the helper's err naming the version it needs): a fact about the
    // installed helper, so it stays until a good handshake replaces it —
    // clearing it on disconnect would flicker the state on every rebuild
    // tick and would claim an outdated install fixed because the service
    // stopped.
    readonly property bool serviceConnected: daemonSocket ? daemonSocket.connected : false
    property bool serviceIncompatible: false
    // IN from the panel's unit probe, asked while the helper reads as
    // stopped: the user unit is not installed at all (systemd LoadState
    // not-found).
    property bool serviceMissing: false
    // True until the first unit probe has answered on a disconnected start.
    property bool unitProbing: false
    // The header's helper/keymap kind. A
    // connected caps mismatch is unavailable, never the starting notice.
    readonly property string lifecycleKind: Session.lifecycleKind({
        inputReady: inputReady,
        serviceConnected: serviceConnected,
        serviceIncompatible: serviceIncompatible,
        serviceMissing: serviceMissing,
        unitProbing: unitProbing,
        capsFactsFailed: capsFactsFailed
    })
    // The live socket object, aliased from the transport component: the
    // integration legs probe it by this name on the hosted keyboard
    // (tools/integration/hold_column.py, restart_settle.py), so the
    // split keeps it.
    property QtObject daemonSocket: helperLink.socket

    // The share scheduler gave up on an acknowledged generation (five
    // failed share runs): the seat is carrying two keymaps and clients
    // will flip layout on focus changes until the next share succeeds.
    // The panel listens and says it on the hint line — the journal is
    // not a user-visible channel.
    signal keymapShareGivenUp()

    // The helper connection's transport: the socket object in its
    // loader, the one rebuild, the hello/reconnect timers and the path
    // check, in HelperLink.qml (the structural split's step one). What
    // a reply MEANS is HelperReplies.js, run by the lineReceived handler; both
    // directions of writing still cross sendCommandUnchecked, whose
    // ledger push stayed here.
    HelperLink {
        id: helperLink

        // SocketWatch's reconnect decision reads four keyboard facts;
        // bound here because the ledgers they summarise are the
        // keyboard's, not the transport's.
        // The bound facts are fresh only because ChordAcks/Session
        // transitions REASSIGN (never mutate in place) — a var-property
        // binding cannot see a sub-property mutation. No suite pins the
        // purity directly (the modules' tests just never mutate); a
        // future in-place mutation here would stale probeHold silently —
        // re-read this seam when touching either module.
        inputReady: root.inputReady
        sessionSettled: Session.settled(root.session)
        pastePacing: pasteChords.pastePacing
        chordAwaitingAck: !!root.chordAcks.chordDone
        // The one choke point, handed down: hello and ping must occupy
        // their correlation slot like every command.
        sendChoked: (line) => root.sendCommandUnchecked(line)
    }

    // The connection lifecycle's state work — verbatim from the socket
    // object's own handlers before the split, moved here because the
    // ledgers being reset are the keyboard's: the session, the chord
    // ledger, the compositor-share scheduler. HelperLink owns the
    // object and the timers; these handlers own the consequences.
    Connections {
        target: helperLink

        // The socket flipped to disconnected.
        function onConnectionDropped() {
            root.inputReady = false
            // The handshake no longer holds on this dead socket; the
            // queue and facts stay until a new connection's fresh
            // hello restarts them (a live helper may still answer for
            // the transaction a reconnect is racing).
            root.session = Session.reduce(root.session, { type: "connectionDown" })
            // A chord awaiting its final line's ack settles as a
            // cancellation — the helper released everything it held
            // on the way down, no ack is coming, and the ledger of
            // oks owed by this connection dies with it.
            root.runReplyActions(
                HelperReplies.connectionLost(root.replyState()).actions)
            // A restarted helper counts its installs from one again,
            // so the generation this panel last shared can come round
            // a second time: two keymaps on the seat, silently, unless
            // the scheduler forgets it.
            root.resetShare()
        }

        // HelperLink.rebuild() ran: the state resets the rebuild carried
        // while it lived here, in the same order — they run
        // synchronously inside rebuild(), before its Qt.callLater tears
        // the socket object down.
        function onRebuilt() {
            // The disconnect arm's first act, carried here for the same
            // reason: the watchdog can order a rebuild
            // while inputReady still reads true (readiness moves only on
            // traffic outcomes, and 5 s of silence proves none), and a click
            // in the teardown window would otherwise queue onto a drained
            // FIFO and write into the dying socket.
            root.inputReady = false
            // A lying socket never runs the disconnect arm, so the
            // rebuild carries that arm's share reset itself (a restarted
            // daemon can repeat the stale generation and the
            // once-per-generation guard would skip a re-share).
            root.resetShare()
            // A chord awaiting its final line's ack cannot be completed by a
            // helper that is being torn down: settle it as a cancellation, the
            // way every other failure path already does — and the ledger of
            // oks owed by the dead connection dies with it.
            root.runReplyActions(
                HelperReplies.connectionLost(root.replyState()).actions)
        }

        // One line from the helper. The watchdog's any-reply clear has
        // already run on the transport side before this fired. What the
        // line MEANS is HelperReplies' pure dispatch; this runs its two
        // halves — the correlation pop, then the route — with a fresh read
        // of the reply state between them, because the pop's chord verdict
        // runs the paste's completion callback and the route must decide
        // against the world that callback left.
        function onLineReceived(line) {
            var popped = HelperReplies.pop(root.replyState(), line)
            root.runReplyActions(popped.actions)
            var routed = HelperReplies.route(root.replyState(), popped.reply,
                popped.verb, root.replyContext())
            root.runReplyActions(routed.actions)
        }
    }

    // The reply state HelperReplies reads, as it stands right now.
    function replyState() {
        return {
            chordAcks: root.chordAcks,
            session: root.session,
            modifierState: root.modifierState,
            inputReady: root.inputReady,
            serviceIncompatible: root.serviceIncompatible,
            capsFactsFailed: root.capsFactsFailed,
            socketReconnected: helperLink.socketReconnected,
            follow: root.follow
        }
    }

    function replyContext() {
        return { groupCount: root.groupCount, capsPositions: root.capsPositions,
            now: root.clock() }
    }

    // The one clock the seat's decisions are timed by: the command record,
    // the layout events judged against it, the settle guard, the quiet.
    function clock() { return Date.now() }

    // The quiet timer: HelperReplies asks for a tick at a time on the
    // panel's clock when a lone-looking move must be judged (`quietAt`).
    Timer {
        id: motionQuietTimer
        repeat: false
        onTriggered: {
            if (!root.session.helloOk) return
            root.runReplyActions(
                HelperReplies.motionQuiet(root.replyState(), root.clock()).actions)
        }
    }

    /// Runs a HelperReplies program verbatim, in order. Every transition
    /// applies to the property's CURRENT value, so a write's synchronous
    /// consequences — the capsFacts rebuild releasing a key held under the
    /// pointer, a failed write running the drop handler — land between
    /// actions and are read by the ones after. HelperReplies.apply is the
    /// same semantics over plain data; the two must agree arm for arm.
    function runReplyActions(actions) {
        for (var i = 0; i < actions.length; i++) {
            var a = actions[i]
            switch (a.op) {
            case "set":
                setReplyField(a.key, a.value)
                break
            case "session":
                root.session = Session.reduce(root.session, a.event)
                break
            case "modifiers":
                root.modifierState = Modifiers.reduce(root.modifierState,
                    a.event).state
                break
            case "follow":
                root.follow = SeatFollow.put(root.follow, a.key, a.value)
                break
            case "followConnected":
                root.follow = SeatFollow.connected(root.follow)
                break
            case "gateFromSession":
                root.inputReady = Session.typingReady(root.session)
                break
            case "gateOpenIfReady":
                if (Session.typingReady(root.session)) root.inputReady = true
                break
            case "send":
                root.sendCommandUnchecked(a.line)
                break
            case "chordVerdict":
                pasteChords.chordAckCompleted(a.done, a.success)
                break
            case "chordProgress":
                pasteChords.chordLaneAdvanced()
                break
            case "chordTimedOut":
                pasteChords.chordAckTimedOut()
                break
            case "groupConfirmed":
                root.groupConfirmed(a.group)
                break
            case "seatFacts":
                root.followSeat(a)
                break
            case "quietAt":
                motionQuietTimer.interval = Math.max(1, a.at - root.clock())
                motionQuietTimer.restart()
                break
            case "configureUnseated":
                root.configureUnseated()
                break
            case "seatUnavailable":
                // Drawn disabled as well as acting inert: the button keys
                // both off the switch set. The next good reading refills it.
                root.follow = SeatFollow.unavailable(root.follow)
                break
            case "titles":
                root.layoutTitles = Object.assign({}, root.layoutTitles, a.titles)
                break
            case "project":
                setFollowProjection(a.key, a.value)
                break
            case "recheck":
                settleRecheck.restart()
                break
            case "persistDevice":
                root.layoutDeviceNamed(a.name)
                break
            case "rearmShare":
                root.shareQueue = ShareQueue.displaced(root.shareQueue)
                root.shareKeymapWithCompositor()
                break
            case "configure":
                root.configureHeld(a.group)
                break
            case "shareKeymap":
                root.shareKeymapWithCompositor()
                break
            case "shareFinished":
                root.shareFinished(a.ok, a.reply)
                break
            case "log":
                console.log.apply(console, a.args)
                break
            case "warn":
                console.warn.apply(console, a.args)
                break
            case "error":
                console.error.apply(console, a.args)
                break
            default:
                console.error("[oskar] unknown reply action:", a.op)
            }
        }
    }

    // One reply-state field by HelperReplies' name (its STATE_KEYS).
    function setReplyField(key, value) {
        switch (key) {
        case "chordAcks": root.chordAcks = value; break
        case "session": root.session = value; break
        case "modifierState": root.modifierState = value; break
        case "inputReady": root.inputReady = value; break
        case "serviceIncompatible": root.serviceIncompatible = value; break
        case "capsFactsFailed": root.capsFactsFailed = value; break
        case "socketReconnected": helperLink.socketReconnected = value; break
        case "follow": root.follow = value; break
        default: console.error("[oskar] unknown reply state field:", key)
        }
    }

    // One panel projection by SeatFollow's name (its PROJECTIONS).
    function setFollowProjection(key, value) {
        switch (key) {
        case "layoutCodes": root.layoutCodes = value; break
        case "xkbRules": root.xkbRules = value; break
        case "xkbModel": root.xkbModel = value; break
        case "xkbLayouts": root.xkbLayouts = value; break
        case "xkbVariants": root.xkbVariants = value; break
        case "xkbOptions": root.xkbOptions = value; break
        case "xkbFile": root.xkbFile = value; break
        case "userKeymapObserved": root.userKeymapObserved = value; break
        case "userKeymapLiteral": root.userKeymapLiteral = value; break
        case "userKeymapFile": root.userKeymapFile = value; break
        case "activeLayoutCode": root.activeLayoutCode = value; break
        default: console.error("[oskar] unknown follow projection:", key)
        }
    }

    /// The one writer for reducer output and panel-originated protocol lines
    /// (configure, keyboards). The readiness gate is `applyModifierEvent`'s
    /// event-level decision, not a property of the text: whatever reaches
    /// here is written while the socket exists, and only the missing socket
    /// (nothing owed — the helper released on disconnect) or the absent
    /// loader object makes the write a no-op.
    function sendCommandUnchecked(text) {
        if (!helperLink.write(text)) return false
        // Every command sent occupies one slot in the correlation queue —
        // counted here, at the one choke point every command goes through.
        // The module returns the new state directly, not wrapped in a
        // `.state` field: unwrapping a bare state nulls the queue and
        // kills reply handling for the rest of the session.
        root.chordAcks = ChordAcks.sent(root.chordAcks, text)
        return true
    }

    // ---- the cap press ----
    //
    // The column one cap would offer right now: the position's extra
    // levels, read from the live caps facts. The defer decision, the rest's
    // menu arm and the menu content all read it, so they cannot disagree
    // about what the keymap carries.
    function capHoldColumn(capData) {
        if (!capData || !capData.xkb || !capsFacts) return []
        return HoldColumn.columnEntries(capsFacts[capData.xkb])
    }

    // The live facts every cap-press event is decided on, read at the
    // moment of the event.
    function capPressFacts() {
        return {
            profile: effectiveInputProfile,
            dwellEnabled: dwellEnabled,
            searchMode: searchMode,
            inputReady: inputReady,
            delayMs: dwellDelayMs,
            columnFor: capHoldColumn,
            menuOpen: holdMenu.menuOpen,
            menuDelegate: holdMenu.menuOpen ? holdMenu.delegate : null,
            modifierStateFor: (cap) => root.keyModifierState(cap)
        }
    }

    /// Commit the reducer's state, then run its actions in order. The
    /// state goes first because an action can re-enter (a typed key that
    /// rebuilds the rows folds the press from the committed state); the
    /// rest of the list still runs, as the press it belongs to intends.
    function capPressRun(result) {
        capPress = result.state
        var actions = result.actions
        for (var i = 0; i < actions.length; i++) {
            var a = actions[i]
            var timer = a.timer === "hold" ? capHoldTimer : dwellTimer
            if (a.type === "typeCap") typeCap(a.cap)
            else if (a.type === "releaseKey") releaseKey()
            else if (a.type === "special") triggerSpecial(a.cap, false, !!a.lockShift)
            else if (a.type === "openMenu") holdMenu.open(a.cap, a.delegate, !!a.includeBase)
            else if (a.type === "closeMenu") closeHoldMenu()
            else if (a.type === "pickEntry") pickHoldEntry(a.entry)
            else if (a.type === "arm") {
                timer.interval = a.ms
                timer.restart()
            } else if (a.type === "disarm") timer.stop()
            else if (a.type === "fill") capFill(a.delegate, a.ms)
            else if (a.type === "fillReady") capFillReady(a.delegate)
            else if (a.type === "stopFill") capStopFill(a.delegate)
        }
        return result
    }

    // A delegate the row rebuild already destroyed is a wrapper whose
    // methods are gone; the underline must survive it.
    function capFill(delegate, ms) {
        try { delegate.startDwellFill(ms) } catch (error) {}
    }
    function capFillReady(delegate) {
        try { delegate.holdDwellReady() } catch (error) {}
    }
    function capStopFill(delegate) {
        try { delegate.stopDwellFill() } catch (error) {}
    }

    // The delegates' entry points, one per pointer event. `release` and
    // `cancel` answer whether a deferred hold (or the menu it opened)
    // consumed the event.
    function capPressed(capData, delegate) {
        capPressRun(CapPress.press(capPress, capData, delegate, capPressFacts()))
    }
    function capReleased(capData, delegate, inside, hovering, draggedEntry) {
        return capPressRun(CapPress.release(capPress, capData, delegate,
            inside, hovering, capPressFacts(), Date.now(), draggedEntry)).consumed
    }
    function capCanceled(capData, delegate) {
        return capPressRun(CapPress.cancel(capPress, capData, delegate,
            capPressFacts())).consumed
    }
    function capEntered(capData, delegate, pointerPos) {
        capPressRun(CapPress.enter(capPress, capData, delegate, capPressFacts(),
            Date.now(), pointerPos))
    }
    function capPointerMoved(capData, delegate, x, y) {
        var moved = CapPress.pointerMoved(capPress, x, y)
        capPress = moved.state
        if (moved.cleared) capEntered(capData, delegate, { x: x, y: y })
    }
    function entryEntered(entry, delegate) {
        capPressRun(CapPress.enterEntry(capPress, entry, delegate,
            capPressFacts(), Date.now()))
    }
    function capExited(delegate) {
        capPressRun(CapPress.leave(capPress, delegate, capPressFacts()))
    }
    function capPressTick(timer) {
        capPressRun(CapPress.tick(capPress, timer, capPressFacts(), Date.now()))
    }
    function capPressFold(reason) {
        capPressRun(CapPress.invalidate(capPress, reason))
    }

    function closeHoldMenu() {
        holdMenu.close()
    }

    function runCapDispatch(actions) {
        for (var i = 0; i < actions.length; i++) {
            var a = actions[i]
            if (a.op === "sound") root.keyPressed()
            else if (a.op === "searchChar")
                root.modifierState = Modifiers.reduce(root.modifierState, { type: "searchChar" }).state
            else if (a.op === "searchInput") root.searchInput(a.action, a.text)
            else if (a.op === "modifierEvent") applyModifierEvent(a.event)
            else if (a.op === "dismiss") dismissalAsked()
            else if (a.op === "toggleEmoji") root.emojiCapActivated()
            else if (a.op === "togglePage") togglePage()
            else if (a.op === "rebuildRows") rebuildRowModel()
        }
    }

    function pickHoldEntry(entry, pickPos) {
        var cap = holdMenu.cap
        var pos = pickPos || holdMenu.lastPickPos
        closeHoldMenu()
        if (pos && isFinite(pos.x) && isFinite(pos.y))
            capPress = CapPress.notePickAt(capPress, pos.x, pos.y, capPressFacts())
        runCapDispatch(CapPress.resolveHoldEntry(cap, entry, {
            inputReady: root.inputReady,
            searchMode: root.searchMode,
            shiftActive: shiftActive(),
            isAlphabetic: cap ? isAlphabeticCap(cap) : false,
            configureStamp: session.sends
        }))
    }

    function typeCap(capData) {
        runCapDispatch(CapPress.resolveTypeCap(capData, {
            searchMode: root.searchMode,
            searchChar: root.searchMode ? root.charUnderModifiers(capData) : "",
            searchDeadSym: root.searchMode
                ? Layout.deadKeyUnderModifiers(capData, capsOn, shiftOn, altgrLayerActive)
                : "",
            shiftActive: shiftActive(),
            isAlphabetic: isAlphabeticCap(capData),
            configureStamp: session.sends
        }))
    }

    /// The release half of every cap that types. The key stayed down for as
    /// long as the mouse button did, which is what let the compositor repeat
    /// it; this lifts it, and the modifiers that were wrapped around it.
    function releaseKey() {
        applyModifierEvent({ type: "release" })
    }

    function triggerSpecial(capData, doubleClick, lockShift) {
        runCapDispatch(CapPress.resolveSpecial(capData, doubleClick, {
            searchMode: root.searchMode,
            configureStamp: session.sends
        }, !!lockShift))
    }

    /// Caps and Fn have "off"/"on"; the real modifiers have "idle", "latched"
    /// and "locked". Reads only the per-modifier scalar properties above so an
    /// ordinary key press/release (`modifierState.pending` moving) does not
    /// re-evaluate any modifier cap's bindings.
    function keyModifierState(capData) {
        var key = capData.key
        if (!key) return "idle"
        if (key === "caps") return capsOn ? "on" : "off"
        if (key === "fn") return fnOn ? "on" : "off"
        if (key === "emoji") return emojiOpen ? "on" : "off"
        if (key === "shift") return shiftMod
        if (key === "ctrl") return ctrlMod
        if (key === "alt") return altMod
        if (key === "altgr") return altgrMod
        if (key === "logo") return logoMod
        return "idle"
    }

    // Shared Super-mark and dwell-progress components, defined once at the
    // keyboard root and instantiated lazily via Loader only on the cap(s)
    // that actually use them (decisions §38, §54).
    Component {
        id: omarchyMarkComp
        Text {
            // The Omarchy arm: same request as the bar launcher, and the
            // font-present gate stays attached to this arm alone —
            // superMarkArm returns "omarchy" only when the packaged TTF is
            // present, so Qt cannot substitute another family's U+E900 and an
            // absent font lands on the word arm instead of a blank cap.
            anchors { centerIn: parent }
            text: root.omarchyFontPresent ? "\ue900" : ""
            textFormat: Text.PlainText
            renderType: Text.NativeRendering
            color: parent ? parent.ink : root.inkMain
            font.family: "omarchy"
            font.pixelSize: root.superLogoSize
            Accessible.name: "Super"
        }
    }

    Component {
        id: windowsMarkComp
        Item {
            anchors { fill: parent }
            Accessible.name: "Super"

            readonly property real pane: 0.45
            readonly property real offset: 0.55
            readonly property color ink: parent ? parent.ink : root.inkMain

            Rectangle {
                x: 0; y: 0
                width: parent.pane * parent.width
                height: parent.pane * parent.height
                color: parent.ink
            }
            Rectangle {
                x: parent.offset * parent.width; y: 0
                width: parent.pane * parent.width
                height: parent.pane * parent.height
                color: parent.ink
            }
            Rectangle {
                x: 0; y: parent.offset * parent.height
                width: parent.pane * parent.width
                height: parent.pane * parent.height
                color: parent.ink
            }
            Rectangle {
                x: parent.offset * parent.width
                y: parent.offset * parent.height
                width: parent.pane * parent.width
                height: parent.pane * parent.height
                color: parent.ink
            }
        }
    }

    Component {
        id: macosMarkComp
        Shape {
            anchors { fill: parent }
            Accessible.name: "Super"
            // CurveRenderer antialiases stroked curves itself;
            // GeometryRenderer aliases the loops at key size, and an MSAA
            // layer breaks the mark entirely.
            preferredRendererType: Shape.CurveRenderer

            transform: Scale {
                xScale: width / 100
                yScale: height / 100
            }

            // The macOS command mark (⌘): the looped square as one stroked
            // outline — four straight sides and four quarter-circle loops,
            // RoundCap and RoundJoin so the corners read round, the fill
            // transparent because the stroke IS the mark.
            ShapePath {
                strokeColor: parent ? parent.ink : root.inkMain
                fillColor: "transparent"
                strokeWidth: 8
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin
                startX: 62.5; startY: 25
                PathLine { x: 62.5; y: 75 }
                PathArc {
                    x: 75; y: 62.5
                    radiusX: 12.5; radiusY: 12.5
                    useLargeArc: true
                    direction: PathArc.Counterclockwise
                }
                PathLine { x: 25; y: 62.5 }
                PathArc {
                    x: 37.5; y: 75
                    radiusX: 12.5; radiusY: 12.5
                    useLargeArc: true
                    direction: PathArc.Counterclockwise
                }
                PathLine { x: 37.5; y: 25 }
                PathArc {
                    x: 25; y: 37.5
                    radiusX: 12.5; radiusY: 12.5
                    useLargeArc: true
                    direction: PathArc.Counterclockwise
                }
                PathLine { x: 75; y: 37.5 }
                PathArc {
                    x: 62.5; y: 25
                    radiusX: 12.5; radiusY: 12.5
                    useLargeArc: true
                    direction: PathArc.Counterclockwise
                }
            }
        }
    }

    Component {
        id: penguinMarkComp
        // Exact user-supplied monochrome Tux. Its SVG owns fixed black/white
        // paint, including the white backing that makes the source path's
        // transparent cutouts opaque and outlines it on dark caps.
        Image {
            anchors { fill: parent }
            visible: status === Image.Ready
            source: "assets/monochrome-tux.svg"
            sourceSize: Qt.size(Math.max(1, Math.ceil(width)),
                Math.max(1, Math.ceil(height)))
            fillMode: Image.PreserveAspectFit
            smooth: true
            mipmap: true
            Accessible.name: "Super"
        }
    }

    Component {
        id: dwellUnderlineComp
        Item {
            id: dwellHost
            anchors { fill: parent }
            function startFill(delay) {
                dwellUnderline.visible = true
                dwellFillAnim.duration = Math.max(1, delay)
                dwellFillAnim.restart()
            }
            function holdReady() {
                dwellFillAnim.stop()
                dwellUnderline.visible = true
                dwellUnderline.width = Math.max(0, dwellHost.width - root.cellGap)
            }
            function stopFill() {
                dwellFillAnim.stop()
                dwellUnderline.width = 0
                dwellUnderline.visible = false
            }
            Rectangle {
                id: dwellUnderline
                visible: false
                width: 0
                height: Math.max(2, Math.round(root.cellGap * 0.45))
                radius: height / 2
                anchors {
                    horizontalCenter: parent.horizontalCenter
                    bottom: parent.bottom
                    bottomMargin: Math.round(root.cellGap * 0.35)
                }
                color: root.textDim
                opacity: 0.8
            }
            NumberAnimation {
                id: dwellFillAnim
                target: dwellUnderline
                property: "width"
                from: 0
                to: dwellHost.width - root.cellGap
                easing.type: Easing.Linear
            }
        }
    }

    Column {
        id: grid
        anchors { bottom: parent.bottom }
        spacing: root.cellGap

        // Both Repeaters count, and every cap reads its data from
        // `rowModel` by position: a language change or a facts refresh
        // keeps the same shape, so the delegates stay and only their
        // bindings move (rebuilding every row and cap cost tens of ms of
        // main-thread time per layout switch). A different shape (another
        // page, the Fn row) changes a count and rebuilds what it must.
        Repeater {
            model: root.rowModel.length
            delegate: Row { id: rowItem
                spacing: root.cellGap
                // row -> caps; empty for the instant a shorter model
                // leaves this row standing before the count removes it.
                readonly property var rowModel: root.rowModel[index] || []
                // `index` is the Repeater's, and the inner delegate's own
                // `index` shadows it, so the row's position is carried here.
                readonly property int rowIndex: index
                readonly property real hitTop: rowIndex === 0 ? root.edgeOutset : root.halfGap
                readonly property real hitBottom: rowIndex === root.rowModel.length - 1
                    ? root.edgeOutset : root.halfGap

                Repeater {
                    model: rowItem.rowModel.length  // this row's caps
                    delegate: Item { id: capDelegate
                        property var capData: rowItem.rowModel[index] || ({})
                        // A kept delegate under a resting pointer: the
                        // rebuild fold (onRowModelChanged) drops the rest it
                        // had. A recreated cap is entered at once — Qt
                        // re-delivers hover to a new item under a parked
                        // pointer — so the kept one arms the same rest, for
                        // the cap it has become, after the fold has run.
                        onCapDataChanged: {
                            if (capHit.containsMouse && !capHit.pressed)
                                Qt.callLater(capDelegate.rearmRest)
                        }
                        // A shorter model can remove this delegate before
                        // the deferred call runs (capFill's same rule).
                        function rearmRest() {
                            try {
                                if (capHit.containsMouse && !capHit.pressed)
                                    root.capEntered(capData, capDelegate)
                            } catch (error) {}
                        }
                        width: (capData.w || 1) * root.cellPitch - root.cellGap
                        height: root.capRowHeight
                        readonly property real hitLeft: index === 0
                            ? root.edgeOutset : root.halfGap
                        readonly property real hitRight: index === rowItem.rowModel.length - 1
                            ? root.edgeOutset : root.halfGap

                        // The dwell affordance's two handles, called only
                        // by the keyboard's dwell path: start
                        // grows the foot underline over the rest's delay,
                        // stop snaps it away. Methods rather than
                        // bindings because the animation must restart on
                        // every arm and die instantly on every cancel — a
                        // binding could only ever drain.
                        function startDwellFill(delay) {
                            if (dwellLoader.item) dwellLoader.item.startFill(delay)
                        }
                        function holdDwellReady() {
                            if (dwellLoader.item) dwellLoader.item.holdReady()
                        }
                        function stopDwellFill() {
                            if (dwellLoader.item) dwellLoader.item.stopFill()
                        }

                        Rectangle {
                            id: capRect
                            // A declared spacer slot (`spacer: true` — the
                            // curated page's unfilled slots and its free
                            // row's pad) draws nothing: the page never shows
                            // a blank cap. An invisible item takes no mouse
                            // events either, so a dead slot stays dead while
                            // its neighbours' hit areas keep meeting at its
                            // midpoints.
                            visible: !capData.spacer
                            anchors { fill: parent }
                            radius: root.capCorner

                            // Three states have to be told apart at a glance,
                            // so they differ in more than
                            // shade: latched is an accent outline over the
                            // ordinary fill, locked is filled accent. One
                            // reads as armed, the other as held down.
                            property string modState: root.keyModifierState(capData)
                            property bool latched: modState === "latched"
                            property bool locked: modState === "locked"
                            property bool toggleOn: modState === "on"
                            property bool stacked: root.isStackedPair(capData)
                            // Single-source cap classification from `CapPress.js`.
                            property bool producesInput: CapPress.producesInput(capData)
                            property bool unavailable: capData.unavailable === true
                            property bool inputGated: !root.inputReady
                                && producesInput
                            property bool disabled: unavailable || inputGated
                            property bool isSuper: capData.key === "logo"
                            property bool isControl: !!capData.key
                            property bool isLandmark: capData.key === "Return"
                                || capData.key === "page"
                            readonly property bool altLayerShown: root.altgrLayerActive
                                && !capData.exact
                                && !!(capData.chrAlt || capData.chrAltShift)
                            readonly property color restFill: isLandmark && !disabled
                                ? root.landmarkKeyBg
                                : isControl ? root.controlKeyBg : root.keyBg
                            // One ink binding for every Super-mark arm
                            //: the cap's own state machine —
                            // disabled dims, locked/on knocks out, otherwise
                            // the plain glyph colour — tints the word, the
                            // Omarchy glyph and the drawn vectors alike.
                            readonly property color superInk: disabled ? root.textDim
                                : (locked || toggleOn) ? root.lockedText
                                : root.inkMain

                            color: disabled ? restFill
                                : (locked || toggleOn) ? root.lockedFill
                                : latched ? root.latchedFill
                                : capHit.pressed ? (isLandmark ? root.landmarkPressFill
                                    : isControl ? root.controlPressFill : root.pressFill)
                                : capHit.containsMouse ? (isLandmark ? root.landmarkHoverFill
                                    : isControl ? root.controlHoverFill : root.hoverFill)
                                : restFill
                            border.color: (latched || locked || toggleOn) ? root.theme.accent
                                : isLandmark && !disabled ? root.landmarkEdge
                                : root.capEdge
                            border.width: latched ? root.latchedBorderWidth : root.keyBorderWidth

                            // ---- the Super cap's mark ----
                            //
                            // One arm of the settings choice draws, chosen by
                            // the pure superMarkArm in KeyboardLayout.js; the
                            // cap's hit area, latch/chord behaviour and
                            // accessible name are the same whatever draws.
                            // The word arm is the generic label below; the four
                            // non-word arms share one Loader active only on the
                            // Super cap so the other ~67 delegates instantiate
                            // no mark items at all.
                            Loader {
                                id: superMarkLoader
                                readonly property color ink: capRect.superInk
                                readonly property bool ready: active && item !== null
                                    && (root.superMarkArm !== "penguin"
                                        || item.status === Image.Ready)
                                active: !capRect.stacked && capRect.isSuper
                                    && root.superMarkArm !== "word"
                                anchors { centerIn: parent }
                                width: root.superLogoSize
                                height: root.superLogoSize
                                sourceComponent: root.superMarkArm === "omarchy" ? omarchyMarkComp
                                    : root.superMarkArm === "windows" ? windowsMarkComp
                                    : root.superMarkArm === "macos" ? macosMarkComp
                                    : root.superMarkArm === "penguin" ? penguinMarkComp
                                    : null
                            }

                            Text {
                                visible: !capRect.stacked
                                    && (!capRect.isSuper || !superMarkLoader.ready)
                                anchors { centerIn: parent }
                                text: capData.label
                                    ? capData.label
                                    : root.charUnderModifiers(capData)
                                color: capRect.disabled ? root.textDim
                                    : (capRect.locked || capRect.toggleOn) ? root.lockedText
                                    : (!capData.label
                                        && Layout.deadKeyUnderModifiers(capData,
                                            root.capsOn, root.shiftOn, root.altgrLayerActive) !== "")
                                        ? root.theme.deadKeyInk
                                        : root.inkMain
                                font.family: root.glyphTypeface
                                font.pixelSize: capData.key === "emoji"
                                    ? Math.round(root.capGlyphSize * 1.25)
                                    : root.capGlyphSize
                            }

                            // Stacked dual symbols: shifted symbol on top
                            // (dim by default), base symbol on the bottom
                            // (bright by default) — swapping emphasis when
                            // Shift is held, mirroring `.key.dual.shift-active`.
                            // Under AltGr, non-exact keys switch to levels 3–4
                            // when the live keymap carries them.
                            Text {
                                visible: capRect.stacked
                                text: capRect.altLayerShown
                                    ? (capData.chrAltShift || "")
                                    : (capData.chrShift || "")
                                anchors { top: parent.top }
                                anchors.topMargin: root.cellGap
                                anchors { horizontalCenter: parent.horizontalCenter }
                                readonly property bool isDead: capRect.altLayerShown
                                    ? !!capData.deadAltShiftSym : !!capData.deadShiftSym
                                color: capRect.disabled ? root.textDim
                                    : root.symbolLayerHeld()
                                        ? (isDead ? root.theme.deadKeyInk : root.textHighlightColor)
                                        : root.textSecondary
                                font.bold: root.symbolLayerHeld()
                                font.family: root.glyphTypeface
                                font.pixelSize: root.capGlyphSmall
                            }

                            Text {
                                visible: capRect.stacked
                                text: capRect.altLayerShown
                                    ? (capData.chrAlt || "")
                                    : (capData.chr || "")
                                anchors { bottom: parent.bottom }
                                anchors.bottomMargin: root.cellGap
                                anchors { horizontalCenter: parent.horizontalCenter }
                                readonly property bool isDead: capRect.altLayerShown
                                    ? !!capData.deadAltSym : !!capData.deadBaseSym
                                color: capRect.disabled ? root.textDim
                                    : root.symbolLayerHeld() ? root.textSecondary
                                    : (isDead ? root.theme.deadKeyInk : root.inkMain)
                                font.family: root.glyphTypeface
                                font.pixelSize: root.capGlyphSize
                            }

                            // The hold-variant marker: a subtle dot in the
                            // bottom-right corner of caps that open a hold strip.
                            Rectangle {
                                visible: HoldColumn.marksVariant(capData,
                                    root.capHoldColumn(capData))
                                width: Math.max(4, Math.round(root.cellGap * 0.7))
                                height: width
                                radius: width / 2
                                anchors {
                                    right: parent.right
                                    rightMargin: root.cellGap * 0.6
                                    bottom: parent.bottom
                                    bottomMargin: root.cellGap * 0.6
                                }
                                color: root.textSecondary
                                opacity: capRect.disabled ? 0.3 : 0.9
                            }

                            // The dwell progress affordance: instantiated only
                            // while dwell-to-type is enabled (off by default).
                            Loader {
                                id: dwellLoader
                                active: root.dwellEnabled
                                anchors { fill: parent }
                                sourceComponent: dwellUnderlineComp
                            }

                            MouseArea {
                                id: capHit
                                // Deliberately larger than the cap it belongs
                                // to: negative margins push it out to the
                                // midpoint of each gap (and to the card's
                                // padding at the grid's edges), so the areas
                                // tile the grid while the drawn caps keep the
                                // spacing they have always had. Nothing here
                                // clips — neither the Rectangle, nor the
                                // delegate Item, nor the Row and Column
                                // positioners — so Qt still delivers presses
                                // that land outside the cap's own rectangle.
                                anchors { fill: parent }
                                anchors.leftMargin: -capDelegate.hitLeft
                                anchors.rightMargin: -capDelegate.hitRight
                                anchors.topMargin: -rowItem.hitTop
                                anchors.bottomMargin: -rowItem.hitBottom
                                hoverEnabled: true
                                // In the touch profile our own
                                // surfaces may not steal a sliding finger
                                // from a pressed cap — the slide-off cancel
                                // contract needs the release delivered HERE.
                                // Nothing on today's grid steals (no
                                // Flickable parents the caps); the flag is
                                // the guarantee the profile pins, and it is
                                // deliberately NOT set on the flickable
                                // surfaces (the emoji grid, the settings
                                // scroll) where a slide IS the scroll.
                                preventStealing: root.profileAfford.preventStealing

                                // Everything that types fires on press, not on
                                // click. Two reasons, and the second one is
                                // the load-bearing one.
                                //
                                // A click only completes when the button comes
                                // back up, so waiting for it charges every
                                // keystroke the length of the press — which
                                // reads as lag even though nothing is slow.
                                // Real keyboards act on the way down.
                                //
                                // And `clicked` is not emitted at all for the
                                // second press of a double click: the delegate
                                // has an `onDoubleClicked`, so Qt marks that
                                // press consumed and the sequence a cap sees
                                // for two fast taps is press, click, press,
                                // doubleClick. A cap driven from `onClicked`
                                // therefore loses every other tap once the
                                // taps fall inside the double-click interval —
                                // five fast Backspaces deleted three. `pressed`
                                // is emitted for both, which is why letter caps
                                // never showed the loss.
                                //
                                // Modifiers latch on the way down, and a
                                // second press upgrades the latch to a lock
                                // — no double-click timeout to wait out,
                                // which costs nothing and waits for nothing.
                                // What makes that safe is the order of the
                                // signals: for two fast taps a real
                                // MouseArea emits
                                //
                                // pressed, released, clicked,
                                // pressed, doubleClicked, released
                                //
                                // so `doubleClicked` arrives on the way *down*
                                // of the second press, before its own
                                // `released`. The second press is therefore
                                // seen first as a click on a latched modifier
                                // — which returns it to idle, never to
                                // locked — and the reducer rolls that back
                                // when the lock lands a moment later.
                                //
                                // The window in which the cap holds that
                                // intermediate idle is one event delivery, not
                                // a timer, so the worst it can cost is a
                                // single frame of the idle fill during a
                                // double click. That it is *zero* frames was
                                // not established: QTest injects the whole
                                // sequence in one pass and so cannot measure
                                // what the compositor's own delivery does.
                                // The bound is what is claimed here, and it is
                                // the residual the by-hand retest looks for.
                                onPressed: (mouse) => {
                                    // The press reports its
                                    // source FIRST, so the very touch that
                                    // teaches auto already answers as touch
                                    // — this press defers, its release
                                    // types, and no phantom character lands
                                    // on the way the world flipped. A real
                                    // mouse button observes nothing.
                                    root.pointerSourceObserved(mouse.source)
                                    // A physical press supersedes any rest,
                                    // then types now, defers to the release
                                    // (a character cap with a column, or any
                                    // character cap in touch), or acts as
                                    // its key — CapPress.press. A cap that
                                    // could not type (gated, unavailable)
                                    // starts nothing, click sound and
                                    // pressed fill included.
                                    root.capPressed(capData, capDelegate)
                                }

                                // The key is held for as long as the button
                                // is, so the compositor repeats it at the
                                // user's own repeat_delay and repeat_rate
                                // and the panel runs no repeat
                                // timer of its own. `canceled` matters as much
                                // as `released`: a grab lost to a popup or to
                                // the panel closing has to lift the key too,
                                // or it repeats into the focused window until
                                // the helper's cap notices.
                                // The release of a held key is never gated: a
                                // cap pressed before a state change must lift
                                // even if the panel went not-ready mid-press,
                                // or the compositor repeats it forever.
                                // The release of a deferred hold comes first
                                //: before the threshold it sends
                                // the press+release pair; after the threshold
                                // it is the hold's own and types nothing,
                                // leaving the menu standing for its pick.
                                onPositionChanged: (mouse) => {
                                    if (capHit.pressed && holdMenu.menuOpen && holdMenu.delegate === capDelegate) {
                                        holdMenu.updateDrag(capHit.mapToItem(holdMenu, mouse.x, mouse.y))
                                    } else if (!capHit.pressed && root.capPress.postPickGuard
                                            && root.capPress.postPickGuard.active) {
                                        var pt = capHit.mapToItem(root, mouse.x, mouse.y)
                                        root.capPointerMoved(capData, capDelegate, pt.x, pt.y)
                                    }
                                }
                                onReleased: (mouse) => {
                                    var dragged = holdMenu.menuOpen && holdMenu.delegate === capDelegate
                                        ? holdMenu.takeDragEntry(capHit.mapToItem(holdMenu, mouse.x, mouse.y))
                                        : null
                                    // capHit still holds the grab, so the
                                    // release arrives here wherever the
                                    // pointer wandered, and contains() is
                                    // the honest inside test for the touch
                                    // profile's slide-off cancel. A pointer
                                    // still on the cap re-arms the rest.
                                    root.capReleased(capData, capDelegate,
                                        capHit.contains(mouse),
                                        capHit.containsMouse,
                                        dragged)
                                }
                                // A deferred hold that loses its grab types
                                // NOTHING — no press line was ever sent, so
                                // there is no stray character and nothing to
                                // lift. A hold that had opened its menu
                                // folds it here too.
                                onCanceled: root.capCanceled(capData, capDelegate)

                                // The dwell path's enter/leave:
                                // the hit area's own bounds — the same ones
                                // hover lights — decide when a rest begins
                                // and ends; cancellation is on leave, never
                                // on motion inside the cap (Dwell.move's
                                // rule, for the trembling hand dwell is for).
                                // A held button is a press, not a rest: a
                                // pointer drifting back arms nothing, and
                                // the release starts the rest.
                                onEntered: {
                                    if (capHit.pressed) return
                                    var pt = capHit.mapToItem(root, capHit.mouseX, capHit.mouseY)
                                    root.capEntered(capData, capDelegate, pt)
                                }
                                onExited: root.capExited(capDelegate)

                                // What is left on the click is only the
                                // command cap that would tear something out
                                // from under the button still held — close.
                                // It is deliberately not swept into the press
                                // path with the modifiers, and it pays Qt's
                                // second-press suppression (issue 13) for it,
                                // which is survivable because nobody
                                // double-clicks Close to close twice.
                                //
                                // The page control and the emoji cap act on
                                // press, not click: waiting for `clicked`
                                // would lose every second press of a rapid
                                // pair to the same suppression, which is
                                // fatal since the emoji cap toggles a page
                                // whose dismiss IS the second press. Neither
                                // tears anything out from
                                // under the pointer — the grid the button
                                // sits on does not rebuild — so both act on
                                // the way down, one press per press.
                                onClicked: {
                                    if (CapPress.actsOnClick(capData))
                                        root.triggerSpecial(capData, false)
                                }

                                onDoubleClicked: (mouse) => {
                                    if (!capData.key || !Modifiers.isModifier(capData.key)) return
                                    // A locked upgrade is protocol-bearing
                                    // like any latch — refused while gated.
                                    if (capRect.inputGated) return
                                    root.triggerSpecial(capData, true)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    Timer {
        id: capHoldTimer
        // The hold column's one timer, and it repeats nothing: it fires
        // once per hold to open the column menu. Key repeat stays the
        // compositor's own — and a deferred cap, having sent
        // no press line at threshold, has no repeat to manage at all.
        interval: HoldColumn.HOLD_THRESHOLD_MS
        repeat: false
        onTriggered: root.capPressTick("hold")
    }

    Timer {
        id: dwellTimer
        // The dwell path's one timer, and like the hold column's it
        // repeats nothing by itself: it is deadline-driven — the delay,
        // then the menu window for a column cap — and CapPress decides
        // what a crossing means. A crossing may take several fires: Qt's
        // coarse slack fires ~2% early and the reducer re-arms for the
        // remaining time against the absolute deadline. A cleared rest
        // never fires: with no rest the reducer answers nothing, whatever
        // a stray trigger delivers.
        interval: 800
        repeat: false
        onTriggered: root.capPressTick("dwell")
    }

    // The hold column's menu — the card, its catch area
    // and its entry delegates, in HoldMenu.qml (the structural split's
    // step six). Card-local: the panel
    // window's input mask is the card rect, so the component fills the
    // keyboard's own bounds and stands over the held cap's column.
    HoldMenu {
        id: holdMenu
        anchors { fill: parent }

        // The resolved tokens the card and its entries draw with.
        cellGap: root.cellGap
        capRowHeight: root.capRowHeight
        capCorner: root.capCorner
        keyBorderWidth: root.keyBorderWidth
        // Elevated popup surface with accent border so the hold strip stands
        // cleanly apart from the keys behind it.
        popupsBackground: root.theme.popupsBackground
        capEdge: root.capEdge
        accent: root.theme.accent
        deadInk: root.theme.deadKeyInk
        hoverFill: root.hoverFill
        textDim: root.textDim
        inkMain: root.inkMain
        lockedText: root.lockedText
        glyphTypeface: root.glyphTypeface
        capGlyphSize: root.capGlyphSize
        inputReady: root.inputReady
        snapGaps: root.profileAfford.typesOnRelease === true

        // The column facts (capHoldColumn), so the menu's content and
        // the caps' corner dot read one lookup.
        columnFor: (cap) => root.capHoldColumn(cap)
        baseDisplayFor: (cap) => ({
            text: root.charUnderModifiers(cap),
            deadSym: Layout.deadKeyUnderModifiers(cap, root.capsOn, root.shiftOn, root.altgrLayerActive)
        })
        // The pick's dispatch to typing — the chord is the keyboard's.
        pickEntry: (entry, pickPos) => root.pickHoldEntry(entry, pickPos)
        // The dwell machine's entry arm: the machine and the fire path
        // are the keyboard's; only the menu's affordance moved.
        dwellEnterEntry: (entry, delegate) => root.entryEntered(entry, delegate)
        dwellLeave: (delegate) => root.capExited(delegate)
        dwellReset: () => root.capPressFold("rest")
    }
}
