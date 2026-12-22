pragma Singleton
import QtQuick

// The helper's side of the socket, enough of it for Keyboard.qml to reach
// `inputReady` and type: each command line gets the reply the real one
// sends, and the key lines are recorded for the test to judge.
QtObject {
    id: helper

    property var socket: null
    property var log: []            // every `down` and `up` line, in order
    property var held: ({})         // position -> true while down
    property int violations: 0      // a second `down`, or an `up` of nothing

    property var replies: []
    property int generation: 0
    property string identity: ""
    property int group: 0

    function reset() {
        log = []
        held = {}
        violations = 0
    }

    function heldNames() { return Object.keys(held).sort().join(",") }

    function reply(line) {
        replies.push(line)
        Qt.callLater(flushReplies)
    }

    function flushReplies() {
        var queued = replies
        replies = []
        for (var i = 0; i < queued.length; i++) socket.parser.read(queued[i])
    }

    function write(text) {
        var lines = String(text).split("\n")
        for (var i = 0; i < lines.length; i++)
            if (lines[i] !== "") command(lines[i])
    }

    function command(line) {
        var words = line.split(/[\t ]/)
        var verb = words[0]
        if (verb === "hello") reply("hello " + words[1])
        else if (verb === "seat") reply("seat\t" + JSON.stringify({
            keyboards: [{ name: "kbd", main: true, active_layout_index: group,
                layout: "us,ua", variant: "", rules: "", model: "", options: "" }],
            safe: ["kbd"], kb_file: "", titles: {}
        }))
        else if (verb === "configure") configure(line.split("\t"))
        else if (verb === "caps") reply("caps\t" + generation + "\t" + words[1]
            + "\t" + words.slice(2).map(capsRecord).join("\u001E"))
        else if (verb === "down" || verb === "up") key(line, verb === "down", words[1])
        else if (verb === "ping") reply("pong")
        else reply("ok")
    }

    // The keymap identity is every field but the last, which is the group:
    // only a new identity compiles a new generation.
    function configure(fields) {
        var next = fields.slice(0, 7).join("\t")
        group = parseInt(fields[7])
        if (next !== identity) {
            identity = next
            generation++
            held = {}
        }
        reply("configured\t" + generation)
    }

    function key(line, down, position) {
        log.push(line)
        if (!!held[position] === down) violations++
        if (down) held[position] = true
        else delete held[position]
        reply("ok")
    }

    // Letters are two levels deep; AE03 alone carries a hold column.
    function capsRecord(position) {
        var levels = [position.toLowerCase(), position]
        if (position === "AE03") {
            levels = ["3", "#", "\u00a7", "\u20b4"]
        } else if (/^A[BCD]/.test(position)) {
            var row = position.charCodeAt(1) - 65
            var letter = String.fromCharCode(97 + (row * 10 + parseInt(position.slice(2))) % 26)
            levels = [letter, letter.toUpperCase()]
        }
        return [position].concat(levels.map(function (text) { return "t" + text }))
            .join("\u001F")
    }
}
