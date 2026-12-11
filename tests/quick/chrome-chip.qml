import QtQuick
import QtTest
import "../.."

// The header's glyph chrome (gear, dismiss) on a real MouseArea under Qt
// Quick Test, offscreen: one activation per gesture whether Qt delivers
// clicked or suppresses it after an accepted hold, the release outside
// acting nothing, the invisible hit growth, and the tooltip's hover gate
// versus its hold arm (decisions §57).
// Run: qmltestrunner -import tests/quick/stubs -input tests/quick/chrome-chip.qml
Item {
    id: root
    width: 300; height: 200
    property var sources: []
    property var pressSources: []
    property var holdEvents: []

    Rectangle {
        id: box
        x: 100; y: 80; width: 30; height: 30
        ChromeChip {
            id: chip
            text: "Settings"
            hoverShows: true
            onSourceObserved: function (source) { root.pressSources.push(source) }
            onActivated: function (source) { root.sources.push(source) }
            onHoldStarted: root.holdEvents.push("start")
            onHoldEnded: root.holdEvents.push("end")
        }
    }

    TestCase {
        name: "ChromeChip"
        when: windowShown

        function init() {
            root.sources = []
            root.pressSources = []
            root.holdEvents = []
            chip.text = "Settings"
            chip.tooltipText = Qt.binding(function () { return chip.text })
            chip.grow = { left: 0, right: 0, up: 0, down: 0 }
            chip.hoverShows = true
            chip.holdHelp = true
            chip.holdActsOnRelease = true
            mouseMove(root, 5, 5)
            wait(50)
        }

        function test_click_activates_once_with_its_source() {
            mouseClick(chip, 15, 15)
            compare(root.sources.length, 1)
            compare(root.sources[0], Qt.MouseEventNotSynthesized)
            compare(root.pressSources.length, 1)
            compare(root.pressSources[0], Qt.MouseEventNotSynthesized)
        }

        function test_press_observes_source_before_release() {
            mousePress(chip, 15, 15)
            compare(root.pressSources.length, 1)
            compare(root.sources.length, 0)
            mouseRelease(chip, 15, 15)
            compare(root.sources.length, 1)
        }

        function test_hold_then_release_inside_activates_once() {
            mousePress(chip, 15, 15)
            wait(1000)
            verify(chip.tooltip.held, "the hold arms the tooltip")
            mouseRelease(chip, 15, 15)
            compare(root.sources.length, 1)
            verify(!chip.tooltip.held)
        }

        function test_hold_released_outside_acts_nothing() {
            mousePress(chip, 15, 15)
            wait(1000)
            mouseMove(chip, 80, 15, -1, Qt.LeftButton)
            mouseRelease(chip, 80, 15)
            compare(root.sources.length, 0)
            verify(!chip.tooltip.held)
        }

        function test_short_press_released_outside_acts_nothing() {
            mousePress(chip, 15, 15)
            mouseMove(chip, 80, 15, -1, Qt.LeftButton)
            mouseRelease(chip, 80, 15)
            compare(root.sources.length, 0)
        }

        function test_growth_widens_the_target_not_the_chip() {
            // 5px left of the drawn chip: dead with no growth ...
            mouseClick(box, -5, 15)
            compare(root.sources.length, 0)
            // ... live once the hit grows 6px to the left, after a hover
            // as well (a wrapper item would drop that press) ...
            chip.grow = { left: 6, right: 0, up: 0, down: 0 }
            mouseMove(root, 5, 5)
            wait(600)
            mouseClick(box, -5, 15)
            compare(root.sources.length, 1)
            // ... while the drawn chip and the tooltip's anchor stay put.
            compare(box.width, 30)
            compare(chip.width, 36)
            compare(chip.tooltip.mapToItem(box, 0, 0).x, 0)
            compare(chip.tooltip.width, 30)
        }

        function test_hover_opens_the_tooltip_after_the_wait() {
            mouseMove(chip, 15, 15)
            wait(200)
            verify(!chip.tooltip.popup.visible, "not before the wait")
            tryVerify(function () { return chip.tooltip.popup.visible }, 1000)
            compare(chip.tooltip.popup.text, "Settings")
            mouseMove(root, 5, 5)
            tryVerify(function () { return !chip.tooltip.popup.visible }, 1000)
        }

        function test_hover_is_gated_but_the_hold_is_not() {
            chip.hoverShows = false
            mouseMove(chip, 15, 15)
            wait(800)
            verify(!chip.tooltip.popup.visible, "a gated hover shows nothing")
            mousePress(chip, 15, 15)
            tryVerify(function () { return chip.tooltip.popup.visible }, 2000)
            mouseRelease(chip, 15, 15)
            compare(root.sources.length, 1)
        }

        function test_text_chip_hold_acts_without_tooltip() {
            chip.holdHelp = false
            chip.hoverShows = false
            mousePress(chip, 15, 15)
            wait(1000)
            verify(!chip.tooltip.held, "text chip hold must not arm tooltip")
            verify(!chip.tooltip.popup.visible)
            mouseRelease(chip, 15, 15)
            compare(root.sources.length, 1, "long press inside a text chip still activates")
            compare(root.holdEvents, [])
        }

        function test_peek_chip_hold_peeks_without_activating_on_release() {
            chip.hoverShows = false
            chip.holdActsOnRelease = false
            mousePress(chip, 15, 15)
            wait(1000)
            verify(chip.tooltip.held, "peek hold arms the tooltip")
            compare(root.holdEvents, ["start"])
            mouseRelease(chip, 15, 15)
            compare(root.holdEvents, ["start", "end"])
            compare(root.sources.length, 0, "releasing a peek hold must not paste")
            verify(!chip.tooltip.held)
        }

        function test_empty_tooltip_text_never_shows_popup() {
            chip.tooltipText = ""
            mouseMove(chip, 15, 15)
            wait(700)
            verify(!chip.tooltip.popup.visible, "empty tooltipText suppresses popup")
        }
    }
}
