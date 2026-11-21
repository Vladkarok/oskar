// The follow decision's exits, one reading at a time: what SeatFollow
// returns for a seat with no readable keyboard, a reading the settle guard
// holds, one it follows and learns an anchor from, the click's own echo,
// the kb_file arms, and the language button. The programs are read as the
// keyboard runs them: in order. Run with tools/run-tests.sh — no
// compositor, no display.
import QtQml
import "../SeatFollow.js" as Follow
import "../SettleGuard.js" as SettleGuard
import "../SeatMotion.js" as SeatMotion
import "../HelperReplies.js" as Replies
import "../ChordAcks.js" as ChordAcks
import "../KeyboardSession.js" as Session
import "../ModifierReducer.js" as Modifiers
import "harness.js" as T

QtObject {
    function kbd(name, main, group, layout) {
        return { name: name, main: main, active_layout_index: group,
            layout: layout || "us,ua", variant: ",", rules: "evdev",
            model: "pc105", options: "grp:alt_shift_toggle" }
    }

    // A follow record with the helper's inventory delivered.
    function known(names, anchor) {
        var s = Follow.initial()
        s = Follow.put(s, "keyboards", names)
        s = Follow.put(s, "inventorySeen", true)
        s = Follow.put(s, "firstKeyboard", names[0] || "")
        return Follow.put(s, "anchor", anchor || "")
    }

    function facts(devices, extra) {
        var f = { op: "seatFacts", devices: devices, kbFile: "",
            titles: { us: "English (US)", ua: "Ukrainian" }, moved: "", motion: null }
        for (var k in extra) f[k] = extra[k]
        return f
    }

    function ctx(extra) {
        var c = { now: 50000, remembered: 0, runtimeDir: "/run/user/1000",
            userKeymapFile: "", kbFileExists: false, shared: 0 }
        for (var k in extra) c[k] = extra[k]
        return c
    }

    function ops(r) {
        return r.actions.map(function (a) { return a.op })
    }

    function named(r, op) {
        return r.actions.filter(function (a) { return a.op === op })
    }

    function projected(r) {
        var out = {}
        named(r, "project").forEach(function (a) { out[a.key] = a.value })
        return out
    }

    // A record whose settle window stands: the establishing reading at `at`.
    function established(names, anchor, group, at) {
        var s = known(names, anchor)
        return Follow.put(s, "settle", SettleGuard.decide(s.settle, group, at).state)
    }

    Component.onCompleted: {
        T.test("no readable keyboard: the titles merge and the switch set empties, nothing else", function () {
            var s = Follow.put(known(["kbd"], "kbd"), "switchSet", ["kbd"])
            var r = Follow.reading(s, facts([kbd("power-button", false, 0),
                kbd("hl-virtual-keyboard-fcitx5", true, 1)]), ctx())
            T.deepEqual(ops(r), ["titles", "follow"])
            T.equal(r.actions[1].key, "switchSet")
            T.deepEqual(r.state.switchSet, [])
            T.equal(r.state.group, 0, "no group taken from a pseudo-device")
            T.equal(Follow.hasReading(s, [kbd("power-button", false, 0)]), false)
        })

        T.test("a followed reading: projections, then the group, then one configure, in that order", function () {
            var r = Follow.reading(known(["kbd-a"], "kbd-a"),
                facts([kbd("kbd-a", true, 1)]), ctx())
            T.deepEqual(ops(r), ["titles", "follow", "project", "log", "follow",
                "follow", "project", "project", "project", "project", "project",
                "project", "project", "project", "project", "project", "follow", "configure"])
            T.deepEqual(r.actions.filter(function (a) { return a.op === "follow" })
                .map(function (a) { return a.key }),
                ["switchSet", "settle", "anchor", "group"])
            T.deepEqual(r.state.switchSet, ["kbd-a"])
            T.equal(r.state.group, 1)
            var p = projected(r)
            T.deepEqual(p.layoutCodes, ["us", "ua"])
            T.equal(p.activeLayoutCode, "ua")
            T.equal(p.xkbLayouts, "us,ua")
            T.equal(p.xkbOptions, "grp:alt_shift_toggle")
            T.deepEqual(named(r, "configure")[0], { op: "configure", group: 1 })
            T.equal(named(r, "recheck").length, 0)
            T.equal(named(r, "persistDevice").length, 0, "the anchor did not change")
        })

        T.test("held by the settle guard: the followed group is configured and the re-read armed", function () {
            // Established on 0 at 1000; at 2000 another keyboard than the
            // anchor holds the flag on 1 — an uncommanded flip in the window.
            var s = established(["kbd-a", "kbd-b"], "kbd-a", 0, 1000)
            var r = Follow.reading(s, facts([kbd("kbd-a", false, 1),
                kbd("kbd-b", true, 1)]), ctx({ now: 2000 }))
            T.equal(named(r, "recheck").length, 1)
            T.deepEqual(named(r, "configure")[0].group, 0, "the held group")
            T.equal(r.state.group, 0)
            T.equal(projected(r).activeLayoutCode, "us", "the caps stay on the held group")
            T.equal(ops(r).indexOf("recheck") < ops(r).indexOf("configure"), true)
            // The seat's flag teaches the anchor even on a held reading.
            T.deepEqual(named(r, "persistDevice").map(function (a) { return a.name }), ["kbd-b"])
            T.equal(r.state.anchor, "kbd-b")
            // The same flip a quiesce later is followed, and arms nothing.
            var later = Follow.reading(r.state, facts([kbd("kbd-a", false, 1),
                kbd("kbd-b", true, 1)]), ctx({ now: 2000 + SettleGuard.QUIESCE_MS }))
            T.equal(named(later, "recheck").length, 0)
            T.equal(named(later, "configure")[0].group, 1)
            T.equal(Follow.RECHECK_MS, SettleGuard.QUIESCE_MS + 100)
        })

        T.test("a held lone move teaches no anchor; a followed one does, once", function () {
            // The panel reads kbd-a; kbd-b moved alone inside the window.
            var base = [kbd("kbd-a", false, 0), kbd("kbd-b", false, 0),
                kbd("hl-virtual-keyboard-fcitx5", true, 0)]
            var after = [kbd("kbd-a", false, 0), kbd("kbd-b", false, 1),
                kbd("hl-virtual-keyboard-fcitx5", true, 0)]
            var motion = { base: base, candidate: "kbd-b", gap: false }
            var s = established(["kbd-a", "kbd-b"], "kbd-a", 0, 1000)
            var held = Follow.reading(s, facts(after, { moved: "kbd-b", motion: motion }),
                ctx({ now: 2000 }))
            T.equal(named(held, "recheck").length, 1, "not the keyboard the panel reads")
            T.equal(named(held, "persistDevice").length, 0)
            T.equal(held.state.anchor, "kbd-a")
            // Outside the window the same move is followed and becomes the anchor.
            var outside = Follow.reading(known(["kbd-a", "kbd-b"], "kbd-a"),
                facts(after, { moved: "kbd-b", motion: motion }), ctx())
            T.equal(named(outside, "configure")[0].group, 1)
            T.deepEqual(named(outside, "persistDevice").map(function (a) { return a.name }), ["kbd-b"])
            T.equal(outside.state.anchor, "kbd-b")
            T.equal(ops(outside).indexOf("persistDevice") < ops(outside).lastIndexOf("configure"), true)
            // Read again with the anchor learned: nothing to persist.
            var again = Follow.reading(outside.state, facts(after), ctx())
            T.equal(named(again, "persistDevice").length, 0)
        })

        T.test("inside the window a lone move of the keyboard the panel reads is followed when no click was made", function () {
            var base = [kbd("kbd-a", false, 0), kbd("kbd-b", false, 0),
                kbd("hl-virtual-keyboard-fcitx5", true, 0)]
            var after = [kbd("kbd-a", false, 1), kbd("kbd-b", false, 0),
                kbd("hl-virtual-keyboard-fcitx5", true, 0)]
            var motion = { base: base, candidate: "kbd-a", gap: false }
            var s = established(["kbd-a", "kbd-b"], "kbd-a", 0, 1000)
            var r = Follow.reading(s, facts(after, { moved: "kbd-a", motion: motion }),
                ctx({ now: 2000 }))
            T.equal(named(r, "recheck").length, 0)
            T.equal(named(r, "configure")[0].group, 1)
            T.equal(r.state.settle.armed, true, "the window stands")
            // After a click in the window the same move is held: churn looks the same.
            var clicked = Follow.click(Follow.put(s, "switchSet", ["kbd-a", "kbd-b"]),
                0, 2, 1500).state
            var h = Follow.reading(clicked, facts(after, { moved: "kbd-a", motion: motion }),
                ctx({ now: 2000 }))
            T.equal(named(h, "recheck").length, 1)
            T.equal(named(h, "configure")[0].group, 0)
        })

        T.test("the click's echo: recorded as commanded within 500 ms, followed at once in the window", function () {
            var s = Follow.put(established(["kbd-a", "kbd-b"], "kbd-a", 0, 1000),
                "switchSet", ["kbd-a", "kbd-b"])
            var c = Follow.click(s, 1, 2, 1200)
            T.deepEqual(c.actions.map(function (a) { return a.op === "send" ? a.line : a.key }),
                ["settle", "switch\tkbd-a\t1", "switch\tkbd-b\t1"])
            var e = Follow.layoutEvent(c.state, "kbd-a", 1, 1203)
            T.equal(e.state.motion.commanded, true, "the click's own move")
            T.equal(e.ask, true)
            T.equal(e.actions.filter(function (a) { return a.op === "quietAt" }).length, 0,
                "an echo is never a candidate")
            T.equal(Follow.layoutEvent(c.state, "kbd-a", 1,
                1200 + SettleGuard.ECHO_MS).state.motion.commanded, false, "too late")
            var r = Follow.reading(e.state, facts([kbd("kbd-a", false, 1),
                kbd("kbd-b", true, 1)]), ctx({ now: 1210 }))
            T.equal(named(r, "recheck").length, 0, "the click is never held")
            T.equal(named(r, "configure")[0].group, 1)
        })

        T.test("a layout event: virtual and pseudo devices ask nothing, a lone safe move waits its quiet", function () {
            // A reading before the move: the base the lone mover is judged against.
            var s = Follow.judge(known(["kbd-a"], "kbd-a"), [kbd("kbd-a", false, 0)]).state
            T.equal(Follow.layoutEvent(s, "hl-virtual-keyboard-oskar-daemon", 1, 10).ask, false)
            T.equal(Follow.layoutEvent(s, "power-button", 1, 10).ask, false)
            T.equal(Follow.layoutEvent(s, "", NaN, 10).ask, true, "a nameless event asks")
            var e = Follow.layoutEvent(s, "kbd-a", 1, 10)
            T.equal(e.ask, true)
            T.deepEqual(e.actions.map(function (a) { return a.op }), ["follow", "quietAt"])
            T.equal(e.actions[1].at, 10 + SeatMotion.QUIET_MS)
            var early = Follow.quiet(e.state, 100)
            T.equal(early.ask, false)
            T.deepEqual(early.actions.map(function (a) { return a.op }), ["follow", "quietAt"])
            var q = Follow.quiet(e.state, 10 + SeatMotion.QUIET_MS)
            T.equal(q.ask, true)
            var j = Follow.judge(q.state, [kbd("kbd-a", false, 1)])
            T.equal(j.moved, "kbd-a")
            T.equal(j.motion.candidate, "kbd-a")
        })

        T.test("kb_file: the published keymap feeds the user's own source back", function () {
            var r = Follow.reading(known(["kbd"], "kbd"), facts([kbd("kbd", true, 0)],
                { kbFile: "/run/user/1000/oskar/keymap.xkb" }),
                ctx({ userKeymapFile: "/home/u/my.xkb", shared: 3 }))
            var p = projected(r)
            T.equal(p.xkbFile, "/home/u/my.xkb")
            T.equal(p.userKeymapObserved, undefined, "not an observation of the user's setting")
            T.equal(named(r, "rearmShare").length, 0)
        })

        T.test("kb_file: anything else is the user's live setting, and re-arms a share made before", function () {
            var s = known(["kbd"], "kbd")
            var devices = [kbd("kbd", true, 0)]
            var r = Follow.reading(s, facts(devices, { kbFile: "/home/u/my.xkb" }),
                ctx({ kbFileExists: true, shared: 3 }))
            var p = projected(r)
            T.equal(p.userKeymapObserved, true)
            T.equal(p.userKeymapLiteral, "/home/u/my.xkb")
            T.equal(p.userKeymapFile, "/home/u/my.xkb")
            T.equal(p.xkbFile, "/home/u/my.xkb")
            T.equal(named(r, "rearmShare").length, 1)
            T.equal(ops(r).indexOf("rearmShare") < ops(r).indexOf("configure"), true)
            // Nothing shared yet: nothing to re-arm.
            T.equal(named(Follow.reading(s, facts(devices, { kbFile: "/home/u/my.xkb" }),
                ctx({ kbFileExists: true })), "rearmShare").length, 0)
            // An explicit empty is an observation too.
            var empty = projected(Follow.reading(s, facts(devices), ctx({ shared: 3 })))
            T.equal(empty.userKeymapObserved, true)
            T.equal(empty.userKeymapLiteral, "")
            T.equal(empty.xkbFile, "")
            // A substring of the published path is the user's, not ours.
            var lookalike = projected(Follow.reading(s, facts(devices,
                { kbFile: "/home/u/run/user/1000/oskar/keymap.xkb" }), ctx({ kbFileExists: true })))
            T.equal(lookalike.userKeymapObserved, true)
            T.equal(lookalike.xkbFile, "/home/u/run/user/1000/oskar/keymap.xkb")
        })

        T.test("kb_file: a setting that names no file keeps its literal and configures from RMLVO", function () {
            var r = Follow.reading(known(["kbd"], "kbd"), facts([kbd("kbd", true, 0)],
                { kbFile: "/gone/keymap.xkb" }), ctx({ kbFileExists: false, shared: 3 }))
            var p = projected(r)
            T.equal(p.userKeymapLiteral, "/gone/keymap.xkb", "the restore puts the literal back")
            T.equal(p.userKeymapFile, "")
            T.equal(p.xkbFile, "")
            T.equal(named(r, "warn").length, 1)
            T.equal(named(r, "rearmShare").length, 1)
        })

        T.test("unseated: a seat with no readable keyboard gets one configure from the held defaults", function () {
            var s = { chordAcks: ChordAcks.initial(), session: Session.initial(),
                modifierState: Modifiers.initialState(), inputReady: false,
                serviceIncompatible: false, capsFactsFailed: false,
                socketReconnected: false, follow: Follow.put(Follow.initial(), "ask", "asked") }
            s.chordAcks = ChordAcks.sent(s.chordAcks, "seat")
            var line = "seat\t" + JSON.stringify({ keyboards: [kbd("power-button", false, 0)],
                safe: [], kb_file: "", titles: {} })
            var r = Replies.dispatch(s, line, { groupCount: 1, capsPositions: "AD01", now: 0 })
            var o = r.actions.map(function (a) { return a.op })
            T.equal(o.indexOf("configureUnseated") > o.indexOf("seatFacts"), true)
            var f = r.actions.filter(function (a) { return a.op === "seatFacts" })[0]
            var reading = Follow.reading(r.state.follow, f, ctx())
            T.equal(named(reading, "configure").length, 0, "the reading configures nothing")
            T.equal(r.state.follow.inventorySeen, true)
            T.equal(r.state.follow.ask, "idle")
            // No seat backend at all: the switch set empties the same way.
            var u = Replies.apply({ follow: Follow.put(Follow.initial(), "switchSet", ["kbd"]) },
                { op: "seatUnavailable" })
            T.deepEqual(u.follow.switchSet, [])
        })

        T.test("the language button: bounded by the list, inert without a switch set", function () {
            var s = Follow.put(known(["kbd"], "kbd"), "switchSet", ["kbd"])
            T.equal(Follow.click(s, 2, 2, 0).actions.length, 0, "out of range")
            T.equal(Follow.click(s, -1, 2, 0).actions.length, 0)
            T.equal(Follow.click(known(["kbd"], "kbd"), 1, 2, 0).actions.length, 0, "no switch set")
            var c = Follow.click(s, 1, 2, 77)
            T.equal(c.state.settle.commanded, 1)
            T.equal(c.state.settle.echoAt, 77)
            T.deepEqual(c.state.settle.echoSet, ["kbd"])
        })

        T.test("the inventory seeds the anchor once, and never over one already known", function () {
            var fresh = Follow.inventory(Follow.initial(), ["kbd-a", "kbd-b"])
            T.equal(fresh.state.anchor, "kbd-a")
            T.equal(fresh.state.firstKeyboard, "kbd-a")
            var seeded = Follow.inventory(Follow.put(Follow.initial(), "anchor", "remembered"),
                ["kbd-a"])
            T.equal(seeded.state.anchor, "remembered")
            var later = Follow.inventory(fresh.state, ["kbd-b"])
            T.deepEqual(later.state.keyboards, ["kbd-b"])
            T.equal(later.state.firstKeyboard, "kbd-a")
            T.deepEqual(later.actions.map(function (a) { return a.key }), ["keyboards"])
        })

        T.test("a new connection resets the settle world, keeps the record's other fields", function () {
            var s = Follow.put(established(["kbd"], "kbd", 1, 1000), "group", 1)
            var c = Follow.connected(s)
            T.equal(c.settle.followed, -1)
            T.equal(c.settle.armed, false)
            T.equal(c.group, 1)
            T.equal(c.anchor, "kbd")
            var gone = Follow.reconnected(Follow.put(s, "motion",
                SeatMotion.reading(SeatMotion.initial(), [kbd("kbd", true, 1)]).state))
            T.equal(gone.state.motion.gap, true)
        })

        Qt.exit(T.report("seat follow"))
    }
}
