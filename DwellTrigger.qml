import QtQuick
import "Dwell.js" as Dwell

// Reusable non-input dwell timer + progress underline for chrome chips,
// menus, emoji tiles, and settings controls (decisions §54, §128).
// Declares NO MouseArea of its own — observes the host control's existing
// `hovered` state so click-target audits never see duplicate or overlapping
// areas. Latches after firing until `hovered` turns false (leave-before-rearm).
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

    signal triggered()

    readonly property int effectiveDelay: chromeScale
        ? Dwell.chromeDelayFor(delayMs) : Dwell.delayFor(delayMs)
    property bool latched: false

    anchors.fill: parent
    visible: active && effectiveDelay > 0

    function cancel() {
        dwellTimer.stop()
        fillAnim.stop()
        bar.width = 0
        bar.visible = false
    }

    function arm() {
        if (!trigger.active || !trigger.canTrigger || !trigger.hovered || trigger.latched)
            return
        bar.width = 0
        bar.visible = true
        fillAnim.duration = Math.max(1, trigger.effectiveDelay)
        fillAnim.restart()
        dwellTimer.interval = Math.max(1, trigger.effectiveDelay)
        dwellTimer.restart()
    }

    onHoveredChanged: {
        if (hovered) {
            arm()
        } else {
            latched = false
            cancel()
        }
    }
    onActiveChanged: {
        if (!active) {
            latched = false
            cancel()
        } else if (hovered) {
            arm()
        }
    }
    onCanTriggerChanged: {
        if (!canTrigger) cancel()
        else if (hovered && active && !latched) arm()
    }
    onVisibleChanged: {
        if (!visible) {
            latched = false
            cancel()
        }
    }
    onEffectiveDelayChanged: {
        if (dwellTimer.running) arm()
    }

    Timer {
        id: dwellTimer
        repeat: false
        onTriggered: {
            if (!trigger.active || !trigger.canTrigger || !trigger.hovered) {
                trigger.cancel()
                return
            }
            trigger.latched = true
            trigger.cancel()
            trigger.triggered()
        }
    }

    Rectangle {
        id: bar
        visible: false
        anchors.left: parent.left
        anchors.bottom: parent.bottom
        height: 2
        width: 0
        radius: 1
        color: trigger.accentColor

        NumberAnimation {
            id: fillAnim
            target: bar
            property: "width"
            from: 0
            to: trigger.width
            duration: trigger.effectiveDelay
        }
    }
}
