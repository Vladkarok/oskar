import QtQuick
import QtTest
import Quickshell.Io
import "../.."

// The real Keyboard.qml over a fake helper, under Qt Quick Test, offscreen:
// pointer events go in on real caps, and the lines the helper receives (or
// the panel state, for the caps that send none) are what is judged. The
// press reducer's own sequences are tests/cap-press.qml's; here it is the
// wiring between Qt's hover and press delivery and that reducer.
// Run: qmltestrunner -import tests/quick/stubs \
//   -import tests/quick/keyboard-press-stubs -input tests/quick/keyboard-press.qml
Item {
    id: root
    width: 900; height: 420

    Theme { id: panelTheme }
    Keyboard {
        id: keyboard
        theme: panelTheme
        availableWidth: 880
        dwellDelayMs: 400
    }

    TestCase {
        name: "KeyboardPress"
        when: windowShown

        // A cap delegate is found afresh each time: a row rebuild replaces
        // every one of them.
        function findCap(item, matches) {
            for (var i = 0; i < item.children.length; i++) {
                var child = item.children[i]
                if (child.capData !== undefined && child.hitLeft !== undefined
                        && matches(child.capData))
                    return child
                var found = findCap(child, matches)
                if (found) return found
            }
            return null
        }
        function keyCap(key) {
            return findCap(keyboard, function (cap) { return cap.key === key })
        }
        function letterCap(position) {
            return findCap(keyboard, function (cap) {
                return !cap.key && cap.xkb === position
            })
        }
        function hover(cap) { mouseMove(cap, cap.width / 2, cap.height / 2) }
        function driftOff(cap) { mouseMove(cap, cap.width + 25, cap.height / 2) }
        function park() {
            mouseMove(root, root.width - 1, root.height - 1)
            wait(30)
        }

        function init() {
            tryCompare(keyboard, "inputReady", true, 5000)
            park()
            keyboard.effectiveInputProfile = "mouse"
            keyboard.dwellEnabled = false
            keyboard.releaseModifiers()
            if (keyboard.page !== "main") keyboard.setMainPage()
            if (keyboard.fnOn) keyboard.applyModifierEvent({ type: "fnClick" })
            if (keyboard.capsOn) keyboard.applyModifierEvent({ type: "capsClick" })
            wait(20)
            FakeHelper.reset()
        }
        function cleanup() {
            park()
            compare(FakeHelper.violations, 0, "every down has its one up")
            compare(FakeHelper.heldNames(), "", "nothing stays held")
        }

        function test_click_types_once() {
            mouseClick(letterCap("AC01"))
            compare(FakeHelper.log, ["down AC01", "up AC01"])
        }

        function test_driftBackWhileHeld() {
            keyboard.dwellEnabled = true
            keyboard.triggerSpecial({ key: "ctrl" }, false)
            var cap = letterCap("AC03")
            hover(cap)
            wait(20)
            mousePress(cap)
            wait(20)
            driftOff(cap)
            wait(20)
            hover(cap)
            wait(900)
            compare(FakeHelper.log, ["down LCTL", "down AC03"],
                "a held key is not a rest")
            mouseRelease(cap)
            wait(30)
            park()
            compare(FakeHelper.log, ["down LCTL", "down AC03", "up AC03", "up LCTL"])
        }

        function test_drift_onto_a_neighbour_while_held_types_nothing_more() {
            keyboard.dwellEnabled = true
            var cap = letterCap("AC03")
            hover(cap)
            wait(20)
            mousePress(cap)
            wait(20)
            driftOff(cap)
            wait(900)
            compare(FakeHelper.log, ["down AC03"])
            mouseRelease(cap, cap.width + 25, cap.height / 2)
            park()
            compare(FakeHelper.log, ["down AC03", "up AC03"])
        }

        function test_release_after_a_drift_back_arms_the_rest() {
            keyboard.dwellEnabled = true
            var cap = letterCap("AC03")
            hover(cap)
            wait(20)
            mousePress(cap)
            driftOff(cap)
            hover(cap)
            mouseRelease(cap)
            wait(600)
            compare(FakeHelper.log, ["down AC03", "up AC03", "down AC03", "up AC03"])
        }
    }
}
