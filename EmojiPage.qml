import QtQuick
import QtQuick.Controls
import qs.Commons
import "EmojiPage.js" as EmojiGrid
import "InputProfile.js" as InputProfile
import "KeyboardLayout.js" as Layout
import "SettingsPlacement.js" as SettingsPlacement
import "UiStrings.js" as UiStrings

// The panel's own emoji page. Lives on the settings overlay window beside
// the settings card and rides the same placement mechanism: the panel
// places it at leftover centre through SettingsPlacement, clamps it inside
// the leftover strip, and the keyboard band is never part of either — the
// keys stay on screen and clickable underneath, which is the point. (With
// `emoji_drag` on, the page grows a drag strip, moves freely and MAY cover
// the band; the clamp is the visible overlay, not the leftover.) Grid cells
// size from tokens and the keyboard's uiScale; whatever content does not
// fit scrolls inside the page.
//
// The keyboard's own caps feed the query while the page stands — searchMode
// routes them here before anything reaches the daemon — and the query
// drives the catalogue's ranked search across every group; an empty query
// shows the active group. Choosing an entry asks the panel to deliver it;
// this page is the only picker.
Rectangle {
    id: emojiRoot

    visible: false

    // The panel's live Theme facade — every colour, font and spacing here
    // comes from it and from nowhere else.
    property var tokens
    property SettingsSurfaces surfaces: null
    property string pageSize: "medium"
    property var usageRecords: []
    property string skinTone: ""
    property bool tonePickerOpen: false
    property bool wlClipboardMissing: false

    // Overlay size the page may occupy. Placement (leftover centre) is
    // applied by the panel as x/y; this only feeds the clamp below.
    property real hostWidth: 0
    property real hostHeight: 0
    property real fullOverlayHeight: 0
    // The input facts (this block, searchArmed and tooltipHoverShows below)
    // come from the overlay coordinator; nobody has to forward them.
    property real minTargetPx: surfaces && surfaces.inputAfford
        ? surfaces.inputAfford.minChromeTargetPx || 0 : 0
    property bool dwellActive: !!(surfaces && surfaces.dwellActive)
    property int dwellDelayMs: surfaces ? surfaces.dwellDelayMs : 800
    readonly property bool touchMode: minTargetPx > 0

    // The free-drag affordance, wired from the
    // panel's emoji_drag setting. Off (the default) means no strip, no
    // drag, exactly the page that shipped; on grows a drag strip along
    // the top edge, above the search header, wearing the keyboard
    // card's own three-state line (DragLine.qml — parity by
    // construction).
    property bool dragEnabled: false
    // The window the page may be dragged in ({w,h} — the settings
    // layer's own size, not the leftover: free placement may cover the
    // keyboard band). The strip's MouseArea clamps the drag to it.
    // The FULL box shape {x, y, w, h} — the placement module's validBox
    // refuses a bounds without x/y (otherwise clampedTopLeft answers null
    // and the settle throws). The drag clamp reads w/h;
    // both consumers take the one object.
    property var dragBounds: null
    // Whether a strip drag is live. The panel's placement guard reads
    // it: a held drag owns the placement, the floating card's own rule.
    readonly property bool dragActive: stripDrag.drag.active
    // A free drag ended — release, or the compositor took the gesture
    // away mid-drag and wherever the hand left the page is still worth
    // keeping (the card's onCanceled reasoning). The panel persists the
    // page's centre.
    signal dragSettled()

    // The resolved entries for the grid. Kept outside GridView.model behind a
    // count-only ListModel below so typing search letters updates visible
    // delegates in place instead of destroying and recreating every tile.
    readonly property var gridEntries: emojiRoot.searching
        ? EmojiGrid.visibleEntries(
            EmojiGrid.searchEverything(emojiRoot.query,
                emojiRoot.searchLimit),
            EmojiGrid.allEntries(), 0)
        : emojiRoot.activeGroup === "__usage__"
            ? emojiRoot.usageSections.recent
            : EmojiGrid.groupEntries(EmojiGrid.allEntries(), emojiRoot.activeGroup)
    onGridEntriesChanged: syncGridModel()

    ListModel { id: gridModel }

    function syncGridModel() {
        var target = emojiRoot.gridEntries ? emojiRoot.gridEntries.length : 0
        var cur = gridModel.count
        if (cur > target) {
            gridModel.remove(target, cur - target)
        } else if (cur < target) {
            var add = new Array(target - cur)
            for (var i = 0; i < add.length; i++) add[i] = {}
            gridModel.append(add)
        }
        // `positionViewAtBeginning()` scrolls to `originY` (above the
        // usage header when present); setting `contentY = 0` skips past
        // the negative-Y header and hides "Most frequent" off-top.
        grid.positionViewAtBeginning()
        Qt.callLater(grid.positionViewAtBeginning)
    }

    Component.onCompleted: syncGridModel()

    // The search text the on-screen keys build (Keyboard.searchMode routes
    // them here). Cleared on a fresh open — a stale filter must not greet
    // the next open the way a stale hex draft must not (the card's own
    // rule). A blank string is no query: the group slice shows, and search
    // is not asked (its empty answer is for found-nothing, not not-searching).
    property string query: ""
    // Pending dead keysym from an on-screen dead key while search is armed
    // (composed with the next typed OSK letter via Layout.composeDeadKey).
    property string pendingDeadSym: ""
    // True while applySingleEdit mutates searchInput so Qt's textEdited signal
    // does not clear a newly-armed pendingDeadSym (e.g. dead1 -> dead2).
    property bool applyingEdit: false
    // Whether the keys feed the search. Disarmed when the page opens so
    // opening the emoji drawer never steals keyboard focus from the active
    // client (decisions §52). Armed when the user clicks the search field;
    // disarmed when another client takes focus, on background click, after a
    // delivered pick, or by Escape.
    property bool searchArmed: !!(surfaces && surfaces.emojiSearchArmed)
    // Unread: declared only because Panel.qml still binds it, and a binding
    // to a missing property keeps the panel from loading. Delete both together.
    property string layoutCode: ""
    // The effective profile's hover-tooltip rule: in touch, possibly-
    // synthesized hover never names anything — the chrome rule, mirrored
    // for the page's tooltips. Unknown affordances answer as the mouse.
    property bool tooltipHoverShows: !(surfaces && surfaces.inputAfford
        && surfaces.inputAfford.tooltipHoverShows === false)
    // The panel's resolved UI language (override wins over layout):
    // every word of the page's chrome — placeholder included — follows
    // it, so a pinned choice moves the placeholder with the rest.
    property string uiLang: "en"
    // Panel-local tab state, never persisted; defaults to the first group.
    property string activeGroup: "__usage__"
    // The usage category renders this snapshot of the records,
    // not the live store — refreshed on open and on re-entry into the
    // usage group only, so repeated picks never move a tile under the
    // pointer. A plain copy with no binding on usageRecords; the store
    // itself stays live.
    property var usageSnapshotRecords: []
    readonly property var usageRecordSections: EmojiGrid.usageSections(
        usageSnapshotRecords, gridColumnCount)
    readonly property var usageSections: ({
        frequent: EmojiGrid.recordsToEntries(usageRecordSections.frequent,
            EmojiGrid.allEntries()),
        recent: EmojiGrid.recordsToEntries(usageRecordSections.recent,
            EmojiGrid.allEntries())
    })

    // A blank query — spaces included, since a lone separator is not a term
    // — leaves the group slice in force.
    readonly property bool searching: query.trim() !== ""
    // The ranked search's cap: rows' worth of a page, so a broad term hands
    // the model a bounded set while the grid scrolls what there is.
    readonly property int searchRows: 8
    readonly property int searchLimit: Math.max(1, gridColumnCount) * searchRows

    // A cell press names its entry; the panel delivers.
    signal emojiChosen(var entry, bool applyTone)
    signal skinToneChosen(string tone)
    signal dismissed()
    signal searchArmRequested()
    signal searchDisarmRequested()
    // One routed PHYSICAL key event (Escape from the TextInput), in the same
    // action vocabulary Keyboard.searchInput speaks.
    signal physicalSearchInput(string action, string text)
    // The page's presses report their pointer source to the
    // panel's input-profile observation — a touch on the emoji page teaches
    // auto exactly a touch on the caps does.
    signal pointerSourceObserved(var source)

    // The native TextInput, or null. It exists only while the runtime
    // Qt >= 6.12.1 probe holds (decisions §120): on affected Qt, a
    // QQuickTextInput reads the clipboard on QClipboard::dataChanged from
    // construction, before any readOnly binding lands, so the page never
    // constructs one there. Every use below goes through this null check.
    readonly property TextInput searchInput: searchInputLoader.item as TextInput

    // Keep searchInput in lockstep when query is changed externally (e.g.
    // cleared on close or Escape; a pick keeps the query and results intact).
    onQueryChanged: {
        if (searchInput && searchInput.text !== emojiRoot.query) {
            searchInput.text = emojiRoot.query
            searchInput.cursorPosition = searchInput.text.length
        }
    }

    function applySingleEdit(action, text) {
        if (searchInput && searchInput.enabled && searchInput.text === emojiRoot.query) {
            var lo = Math.min(searchInput.selectionStart, searchInput.selectionEnd)
            var hi = Math.max(searchInput.selectionStart, searchInput.selectionEnd)
            if (action === "backspace") {
                if (lo !== hi) {
                    searchInput.remove(lo, hi)
                } else if (lo > 0) {
                    var stepBack = 1
                    if (lo >= 2) {
                        var trail = searchInput.text.charCodeAt(lo - 1)
                        var lead = searchInput.text.charCodeAt(lo - 2)
                        if (trail >= 0xDC00 && trail <= 0xDFFF
                                && lead >= 0xD800 && lead <= 0xDBFF)
                            stepBack = 2
                    }
                    searchInput.remove(lo - stepBack, lo)
                }
                emojiRoot.query = searchInput.text
                return
            }
            var insert = action === "char"
                ? String(text === undefined || text === null ? "" : text)
                : action === "space" ? " " : ""
            if (insert === "") return
            var room = Math.max(0, searchInput.maximumLength - (searchInput.length - (hi - lo)))
            if (insert.length > room) insert = EmojiGrid.sliceCodeUnits(insert, room)
            if (lo !== hi) searchInput.remove(lo, hi)
            if (insert !== "") searchInput.insert(lo, insert)
            emojiRoot.query = searchInput.text
            return
        }
        var step = EmojiGrid.editQueryAt(emojiRoot.query, emojiRoot.query.length,
            emojiRoot.query.length, action, text, 64)
        emojiRoot.query = step.text
        if (searchInput) {
            if (searchInput.text !== step.text) searchInput.text = step.text
            searchInput.cursorPosition = step.cursor
        }
    }

    function applyQueryEdit(action, text) {
        var step = EmojiGrid.deadKeyStep(emojiRoot.pendingDeadSym, action, text)
        emojiRoot.applyingEdit = true
        try {
            for (var i = 0; i < step.edits.length; i++)
                emojiRoot.applySingleEdit(step.edits[i].action, step.edits[i].text)
            emojiRoot.pendingDeadSym = step.pending
        } finally {
            emojiRoot.applyingEdit = false
        }
    }

    // One intercepted keyboard cap, applied to the standing query at the
    // TextInput's current cursor/selection (preserving native undo).
    function applySearchKey(action, text) {
        emojiRoot.applyQueryEdit(action, text)
    }

    // The paste chip's panel-local target while the search field is armed:
    // inserts collapsed, bounded text at the cursor via the pure rule.
    function pasteIntoSearch(text) {
        var inserted = EmojiGrid.searchPasteText(text, 64)
        if (inserted === "") return
        emojiRoot.pendingDeadSym = ""
        emojiRoot.applyQueryEdit("char", inserted)
    }

    onVisibleChanged: {
        if (visible) {
            emojiRoot.query = ""
            emojiRoot.pendingDeadSym = ""
            if (searchInput) {
                searchInput.text = ""
                searchInput.focus = false
            }
            fallbackKeyScope.focus = false
            emojiRoot.tonePickerOpen = false
            emojiRoot.activeGroup = emojiRoot.usageRecords.length > 0
                ? "__usage__" : EmojiGrid.allGroups()[0]
            emojiRoot.usageSnapshotRecords = EmojiGrid.usageViewOnOpen(
                emojiRoot.usageRecords)
            Qt.callLater(grid.positionViewAtBeginning)
        } else {
            emojiRoot.pendingDeadSym = ""
            if (searchInput) searchInput.focus = false
            fallbackKeyScope.focus = false
        }
    }

    // The TextInput holds scene focus while armed on Qt >= 6.12.1 (decisions
    // §52, §120). On older Qt, and until the probe resolves, no TextInput
    // exists and the non-TextInput fallbackKeyScope handles physical typing
    // and Escape safely.
    function disarmIfFocusLost() {
        if (!emojiRoot.searchArmed || !surfaces || surfaces.focusMode !== "on-demand")
            return
        if (!(searchInput && searchInput.activeFocus) && !fallbackKeyScope.activeFocus) {
            emojiRoot.searchDisarmRequested()
            console.log("[oskar] emoji search disarmed: search input lost focus")
        }
    }

    onSearchArmedChanged: {
        if (searchArmed) {
            if (searchInput && searchInput.enabled) searchInput.forceActiveFocus()
            else fallbackKeyScope.forceActiveFocus()
        } else {
            emojiRoot.pendingDeadSym = ""
            if (searchInput) searchInput.focus = false
            fallbackKeyScope.focus = false
        }
    }

    // Re-entry into the usage category
    // re-snapshots the store's accumulated picks; leaving it keeps the
    // standing view. Only entry changes the snapshot — picks while the
    // usage category shows re-order nothing.
    onActiveGroupChanged: {
        emojiRoot.usageSnapshotRecords = EmojiGrid.usageViewOnGroupChange(
            emojiRoot.activeGroup, emojiRoot.usageRecords,
            emojiRoot.usageSnapshotRecords)
    }

    // Old-Qt (< 6.12.1) fallback focus target: routes physical typing and
    // Escape without ever exposing a writable TextInput (decisions §120).
    FocusScope {
        id: fallbackKeyScope
        width: 0
        height: 0
        onActiveFocusChanged: {
            if (!activeFocus && emojiRoot.searchArmed
                    && surfaces && surfaces.focusMode === "on-demand") {
                Qt.callLater(emojiRoot.disarmIfFocusLost)
            }
        }
        Keys.onPressed: function (event) {
            if ((searchInput && searchInput.enabled) || !emojiRoot.searchArmed) return
            var action = EmojiGrid.searchKeyAction(event)
            if (action === "") return
            event.accepted = true
            // Physical Backspace cancels an armed OSK accent first; physical
            // text resets OSK preedit instead of composing across devices.
            if (action === "backspace" && emojiRoot.pendingDeadSym !== "") {
                emojiRoot.pendingDeadSym = ""
                return
            }
            if (action !== "escape") emojiRoot.pendingDeadSym = ""
            emojiRoot.physicalSearchInput(action, event.text)
        }
    }

    // ---- geometry ----
    //
    // Width and height are natural-by-content, clamped to the leftover the
    // host hands in (the popover's own shape). The grid is the flexible
    // part: it gets whatever the clamped page leaves after header and tabs,
    // and scrolls the rest.

    readonly property real pageMargin: tokens.space(10)
    readonly property real contentSpacing: tokens.space(7)
    readonly property real gridGap: tokens.space(4)
    // The drag strip's height — a comfortable grab band, its share of
    // the natural height and the column's spacing counted only while
    // the strip stands, so an off setting leaves today's arithmetic
    // byte-for-byte.
    readonly property real stripHeight: tokens.space(20)
    // Key-sized cells, independent from the keyboard's own M/L/XL scale:
    // this page's preset changes viewport capacity, not tile or key size.
    readonly property real cellSize: Math.round(tokens.space(42))
    readonly property var requestedCapacity: EmojiGrid.pageCapacity(pageSize)
    readonly property int naturalColumns: requestedCapacity.columns
    readonly property real naturalPageWidth: pageMargin * 2
        + naturalColumns * cellSize + (naturalColumns - 1) * gridGap
    readonly property real maxPageWidth: hostWidth > 0
        ? Math.max(0, hostWidth - tokens.space(6) * 2) : naturalPageWidth
    width: Math.min(naturalPageWidth, maxPageWidth)
    // Columns the clamped width actually holds — never fewer than one, so a
    // narrow output narrows the grid instead of spilling cells past the edge.
    readonly property int gridColumnCount: EmojiGrid.columnsFor(
        width - pageMargin * 2, cellSize, gridGap, naturalColumns)

    // The page height is fixed by the size preset (never per-tab): switching
    // between Recent/Frequent, category tabs, and search must not resize or
    // jump the window; the usage header scrolls inside the grid viewport.
    readonly property real gridRowsWanted: requestedCapacity.rows
    readonly property real gridIdealHeight:
        gridRowsWanted * (cellSize + gridGap) - gridGap
    // The clipboard note's line under the grid.
    readonly property real noteHeight: tokens.space(16)
    readonly property real naturalPageHeight: pageMargin * 2 + headerRow.height
        + 1 + tabsFlow.height + gridIdealHeight + contentSpacing * 4 + noteHeight
        + (dragEnabled ? stripHeight + contentSpacing : 0)
    readonly property real maxPageHeight: hostHeight > 0 || fullOverlayHeight > 0
        ? SettingsPlacement.overlayMaxHeight(hostHeight, fullOverlayHeight,
            tokens.space(180), tokens.space(6))
        : tokens.space(120)
    height: Math.min(naturalPageHeight, maxPageHeight)

    // The card's own panel-radius token — an override on panelRadius is
    // honoured here exactly as on the keyboard and the popover.
    radius: tokens.panelRadius
    // One step distinct from the card beneath, with a contrast-floored border
    // so the card stays crisp even against white windows on light themes.
    color: tokens.cardSurfaceColor
    border.color: tokens.cardBorderColor
    border.width: Math.max(1, tokens.normalBorderWidth)
    clip: true

    // The page's own background accepts clicks: cells, tabs and gaps are
    // INSIDE the page, so a press on them is never an outside click — the
    // dismiss area under this surface only sees presses that actually left
    // the page (the popover's own rule). Clicking empty card space also
    // disarms search so focus returns to the app cleanly.
    MouseArea {
        anchors.fill: parent
        hoverEnabled: false
        onClicked: {
            emojiRoot.tonePickerOpen = false
            if (emojiRoot.searchArmed) emojiRoot.searchDisarmRequested()
        }
    }

    Column {
        id: contentColumn
        anchors.fill: parent
        anchors.margins: emojiRoot.pageMargin
        spacing: emojiRoot.contentSpacing

        // ---- the free-drag strip ----
        //
        // The keyboard card's own drag grammar wearing a new host: the
        // shared DragLine along the page's top edge, ABOVE the search
        // header. The strip consumes its own press — a drag is not a
        // click into the field, so the armed search underneath stays
        // exactly as armed as it was — and the press joins the
        // input-profile observation like every other surface the panel
        // draws. The clamp is dragBounds (the whole layer), not the
        // leftover: free placement may cover the keyboard band. The
        // release hands the placement to the panel, which remembers the
        // page's centre.
        Item {
            id: dragStrip
            width: parent.width
            height: emojiRoot.stripHeight
            visible: emojiRoot.dragEnabled

            DragLine {
                tokens: emojiRoot.tokens
                grabbed: stripDrag.pressed
                carried: stripDrag.drag.active
                hovered: stripDrag.containsMouse
                edgeGap: tokens.space(2)
                shortenBy: tokens.space(6)
                liftBy: 1
            }

            MouseArea {
                id: stripDrag
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.SizeAllCursor
                drag.target: emojiRoot
                drag.axis: Drag.XAndYAxis
                drag.minimumX: emojiRoot.dragBounds ? emojiRoot.dragBounds.x : 0
                drag.maximumX: emojiRoot.dragBounds
                    ? Math.max(emojiRoot.dragBounds.x,
                        emojiRoot.dragBounds.x + emojiRoot.dragBounds.w - emojiRoot.width) : 0
                drag.minimumY: emojiRoot.dragBounds ? emojiRoot.dragBounds.y : 0
                drag.maximumY: emojiRoot.dragBounds
                    ? Math.max(emojiRoot.dragBounds.y,
                        emojiRoot.dragBounds.y + emojiRoot.dragBounds.h - emojiRoot.height) : 0
                onPressed: function (mouse) {
                    emojiRoot.pointerSourceObserved(mouse.source)
                }
                onReleased: emojiRoot.dragSettled()
                onCanceled: emojiRoot.dragSettled()
                HoverTooltip {
                    text: UiStrings.tr("emoji.dragStrip", emojiRoot.uiLang)
                    hovered: stripDrag.containsMouse
                        && emojiRoot.tooltipHoverShows
                }
            }
        }

        // ---- header: the search the keys type ----
        //
        // A field and its clear affordance. The field shows what was
        // typed — case included; the ranked search lowercases its own
        // side.
        Item {
            id: headerRow
            width: parent.width
            height: InputProfile.touchTarget(tokens.space(32),
                emojiRoot.touchMode ? tokens.space(36) : 0)

            Rectangle {
                id: searchField
                anchors {
                    left: parent.left
                    right: toneButton.left
                    rightMargin: emojiRoot.contentSpacing
                    top: parent.top
                    bottom: parent.bottom
                }
                radius: tokens.cornerRadius
                color: Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                // The field says whether the keys are typing into
                // it — accent outline and a caret while armed, the resting
                // look while another client owns the input.
                border.color: emojiRoot.searchArmed
                    ? tokens.accent
                    : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                border.width: emojiRoot.searchArmed
                    ? tokens.focusBorderWidth
                    : tokens.normalBorderWidth

                // Stops clicks inside the field's padding/gutters from falling
                // through to the card's background disarm handler.
                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: false
                    cursorShape: Qt.IBeamCursor
                    z: 0
                    onClicked: function (mouse) {
                        emojiRoot.pointerSourceObserved(mouse.source)
                        if (!emojiRoot.searchArmed) emojiRoot.searchArmRequested()
                        var input = emojiRoot.searchInput
                        if (input && input.enabled) {
                            input.forceActiveFocus()
                            input.cursorPosition = input.positionAt(
                                Math.max(0, Math.min(input.width, mouse.x - searchInputLoader.x)),
                                Math.max(0, Math.min(input.height, mouse.y - searchInputLoader.y)))
                        }
                    }
                }

                Text {
                    id: searchPlaceholder
                    anchors {
                        left: parent.left
                        leftMargin: tokens.space(10)
                        right: clearChip.left
                        rightMargin: tokens.space(6)
                        verticalCenter: parent.verticalCenter
                    }
                    visible: emojiRoot.query === "" && emojiRoot.pendingDeadSym === ""
                    text: emojiRoot.searchArmed
                        ? UiStrings.tr("emoji.searchPlaceholder", emojiRoot.uiLang)
                        : UiStrings.tr("emoji.clickToSearch", emojiRoot.uiLang)
                    textFormat: Text.PlainText
                    color: tokens.cardHintColor
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBody
                    elide: Text.ElideRight
                }

                // Real Qt TextInput (decisions §52, §119, §120): enables
                // native caret editing, selection, dead keys and IME when
                // explicitly clicked, while keeping bounded clipboard paste.
                // The Loader is the §120 gate: on Qt < 6.12.1, and until the
                // /proc/self/maps probe resolves, no QQuickTextInput is ever
                // constructed (QTBUG-149610 subscribes it to the clipboard
                // before any readOnly binding can land). The readOnly/enabled
                // bindings inside stay as defence in depth.
                Loader {
                    id: searchInputLoader
                    anchors {
                        left: parent.left
                        leftMargin: tokens.space(10)
                        right: clearChip.left
                        rightMargin: tokens.space(6)
                        top: parent.top
                        bottom: parent.bottom
                    }
                    z: 1
                    active: !!(emojiRoot.surfaces && emojiRoot.surfaces.qtClipboardSafe)
                    // A late probe can land while search is already armed on
                    // fallbackKeyScope: carry the query over and hand focus to
                    // the native field.
                    onLoaded: {
                        var input = item as TextInput
                        input.text = emojiRoot.query
                        input.cursorPosition = emojiRoot.query.length
                        if (emojiRoot.searchArmed) {
                            fallbackKeyScope.focus = false
                            input.forceActiveFocus()
                        }
                    }
                    sourceComponent: Component {
                        TextInput {
                            id: searchInputItem
                            readOnly: !(surfaces && surfaces.qtClipboardSafe)
                            enabled: !!(surfaces && surfaces.qtClipboardSafe)
                            verticalAlignment: TextInput.AlignVCenter
                            maximumLength: 64
                            color: tokens.foreground
                            selectionColor: tokens.accent
                            selectedTextColor: tokens.lockedInk
                            font.family: tokens.fontFamily
                            font.pixelSize: tokens.fontBody
                            clip: true
                            selectByMouse: true
                            persistentSelection: true
                            Accessible.role: Accessible.EditableText
                            Accessible.name: emojiRoot.searchArmed
                                ? UiStrings.tr("emoji.access.searchArmed", emojiRoot.uiLang)
                                : UiStrings.tr("emoji.access.searchDisarmed", emojiRoot.uiLang)
                            onTextEdited: {
                                if (!emojiRoot.applyingEdit) emojiRoot.pendingDeadSym = ""
                                emojiRoot.query = text
                            }
                            onActiveFocusChanged: {
                                if (activeFocus && !emojiRoot.searchArmed) {
                                    emojiRoot.searchArmRequested()
                                    console.log("[oskar] emoji search armed by field focus")
                                } else if (!activeFocus && emojiRoot.searchArmed
                                        && surfaces && surfaces.focusMode === "on-demand") {
                                    Qt.callLater(emojiRoot.disarmIfFocusLost)
                                }
                            }
                            Keys.onPressed: function (event) {
                                if (event.matches(StandardKey.Paste)) {
                                    event.accepted = true
                                    if (surfaces) surfaces.pasteCurrentContent()
                                    return
                                }
                                if (event.key === Qt.Key_Backspace && emojiRoot.pendingDeadSym !== "") {
                                    event.accepted = true
                                    emojiRoot.pendingDeadSym = ""
                                    return
                                }
                                if (event.key === Qt.Key_Escape) {
                                    if (searchInputItem.preeditText !== "") return
                                    event.accepted = true
                                    emojiRoot.physicalSearchInput("escape", "")
                                    return
                                }
                            }

                            // Swallow middle-click primary selection paste (decisions §119).
                            MouseArea { anchors.fill: parent; acceptedButtons: Qt.MiddleButton }
                        }
                    }
                }

                // Old-Qt display of the query while no TextInput exists: plain
                // Text, which never touches the clipboard. Edits land at the
                // end (fallbackKeyScope and the caps), so the tail stays shown.
                Text {
                    id: searchFallbackText
                    anchors.fill: searchInputLoader
                    z: 1
                    visible: !emojiRoot.searchInput
                    text: emojiRoot.query
                    textFormat: Text.PlainText
                    verticalAlignment: Text.AlignVCenter
                    color: tokens.foreground
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBody
                    elide: Text.ElideLeft
                }

                // Visible preedit cue while an on-screen dead key is armed
                // so pressing ´ / ^ / ¨ shows immediate feedback at the caret
                // (the native caret, or the fallback text's end). RTL query
                // text is right-aligned in the fallback, so its logical end is
                // the left edge of the painted text.
                Rectangle {
                    readonly property real caretX: emojiRoot.searchInput
                        ? emojiRoot.searchInput.cursorRectangle.x
                        : searchFallbackText.effectiveHorizontalAlignment === Text.AlignRight
                            ? Math.max(0, searchFallbackText.width - searchFallbackText.contentWidth
                                - width - tokens.space(2))
                            : searchFallbackText.contentWidth
                    z: 1
                    visible: emojiRoot.pendingDeadSym !== ""
                    x: searchInputLoader.x + Math.min(searchInputLoader.width - width,
                        Math.max(0, caretX))
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(tokens.space(14), deadPreeditLabel.implicitWidth + tokens.space(6))
                    height: tokens.space(20)
                    radius: Math.max(2, Math.round(tokens.cornerRadius * 0.5))
                    color: Util.alpha(tokens.accent, 0.22)
                    border.color: tokens.accent
                    border.width: 1
                    Text {
                        id: deadPreeditLabel
                        anchors.centerIn: parent
                        text: Layout.deadKeyGlyph(emojiRoot.pendingDeadSym)
                        color: tokens.foreground
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                        font.bold: true
                    }
                }

                // First click while disarmed (or on Qt < 6.12.1 where no
                // TextInput exists) arms search on release so Hyprland's
                // Exclusive prime never cuts across a held mouse button, and
                // places the caret at the clicked offset.
                MouseArea {
                    id: searchArmOverlay
                    anchors {
                        left: parent.left
                        right: clearChip.left
                        top: parent.top
                        bottom: parent.bottom
                    }
                    z: 2
                    enabled: !emojiRoot.searchArmed
                        || !(emojiRoot.searchInput && emojiRoot.searchInput.enabled)
                    hoverEnabled: true
                    cursorShape: Qt.IBeamCursor
                    Accessible.ignored: !!(emojiRoot.searchInput && emojiRoot.searchInput.enabled)
                    Accessible.role: Accessible.Button
                    Accessible.name: emojiRoot.searchArmed
                        ? UiStrings.tr("emoji.access.searchArmed", emojiRoot.uiLang)
                        : UiStrings.tr("emoji.access.searchDisarmed", emojiRoot.uiLang)
                    onPressed: searchArmDwell.latch()
                    onClicked: function (mouse) {
                        emojiRoot.pointerSourceObserved(mouse.source)
                        if (!emojiRoot.searchArmed) {
                            emojiRoot.searchArmRequested()
                            console.log("[oskar] emoji search armed by field click")
                        }
                        var input = emojiRoot.searchInput
                        if (input && input.enabled) {
                            input.forceActiveFocus()
                            input.cursorPosition = input.positionAt(
                                Math.max(0, Math.min(input.width, mouse.x - searchInputLoader.x)),
                                Math.max(0, Math.min(input.height, mouse.y - searchInputLoader.y)))
                        }
                    }
                }
                DwellTrigger {
                    id: searchArmDwell
                    anchors.fill: undefined
                    anchors.left: parent.left
                    anchors.right: clearChip.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    active: emojiRoot.dwellActive && !emojiRoot.searchArmed
                    hovered: searchArmOverlay.containsMouse
                    canTrigger: searchArmOverlay.enabled && !searchArmOverlay.pressed
                    delayMs: emojiRoot.dwellDelayMs
                    accentColor: tokens.accent
                    onTriggered: {
                        if (!emojiRoot.searchArmed) emojiRoot.searchArmRequested()
                    }
                }

                Rectangle {
                    id: clearChip
                    z: 3
                    anchors {
                        right: parent.right
                        rightMargin: tokens.space(4)
                        verticalCenter: parent.verticalCenter
                    }
                    visible: emojiRoot.query !== "" || emojiRoot.pendingDeadSym !== ""
                    width: InputProfile.touchTarget(tokens.space(24),
                        emojiRoot.touchMode ? tokens.space(30) : 0)
                    height: width
                    radius: width / 2
                    color: clearArea.pressed ? tokens.accent
                        : clearArea.containsMouse ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                        : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)

                    Text {
                        anchors.centerIn: parent
                        text: "\u2715"
                        color: clearArea.pressed ? tokens.background : tokens.foreground
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                    }

                    MouseArea {
                        id: clearArea
                        anchors.fill: parent
                        hoverEnabled: true
                        Accessible.role: Accessible.Button
                        Accessible.name: UiStrings.tr("emoji.clearSearch", emojiRoot.uiLang)
                        onPressed: clearDwell.latch()
                        onClicked: function (mouse) {
                            emojiRoot.pointerSourceObserved(mouse.source)
                            emojiRoot.pendingDeadSym = ""
                            emojiRoot.query = ""
                        }
                    }
                    DwellTrigger {
                        id: clearDwell
                        active: emojiRoot.dwellActive && clearChip.visible
                        hovered: clearArea.containsMouse
                        canTrigger: !clearArea.pressed
                        delayMs: emojiRoot.dwellDelayMs
                        accentColor: tokens.accent
                        onTriggered: {
                            emojiRoot.pendingDeadSym = ""
                            emojiRoot.query = ""
                        }
                    }
                    HoverTooltip {
                        text: UiStrings.tr("emoji.clearSearch", emojiRoot.uiLang)
                        hovered: clearArea.containsMouse
                        && emojiRoot.tooltipHoverShows
                    }
                }
            }

            Rectangle {
                id: toneButton
                anchors {
                    right: emojiCloseBtn.left
                    rightMargin: emojiRoot.contentSpacing
                    verticalCenter: parent.verticalCenter
                }
                width: InputProfile.touchTarget(tokens.space(32),
                    emojiRoot.touchMode ? tokens.space(36) : 0)
                height: InputProfile.touchTarget(tokens.space(30),
                    emojiRoot.touchMode ? tokens.space(36) : 0)
                radius: tokens.cornerRadius
                color: toneArea.pressed ? tokens.accent
                    : emojiRoot.tonePickerOpen || toneArea.containsMouse
                        ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                        : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                border.color: emojiRoot.tonePickerOpen ? tokens.accent
                    : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                border.width: tokens.normalBorderWidth

                Text {
                    anchors.centerIn: parent
                    text: EmojiGrid.toneHand(emojiRoot.skinTone)
                    font.pixelSize: tokens.fontBody
                }
                ChromeChip {
                    id: toneArea
                    text: UiStrings.tr("emoji.chooseTone", emojiRoot.uiLang)
                    grow: InputProfile.chromeHitGrowth(
                        toneButton.height, emojiRoot.contentSpacing,
                        emojiRoot.pageMargin, emojiRoot.contentSpacing,
                        emojiRoot.minTargetPx)
                    hoverShows: emojiRoot.tooltipHoverShows
                    holdActsOnRelease: false
                    dwellActive: emojiRoot.dwellActive
                    dwellDelayMs: emojiRoot.dwellDelayMs
                    dwellAccent: tokens.accent
                    onSourceObserved: function (source) {
                        emojiRoot.pointerSourceObserved(source)
                    }
                    onActivated: function (source) {
                        emojiRoot.pointerSourceObserved(source)
                        emojiRoot.tonePickerOpen = !emojiRoot.tonePickerOpen
                    }
                }
            }

            Rectangle {
                id: emojiCloseBtn
                anchors {
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                }
                width: InputProfile.touchTarget(tokens.space(30),
                    emojiRoot.touchMode ? tokens.space(36) : 0)
                height: width
                radius: tokens.cornerRadius
                color: emojiCloseArea.pressed ? tokens.urgent
                    : emojiCloseArea.containsMouse
                        ? Util.alpha(tokens.urgent, tokens.hoverFillAlpha)
                        : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                border.color: emojiCloseArea.containsMouse
                    ? Util.alpha(tokens.urgent, tokens.pressedFillAlpha)
                    : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                border.width: tokens.normalBorderWidth

                Text {
                    anchors.centerIn: parent
                    text: "\u00d7"
                    color: emojiCloseArea.pressed ? tokens.background
                        : emojiCloseArea.containsMouse ? tokens.urgent : tokens.foreground
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBody
                }

                ChromeChip {
                    id: emojiCloseArea
                    text: UiStrings.tr("action.close", emojiRoot.uiLang)
                    grow: InputProfile.chromeHitGrowth(
                        emojiCloseBtn.height, emojiRoot.contentSpacing,
                        emojiRoot.pageMargin, emojiRoot.contentSpacing,
                        emojiRoot.minTargetPx)
                    hoverShows: emojiRoot.tooltipHoverShows
                    dwellActive: emojiRoot.dwellActive
                    dwellDelayMs: emojiRoot.dwellDelayMs
                    dwellAccent: tokens.urgent
                    onSourceObserved: function (source) {
                        emojiRoot.pointerSourceObserved(source)
                    }
                    onActivated: function (source) {
                        emojiRoot.pointerSourceObserved(source)
                        emojiRoot.dismissed()
                    }
                }
            }

        }

        Rectangle {
            width: parent.width
            height: 1
            color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
        }

        // ---- category tabs ----
        //
        // Full-width single row so all 11 tabs align edge-to-edge at every
        // page size (no orphan wrapped Flags tab at M), and inactive during
        // search so ranked search results clearly separate from category browse.
        Row {
            id: tabsFlow
            width: parent.width
            spacing: tokens.space(3)
            readonly property var tabModel: [{ value: "__usage__", label: "🕘" }].concat(
                EmojiGrid.tabs(EmojiGrid.allGroups()))
            readonly property real tabWidth: tabModel.length > 0
                ? Math.max(tokens.space(16),
                    Math.floor((width - (tabModel.length - 1) * spacing) / tabModel.length))
                : tokens.space(28)

            Repeater {
                model: tabsFlow.tabModel

                Rectangle {
                    property string groupValue: modelData.value
                    property string groupLabel: modelData.label
                    property bool active: !emojiRoot.searching
                        && groupValue === emojiRoot.activeGroup
                    width: tabsFlow.tabWidth
                    height: InputProfile.touchTarget(tokens.space(30),
                        emojiRoot.touchMode ? tokens.space(40) : 0)
                    radius: tokens.cornerRadius
                    color: tabArea.pressed ? tokens.accent
                        : active ? "transparent"
                        : tabArea.containsMouse ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                        : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    border.color: active ? tokens.accent
                        : Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                    border.width: active ? tokens.focusBorderWidth
                        : tokens.normalBorderWidth

                    Text {
                        id: tabLabel
                        anchors.centerIn: parent
                        text: parent.groupLabel
                        color: tabArea.pressed ? tokens.background
                            : parent.active ? tokens.accent : tokens.foreground
                        font.pixelSize: tokens.space(15)
                    }

                    MouseArea {
                        id: tabArea
                        anchors.fill: parent
                        hoverEnabled: true
                        Accessible.role: Accessible.Button
                        Accessible.name: parent.groupValue === "__usage__"
                            ? UiStrings.tr("emoji.recent", emojiRoot.uiLang)
                            : parent.groupValue
                        onPressed: function (mouse) {
                            tabDwell.latch()
                            emojiRoot.pointerSourceObserved(mouse.source)
                        }
                        onClicked: function (mouse) {
                            emojiRoot.pointerSourceObserved(mouse.source)
                            // A tab pick answers as "show me this group": a
                            // standing search yields, or the pick would look
                            // dead — the ranked results outrank the slice
                            // while the query stands.
                            emojiRoot.pendingDeadSym = ""
                            emojiRoot.query = ""
                            emojiRoot.activeGroup = parent.groupValue
                        }
                    }
                    DwellTrigger {
                        id: tabDwell
                        active: emojiRoot.dwellActive
                        hovered: tabArea.containsMouse
                        canTrigger: !tabArea.pressed
                        delayMs: emojiRoot.dwellDelayMs
                        accentColor: tokens.accent
                        onTriggered: {
                            emojiRoot.pendingDeadSym = ""
                            emojiRoot.query = ""
                            emojiRoot.activeGroup = parent.groupValue
                        }
                    }
                    HoverTooltip {
                        text: parent.groupValue === "__usage__"
                            ? UiStrings.tr("emoji.recent", emojiRoot.uiLang)
                            : parent.groupValue
                        hovered: tabArea.containsMouse
                            && emojiRoot.tooltipHoverShows
                    }
                }
            }
        }

        // ---- the grid ----
        //
        // Lazy: the view instantiates delegates only as its viewport (plus
        // a small cache) reaches them — never all 3781 entries, the group
        // slice and the bounded search results alike. A clamped page height
        // leaves the grid less than its ideal rows and it scrolls the
        // difference itself.
        Item {
            id: gridArea
            width: parent.width
            height: Math.max(0, contentColumn.height - headerRow.height - 1
                - tabsFlow.height - emojiRoot.contentSpacing * 4 - emojiRoot.noteHeight
                - (emojiRoot.dragEnabled ? emojiRoot.stripHeight
                    + emojiRoot.contentSpacing : 0))

            GridView {
                id: grid
                anchors.fill: parent
                // Driven by the count-only ListModel synced to `gridEntries`,
                // so changing the search query reuses existing tile delegates
                // in place instead of tearing down and rebuilding the viewport.
                model: gridModel
                // The gap lives inside the cell pitch; each delegate gives
                // the trailing gap back as its own margin.
                cellWidth: emojiRoot.cellSize + emojiRoot.gridGap
                cellHeight: emojiRoot.cellSize + emojiRoot.gridGap
                pressDelay: emojiRoot.touchMode ? 80 : 0
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar {
                    policy: grid.contentHeight > grid.height
                        ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                    implicitWidth: tokens.space(6)
                    contentItem: Rectangle {
                        implicitWidth: tokens.space(4)
                        radius: width / 2
                        color: parent.pressed ? tokens.accent
                            : Util.alpha(tokens.foreground, parent.hovered ? 0.45 : 0.28)
                    }
                    background: Item { implicitWidth: tokens.space(6) }
                }

                header: Column {
                    id: usageHeader
                    visible: !emojiRoot.searching
                        && emojiRoot.activeGroup === "__usage__"
                    width: grid.width
                    height: visible && emojiRoot.usageSections.frequent.length > 0
                        ? implicitHeight : 0
                    spacing: tokens.space(5)

                    Text {
                        height: tokens.space(18)
                        verticalAlignment: Text.AlignVCenter
                        text: UiStrings.tr("emoji.mostFrequent", emojiRoot.uiLang)
                        color: tokens.muted
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                    }

                    Row {
                        spacing: emojiRoot.gridGap
                        Repeater {
                            model: emojiRoot.usageSections.frequent
                            Rectangle {
                                width: emojiRoot.cellSize
                                height: emojiRoot.cellSize
                                radius: tokens.cornerRadius
                                color: frequentArea.pressed ? tokens.accent
                                    : frequentArea.containsMouse
                                        ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                                        : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                                border.color: Util.alpha(tokens.foreground,
                                    tokens.pressedFillAlpha)
                                border.width: tokens.normalBorderWidth
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.emoji
                                    font.pixelSize: Math.max(1,
                                        Math.round(emojiRoot.cellSize * 0.55))
                                }
                                MouseArea {
                                    id: frequentArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    Accessible.role: Accessible.Button
                                    Accessible.name: UiStrings.tr("access.insert",
                                        emojiRoot.uiLang, [modelData.name])
                                    onPressed: frequentDwell.latch()
                                    onClicked: function (mouse) {
                                        emojiRoot.pointerSourceObserved(mouse.source)
                                        emojiRoot.emojiChosen(modelData, false)
                                    }
                                }
                                DwellTrigger {
                                    id: frequentDwell
                                    active: emojiRoot.dwellActive
                                    hovered: frequentArea.containsMouse
                                    canTrigger: !frequentArea.pressed
                                    delayMs: emojiRoot.dwellDelayMs
                                    chromeScale: false
                                    accentColor: tokens.accent
                                    onTriggered: emojiRoot.emojiChosen(modelData, false)
                                }
                                HoverTooltip {
                                    text: modelData.name
                                    hovered: frequentArea.containsMouse
                                        && emojiRoot.tooltipHoverShows
                                }
                            }
                        }
                    }

                    Item { width: 1; height: emojiRoot.gridGap * 2 }
                    Text {
                        visible: emojiRoot.usageSections.recent.length > 0
                        height: visible ? tokens.space(18) : 0
                        verticalAlignment: Text.AlignVCenter
                        text: UiStrings.tr("emoji.recent", emojiRoot.uiLang)
                        color: tokens.muted
                        font.family: tokens.fontFamily
                        font.pixelSize: tokens.fontBodySmall
                    }
                }

                delegate: Rectangle {
                    readonly property var entry: emojiRoot.gridEntries[index] || null
                    width: grid.cellWidth - emojiRoot.gridGap
                    height: grid.cellHeight - emojiRoot.gridGap
                    radius: tokens.cornerRadius
                    color: cellArea.pressed ? tokens.accent
                        : cellArea.containsMouse ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                        : Util.alpha(tokens.foreground, tokens.normalFillAlpha)
                    border.color: Util.alpha(tokens.foreground, tokens.pressedFillAlpha)
                    border.width: tokens.normalBorderWidth

                    Text {
                        anchors.centerIn: parent
                        text: entry ? entry.emoji : ""
                        font.pixelSize: Math.max(1, Math.round(emojiRoot.cellSize * 0.55))
                    }

                    MouseArea {
                        id: cellArea
                        anchors.fill: parent
                        hoverEnabled: true
                        Accessible.role: Accessible.Button
                        Accessible.name: entry ? UiStrings.tr("access.insert",
                            emojiRoot.uiLang, [entry.name]) : ""
                        // The tile's origin — catalogue tile or usage
                        // history — decides the tone flag, with exactly the
                        // two facts that chose this grid's model:
                        // history repeats its exact stored sequence.
                        onPressed: cellDwell.latch()
                        onClicked: function (mouse) {
                            if (!entry) return
                            emojiRoot.pointerSourceObserved(mouse.source)
                            emojiRoot.emojiChosen(entry,
                                EmojiGrid.appliesTone(emojiRoot.searching,
                                    emojiRoot.activeGroup))
                        }
                    }
                    DwellTrigger {
                        id: cellDwell
                        active: emojiRoot.dwellActive && !!entry
                        hovered: cellArea.containsMouse
                        canTrigger: !cellArea.pressed
                        delayMs: emojiRoot.dwellDelayMs
                        chromeScale: false
                        resetKey: entry ? entry.emoji : ""
                        accentColor: tokens.accent
                        onTriggered: {
                            if (!entry) return
                            emojiRoot.emojiChosen(entry,
                                EmojiGrid.appliesTone(emojiRoot.searching,
                                    emojiRoot.activeGroup))
                        }
                    }
                    // Built on hover, not with the tile: a search letter
                    // rebuilds every visible tile, and a popup per tile
                    // is most of what a tile costs.
                    Loader {
                        anchors.fill: parent
                        active: cellArea.containsMouse && !!entry
                        sourceComponent: HoverTooltip {
                            text: entry ? entry.name : ""
                            hovered: cellArea.containsMouse
                                && emojiRoot.tooltipHoverShows
                        }
                    }
                }

                // An empty grid with no query cannot happen (a group is
                // never empty — tests/emoji-catalog.qml pins the
                // catalogue's shape), so an empty grid is the query
                // finding nothing.
                Text {
                    anchors.centerIn: parent
                    visible: grid.count === 0
                    text: emojiRoot.searching
                        ? UiStrings.tr("emoji.noMatches", emojiRoot.uiLang) : ""
                    color: tokens.muted
                    font.family: tokens.fontFamily
                    font.pixelSize: tokens.fontBodySmall
                }
            }
        }

        // Standing, not a refusal: every pick goes through the clipboard
        // and leaves the emoji there, so the page says so where it is used;
        // if wl-clipboard is missing, name the package directly.
        Text {
            width: parent.width
            height: emojiRoot.noteHeight
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            text: emojiRoot.wlClipboardMissing
                ? UiStrings.tr("emoji.wlClipboardMissing", emojiRoot.uiLang)
                : UiStrings.tr("emoji.clipboardNote", emojiRoot.uiLang)
            color: emojiRoot.wlClipboardMissing ? tokens.urgent : tokens.cardHintColor
            font.family: tokens.fontFamily
            font.pixelSize: tokens.fontBodySmall
        }
    }

    Rectangle {
        id: tonePopup
        visible: emojiRoot.tonePickerOpen
        z: 20
        anchors {
            top: parent.top
            topMargin: emojiRoot.pageMargin + headerRow.height
            right: parent.right
            rightMargin: emojiRoot.pageMargin
        }
        width: toneOptions.implicitWidth + tokens.space(6) * 2
        height: InputProfile.touchTarget(tokens.space(34),
            emojiRoot.touchMode ? tokens.space(46) : 0)
        radius: tokens.cornerRadius
        color: tokens.panelBackground
        border.color: tokens.accent
        border.width: tokens.normalBorderWidth

        Row {
            id: toneOptions
            anchors.centerIn: parent
            spacing: tokens.space(3)
            Repeater {
                model: EmojiGrid.SKIN_TONES
                Rectangle {
                    readonly property bool active: modelData.value === emojiRoot.skinTone
                    width: InputProfile.touchTarget(tokens.space(26),
                        emojiRoot.touchMode ? tokens.space(38) : 0)
                    height: width
                    radius: tokens.cornerRadius
                    color: toneChoiceArea.pressed ? tokens.accent
                        : toneChoiceArea.containsMouse
                            ? Util.alpha(tokens.foreground, tokens.hoverFillAlpha)
                            : "transparent"
                    border.color: active ? tokens.accent : "transparent"
                    border.width: active ? tokens.focusBorderWidth : 0
                    Text {
                        anchors.centerIn: parent
                        text: modelData.hand
                        font.pixelSize: tokens.fontBody
                    }
                    MouseArea {
                        id: toneChoiceArea
                        anchors.fill: parent
                        hoverEnabled: true
                        Accessible.role: Accessible.Button
                        Accessible.name: EmojiGrid.toneNameId(modelData.value) !== ""
                            ? UiStrings.tr(EmojiGrid.toneNameId(modelData.value),
                                emojiRoot.uiLang)
                            : modelData.label
                        onPressed: function (mouse) {
                            toneChoiceDwell.latch()
                            emojiRoot.pointerSourceObserved(mouse.source)
                        }
                        onClicked: function (mouse) {
                            emojiRoot.pointerSourceObserved(mouse.source)
                            emojiRoot.skinToneChosen(modelData.value)
                            emojiRoot.tonePickerOpen = false
                        }
                    }
                    DwellTrigger {
                        id: toneChoiceDwell
                        active: emojiRoot.dwellActive && emojiRoot.tonePickerOpen
                        hovered: toneChoiceArea.containsMouse
                        canTrigger: !toneChoiceArea.pressed
                        delayMs: emojiRoot.dwellDelayMs
                        accentColor: tokens.accent
                        onTriggered: {
                            emojiRoot.skinToneChosen(modelData.value)
                            emojiRoot.tonePickerOpen = false
                        }
                    }
                    HoverTooltip {
                        text: EmojiGrid.toneNameId(modelData.value) !== ""
                            ? UiStrings.tr(EmojiGrid.toneNameId(modelData.value),
                                emojiRoot.uiLang)
                            : modelData.label
                        hovered: toneChoiceArea.containsMouse
                            && emojiRoot.tooltipHoverShows
                    }
                }
            }
        }
    }
}
