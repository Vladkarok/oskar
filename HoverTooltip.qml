import QtQuick
import qs.Ui

// Shared hover-only help for compact controls. The owning MouseArea remains
// the accessibility authority; this is deliberately only visual chrome.
//
// `held` is the touch equivalent of hover: touch synthesizes no hover
// event, so `hovered` alone would never show the tooltip. The caller owns
// the press-and-hold state; release still acts through its own MouseArea —
// help-then-action in one gesture.
//
// Shown imperatively, with the wait kept here rather than in the popup. A
// declarative `ToolTip.text` ignores a text that changes while the popup
// waits out its delay, and `ToolTip.show` restarts the delay on every call,
// so the paste chip's peek — its text lands tens of milliseconds after the
// pointer — would open the tooltip a full delay after the TEXT, and a short
// touch-hold might never see it. One wait starts when the pointer lands or
// the hold begins; a text change during it changes nothing but the text the
// tooltip opens with, and a text change while it shows updates it in place.
// Every refresh is deferred to the end of the event, so a caller that
// changes text and hover in one handler is judged by where both ended up.
//
// The text is always rendered as plain text: callers pass clipboard peeks
// and other text the panel does not own, and AutoText would interpret
// markup in it (a remote <img> is a network request). The popup is the
// shell's PanelToolTip, this host's own instance rather than the window's
// shared attached ToolTip: plain text and the theme's tooltip look come
// with it, and nothing outside this file can undo either.
Item {
    id: tooltipHost
    property bool hovered: false
    property string text: ""
    property bool held: false
    // Whether this hover's (or hold's) wait has run out: the tooltip may
    // show at once from here until the pointer leaves or the hold ends.
    property bool opened: false
    // The popup this host shows: the lab canary and ChromeChip Quick Tests
    // read its `visible` and `text`. Until the first hover/hold finishes its
    // wait, a lightweight stand-in answers closed so dozens of idle controls
    // do not instantiate PanelToolTip popups on startup or popover open.
    readonly property var _closedPopup: ({ visible: false, text: "" })
    readonly property var popup: tipLoader.item ? tipLoader.item : _closedPopup

    anchors.fill: parent

    // The shell's own tooltip: its [tooltip] colours, its border, its
    // font, and a plain-text content item — the same popup every Omarchy
    // panel shows. Built lazily on first show and kept afterwards; only the
    // delay is ours (zero: the wait is `opening`'s).
    Loader {
        id: tipLoader
        anchors.fill: parent
        active: false
        sourceComponent: Component {
            PanelToolTip {
                delay: 0
            }
        }
    }

    Timer {
        id: opening
        interval: 500
        repeat: false
        onTriggered: {
            tooltipHost.opened = true
            tooltipHost.refresh()
        }
    }

    function refresh() {
        if (tooltipHost.text === "" || !(tooltipHost.hovered || tooltipHost.held)) {
            opening.stop()
            if (tipLoader.item) tipLoader.item.hide()
        } else if (tooltipHost.opened) {
            if (!tipLoader.active) tipLoader.active = true
            if (tipLoader.item) tipLoader.item.show(tooltipHost.text, 4000)
        } else if (!opening.running) {
            opening.start()
        }
    }
    function ended() {
        if (!tooltipHost.hovered && !tooltipHost.held) tooltipHost.opened = false
    }
    // A host built already hovered (one loaded on hover) never sees
    // `hovered` change, so it starts its wait here. Idle hosts schedule nothing.
    Component.onCompleted: {
        if (tooltipHost.hovered || tooltipHost.held) Qt.callLater(refresh)
    }
    onTextChanged: {
        if (tooltipHost.hovered || tooltipHost.held || tooltipHost.opened
                || (tipLoader.item && tipLoader.item.visible))
            Qt.callLater(refresh)
    }
    onHoveredChanged: {
        ended()
        Qt.callLater(refresh)
    }
    onHeldChanged: {
        ended()
        Qt.callLater(refresh)
    }
}
