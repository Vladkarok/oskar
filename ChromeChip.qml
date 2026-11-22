import QtQuick

// The hit and the help of a header glyph chip (the gear, the dismiss),
// declared as the drawn chip's direct child. The caller keeps every pixel
// of the chip and reads `containsMouse` and `pressed` for its fills.
//
// The hit target grows invisibly in the touch profile (negative margins;
// the drawn chip never moves), and every activation reports its pointer
// source so auto can learn touch (decisions §57). In mouse the growth is
// exactly zero. The root is the MouseArea itself, not a wrapper: Qt
// delivers no press to a child outside a wrapper item's bounds once the
// pointer has hovered, so a wrapped growth would be dead area.
//
// A touch-and-hold names the glyph the hover otherwise would, and the
// release still acts: help-then-action, one gesture, the click never
// suppressed. The hold flag is UNCONDITIONAL and the action rides
// release-or-click deduped: on Qt 6.11.2 clicked is suppressed after an
// accepted pressAndHold, so a hold's release must act itself, inside the
// grown target; and the flag may not depend on the profile, or a long
// MOUSE press would lose the click to the same suppression.
//
// Hover names the glyph only where the profile lets hover show
// (`hoverShows`): in touch the answer is the hold, and a possibly
// synthesized hover never shows one.
MouseArea {
    id: chip

    // The tooltip and the accessible name: one string, so the help a
    // pointer sees is the name a screen reader hears.
    property string text: ""
    // Per-side invisible growth of the hit target, InputProfile's
    // chromeHitGrowth shape.
    property var grow: ({ left: 0, right: 0, up: 0, down: 0 })
    property bool hoverShows: true
    // The help host, for the lab canary and the Quick Test to read.
    readonly property alias tooltip: help

    signal activated(int source)

    anchors { fill: parent }
    anchors.leftMargin: -chip.grow.left
    anchors.rightMargin: -chip.grow.right
    anchors.topMargin: -chip.grow.up
    anchors.bottomMargin: -chip.grow.down
    hoverEnabled: true
    property bool touchHeld: false
    onPressAndHold: touchHeld = true
    onReleased: function (mouse) {
        if (touchHeld
                && mouse.x >= 0 && mouse.x <= width
                && mouse.y >= 0 && mouse.y <= height)
            chip.activated(mouse.source)
        touchHeld = false
    }
    onCanceled: touchHeld = false
    onClicked: function (mouse) { chip.activated(mouse.source) }
    Accessible.role: Accessible.Button
    Accessible.name: chip.text

    HoverTooltip {
        id: help
        // The drawn chip's own rectangle, not the grown target: the
        // tooltip places itself against the glyph it names.
        anchors.leftMargin: chip.grow.left
        anchors.rightMargin: chip.grow.right
        anchors.topMargin: chip.grow.up
        anchors.bottomMargin: chip.grow.down
        text: chip.text
        hovered: chip.containsMouse && chip.hoverShows
        held: chip.touchHeld
    }
}
