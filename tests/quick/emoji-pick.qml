import QtQuick
import QtTest
import "../.."
import "../../EmojiPage.js" as EmojiGrid
import "../../InputProfile.js" as InputProfile

// The emoji page, its dwell triggers and the overlay coordinator under Qt
// Quick Test, offscreen: a pick from search results leaves the tile under the
// pointer the tile it was, so neither a parked rest nor a second click sends
// another emoji. Panel.qml cannot load here; the harness plays its part, the
// coordinator's beginEmojiPick before delivery and the settle once the paste
// is confirmed. The page gets its input facts from the coordinator alone,
// with nothing forwarded by hand.
// Run: qmltestrunner -import tests/quick/stubs \
//        -import tests/quick/emoji-pick-stubs -input tests/quick/emoji-pick.qml
Item {
    id: root
    width: 800; height: 600

    property var delivered: []
    property int settled: 0
    property bool armedAtDelivery: false
    property int pickArmSeq: 0
    property bool closeAfterPick: false

    QtObject {
        id: tk
        function space(n) { return n }
        property color foreground: "white"
        property color background: "black"
        property color accent: "#7aa2f7"
        property color urgent: "red"
        property color muted: "gray"
        property color cardSurfaceColor: "#222"
        property color cardBorderColor: "#555"
        property color cardHintColor: "#aaa"
        property color lockedInk: "black"
        property color selectedAccentFill: "#335"
        property color popupsBackground: "#222"
        property color safeAccentOnPanel: "#7aa2f7"
        property real panelRadius: 8
        property real cornerRadius: 4
        property int normalBorderWidth: 1
        property int focusBorderWidth: 2
        property real hoverFillAlpha: 0.08
        property real normalFillAlpha: 0.04
        property real pressedFillAlpha: 0.22
        property string fontFamily: "sans"
        property int fontBody: 14
        property int fontBodySmall: 12
        property real spacingSm: 4
        property real spacingMd: 8
        property real spacingLg: 12
    }

    SettingsSurfaces {
        id: overlaySurfaces
        dwellActive: true
        dwellDelayMs: 400
        onClearEmojiQueryRequested: page.query = ""
    }

    EmojiPage {
        id: page
        surfaces: overlaySurfaces
        visible: overlaySurfaces.emojiOpen
        tokens: tk
        hostWidth: 800; hostHeight: 600; fullOverlayHeight: 600
        onEmojiChosen: function (entry) {
            root.pickArmSeq = overlaySurfaces.beginEmojiPick()
            root.armedAtDelivery = overlaySurfaces.emojiSearchArmed
            root.delivered = root.delivered.concat([entry.emoji])
            settle.restart()
        }
    }

    // The clipboard round trip between a pick and its settling, shorter than
    // the dwell delay so a re-armed tile has time to fire.
    Timer {
        id: settle
        interval: 150
        onTriggered: {
            overlaySurfaces.emojiPickSettled(root.pickArmSeq, root.closeAfterPick)
            root.settled += 1
        }
    }

    TestCase {
        name: "EmojiPick"
        when: windowShown

        property var grid: null
        property string expected: ""

        function findGrid(item) {
            for (var i = 0; i < item.children.length; i++) {
                var child = item.children[i]
                if (String(child).indexOf("QQuickGridView") === 0) return child
                var found = findGrid(child)
                if (found) return found
            }
            return null
        }

        function init() {
            mouseMove(root, 799, 599)
            overlaySurfaces.closeEmoji()
            overlaySurfaces.toggleEmoji()
            grid = findGrid(page)
            verify(grid, "the page has its grid")
            overlaySurfaces.armEmojiSearch()
            page.query = "red heart"
            wait(100)
            root.delivered = []
            root.settled = 0
            root.closeAfterPick = false
            expected = page.gridEntries[0].emoji
            verify(expected !== EmojiGrid.groupEntries(EmojiGrid.allEntries(),
                page.activeGroup)[0].emoji,
                "clearing the query would change the first tile")
        }

        function cleanup() {
            settle.stop()
        }

        function test_parked_rest_picks_once() {
            mouseMove(grid, grid.cellWidth * 0.45, grid.cellHeight * 0.45)
            tryCompare(root, "settled", 1, 2000)
            // Several dwell delays with the pointer still on the tile.
            wait(1500)
            compare(root.delivered, [expected])
            compare(root.armedAtDelivery, false)
            compare(page.query, "red heart")
        }

        function test_second_click_picks_the_same_tile() {
            mouseClick(grid, grid.cellWidth * 0.45, grid.cellHeight * 0.45)
            tryCompare(root, "settled", 1, 2000)
            mouseClick(grid, grid.cellWidth * 0.45, grid.cellHeight * 0.45)
            tryCompare(root, "settled", 2, 2000)
            compare(root.delivered, [expected, expected])
            compare(root.armedAtDelivery, false)
        }

        function test_late_settle_spares_a_search_armed_again_data() {
            return [{ tag: "stays open", close: false },
                { tag: "close after pick", close: true }]
        }

        function test_late_settle_spares_a_search_armed_again(data) {
            root.closeAfterPick = data.close
            mouseClick(grid, grid.cellWidth * 0.45, grid.cellHeight * 0.45)
            compare(root.delivered, [expected])
            compare(root.settled, 0)
            overlaySurfaces.armEmojiSearch()
            mouseMove(root, 799, 599)
            tryCompare(root, "settled", 1, 2000)
            verify(page.visible)
            verify(page.searchArmed)
        }

        function test_close_after_pick_closes_the_page() {
            root.closeAfterPick = true
            mouseClick(grid, grid.cellWidth * 0.45, grid.cellHeight * 0.45)
            tryCompare(root, "settled", 1, 2000)
            verify(!page.visible)
        }

        function test_input_facts_come_from_the_coordinator() {
            compare(page.dwellActive, true)
            compare(page.dwellDelayMs, 400)
            compare(page.searchArmed, true)
            // No affordances known yet: the mouse defaults.
            compare(page.tooltipHoverShows, true)
            compare(page.minTargetPx, 0)
            compare(page.touchMode, false)
            overlaySurfaces.inputAfford = InputProfile.affordances("touch")
            compare(page.tooltipHoverShows, false)
            compare(page.minTargetPx, 44)
            compare(page.touchMode, true)
            overlaySurfaces.inputAfford = ({})
            overlaySurfaces.dwellActive = false
            compare(page.dwellActive, false)
            overlaySurfaces.dwellActive = true
        }

        function test_escape_clears_the_kept_query() {
            mouseClick(grid, grid.cellWidth * 0.45, grid.cellHeight * 0.45)
            tryCompare(root, "settled", 1, 2000)
            compare(page.query, "red heart")
            overlaySurfaces.armEmojiSearch()
            overlaySurfaces.escapeEmoji()
            compare(page.query, "")
            verify(page.visible)
        }

        function test_fresh_open_clears_the_kept_query() {
            mouseClick(grid, grid.cellWidth * 0.45, grid.cellHeight * 0.45)
            tryCompare(root, "settled", 1, 2000)
            compare(page.query, "red heart")
            overlaySurfaces.closeEmoji()
            overlaySurfaces.toggleEmoji()
            compare(page.query, "")
        }
    }
}
