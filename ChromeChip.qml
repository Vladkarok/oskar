import QtQuick

// Shared hit target, touch-growth, pointer-source observation, and hover/hold
// tooltip behaviour for every header/chrome chip (gear, dismiss, language,
// mode, paste, and emoji skin tone). Declared as the drawn chip's direct child
// so the caller owns every pixel and reads `containsMouse` and `pressed`.
//
// The root is the MouseArea itself, not a wrapper: Qt delivers no press to a
// child outside a wrapper item's bounds once the pointer has hovered, so a
// wrapped growth would be dead area (decisions §57).
//
// On Qt 6.11+, `clicked` is suppressed after an accepted `pressAndHold`, so
// `onReleased` dedupes the activation inside the grown target:
// - glyph chips (`holdHelp: true, holdActsOnRelease: true`): hold shows the
//   tooltip and releasing inside still activates (help-then-action);
// - text chips (`holdHelp: false`): hold shows no tooltip and releasing inside
//   still activates (a long press never loses the click);
// - peek chips (`holdHelp: true, holdActsOnRelease: false`): hold shows the
//   tooltip and emits `holdStarted`/`holdEnded`, while releasing does not
//   activate (tap acts, hold peeks).
MouseArea {
    id: chip

    // Accessible name, and default tooltip text when `tooltipText` is not set.
    property string text: ""
    // Tooltip text shown on hover/hold; set to "" for chips with no tooltip.
    property string tooltipText: chip.text
    // Per-side invisible growth of the hit target, InputProfile's
    // chromeHitGrowth shape.
    property var grow: ({ left: 0, right: 0, up: 0, down: 0 })
    property bool hoverShows: true
    property bool holdHelp: true
    property bool holdActsOnRelease: true
    // Optional dwell activation (decisions §54, §128): 1.5x typing delay with
    // leave-before-rearm latch and quiet bottom progress bar.
    property bool dwellActive: false
    property int dwellDelayMs: 800
    property color dwellAccent: "#88c0d0"
    // The help host, for the lab canary and the Quick Test to read.
    readonly property alias tooltip: help

    signal activated(int source)
    signal sourceObserved(int source)
    signal holdStarted()
    signal holdEnded()

    anchors { fill: parent }
    anchors.leftMargin: -chip.grow.left
    anchors.rightMargin: -chip.grow.right
    anchors.topMargin: -chip.grow.up
    anchors.bottomMargin: -chip.grow.down
    hoverEnabled: true
    property bool touchHeld: false
    property bool _heldGesture: false
    onPressed: function (mouse) {
        dwellTrigger.cancel()
        chip.sourceObserved(mouse.source)
    }
    onPressAndHold: {
        _heldGesture = true
        if (chip.holdHelp) {
            touchHeld = true
            chip.holdStarted()
        }
    }
    onReleased: function (mouse) {
        var wasHeld = _heldGesture
        var showedHelp = touchHeld
        _heldGesture = false
        touchHeld = false
        if (showedHelp) chip.holdEnded()
        if (wasHeld && (!showedHelp || chip.holdActsOnRelease)
                && mouse.x >= 0 && mouse.x <= width
                && mouse.y >= 0 && mouse.y <= height)
            chip.activated(mouse.source)
    }
    onCanceled: {
        var showedHelp = touchHeld
        _heldGesture = false
        touchHeld = false
        if (showedHelp) chip.holdEnded()
    }
    onClicked: function (mouse) { chip.activated(mouse.source) }
    Accessible.role: Accessible.Button
    Accessible.name: chip.text

    DwellTrigger {
        id: dwellTrigger
        anchors.fill: undefined
        x: chip.grow.left
        y: chip.grow.up
        width: Math.max(0, chip.width - chip.grow.left - chip.grow.right)
        height: Math.max(0, chip.height - chip.grow.up - chip.grow.down)
        active: chip.dwellActive
        hovered: chip.containsMouse
        canTrigger: chip.enabled && !chip.pressed
        delayMs: chip.dwellDelayMs
        accentColor: chip.dwellAccent
        onTriggered: chip.activated(Qt.MouseEventNotSynthesized)
    }

    HoverTooltip {
        id: help
        // The drawn chip's own rectangle, not the grown target: the
        // tooltip places itself against the chip it names.
        anchors.leftMargin: chip.grow.left
        anchors.rightMargin: chip.grow.right
        anchors.topMargin: chip.grow.up
        anchors.bottomMargin: chip.grow.down
        text: chip.tooltipText
        hovered: chip.tooltipText !== "" && chip.containsMouse && chip.hoverShows
        held: chip.tooltipText !== "" && chip.touchHeld
    }
}
