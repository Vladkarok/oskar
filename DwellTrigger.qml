import QtQuick
import "Dwell.js" as Dwell

// Reusable non-input dwell timer + progress underline for chrome chips,
// menus, emoji tiles, and settings controls (decisions §54, §121, §128).
// Thin shell over Dwell.chromeStep: declares NO MouseArea of its own, latches
// on physical press or activation (and when becoming active while hovered),
// and animates a normalized 0..1 progress value so dynamic width changes never
// overflow chip bounds.
Item {
    id: trigger

    property bool active: false
    property bool hovered: false
    property bool canTrigger: true
    property int delayMs: Dwell.DELAY_DEFAULT_MS
    // Chrome controls default to 1.5x typing delay; direct content picks
    // (e.g. emoji tiles) set chromeScale: false to use the typing delay.
    property bool chromeScale: true
    property color accentColor: "#88c0d0"
    // Optional identity key for recycled delegates (e.g. EmojiPage grid tiles):
    // changing the key under a hovered tile resets countdown & latch cleanly.
    property string resetKey: ""

    signal triggered()

    readonly property int effectiveDelay: chromeScale
        ? Dwell.chromeDelayFor(delayMs) : Dwell.delayFor(delayMs)
    property var _state: Dwell.chromeInitial()
    property real _progress: 0

    anchors.fill: parent
    visible: active && effectiveDelay > 0

    function _ctx() {
        return {
            active: trigger.active && trigger.visible,
            hovered: trigger.hovered,
            canTrigger: trigger.canTrigger,
            delayMs: trigger.effectiveDelay
        }
    }

    function _run(event) {
        var step = Dwell.chromeStep(trigger._state, event, trigger._ctx())
        trigger._state = step.state
        if (step.op === "arm") {
            dwellTimer.stop()
            fillAnim.stop()
            trigger._progress = 0
            bar.visible = true
            fillAnim.duration = step.ms
            fillAnim.restart()
            dwellTimer.interval = step.ms
            dwellTimer.restart()
        } else if (step.op === "cancel") {
            dwellTimer.stop()
            fillAnim.stop()
            trigger._progress = 0
            bar.visible = false
        } else if (step.op === "fire") {
            dwellTimer.stop()
            fillAnim.stop()
            trigger._progress = 0
            bar.visible = false
            trigger.triggered()
        }
    }

    // Called by the host on physical press/click/toggle so releasing the button
    // never re-arms dwell and double-fires while the pointer stays parked.
    function latch() { _run("press") }
    function cancel() { _run("press") }

    onHoveredChanged: _run("hover")
    onActiveChanged: _run("active")
    onVisibleChanged: _run("active")
    onCanTriggerChanged: _run("canTrigger")
    onEffectiveDelayChanged: _run("delay")
    onResetKeyChanged: _run("reset")

    Timer {
        id: dwellTimer
        repeat: false
        onTriggered: trigger._run("fire")
    }

    Rectangle {
        id: bar
        visible: false
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        height: 2
        width: Math.max(0, Math.round(trigger.width * trigger._progress))
        radius: 1
        color: trigger.accentColor

        NumberAnimation {
            id: fillAnim
            target: trigger
            property: "_progress"
            from: 0
            to: 1
            duration: trigger.effectiveDelay
        }
    }
}
