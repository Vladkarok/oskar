.pragma library
.import "KeyboardSession.js" as Session
.import "LayoutDevices.js" as Devices
.import "SettleGuard.js" as SettleGuard
.import "SeatMotion.js" as SeatMotion

// The seat as the panel sees it: which safe keyboard is read, which group
// is followed and which is held, who the anchor is, and what goes out
// because of it (a configure, the language button's switches, a persisted
// device, the settle guard's re-read, a re-armed share). One pure module
// over one state record; LayoutDevices (the tiers), SettleGuard (the
// post-reconnect window) and SeatMotion (who moved alone, over time) are
// the decisions it composes, each with its own suite.
//
// Every step returns { state, actions } in HelperReplies' vocabulary
// (decisions §110): `actions` is an ordered program Keyboard.qml runs
// verbatim against live state, and the record's own writes are actions
// too (`follow { key, value }`, applied to the record's CURRENT value), so
// a configure whose write drops the connection, and the reset that drop
// runs, are seen by every write after it exactly as the program orders
// them.
//
// The record (`follow` in the reply state):
//   settle         the restart-settle guard (SettleGuard.js)
//   motion         who moved on the seat, over time (SeatMotion.js)
//   ask            the seat request coalescer: "idle", "asked" (one
//                  `seat` outstanding) or "again" (asked, and something
//                  changed since the ask went out)
//   keyboards      the helper's positively identified keyboards (`safe`)
//   inventorySeen  whether a `seat` reply has delivered that list yet
//   firstKeyboard  the list's first name at that first delivery
//   anchor         the keyboard the seat last typed on (§115)
//   switchSet      the devices the language button moves (§34)
//   group          the group the panel follows and configures
//
// Actions a reading adds to HelperReplies' set, each { op, … }:
//   follow { key, value }    write one record field (a key of FIELDS)
//   titles { titles }        merge layout titles into the panel's map
//   project { key, value }   write one panel projection (a key of
//                            PROJECTIONS) the bindings draw from
//   recheck                  arm the settle guard's one re-read
//                            (RECHECK_MS from now)
//   persistDevice { name }   a new anchor: persist it for the next start
//   rearmShare               the compositor dropped the published keymap:
//                            share it again (ShareQueue.displaced)
//   configure { group }      configure the helper from the projections,
//                            at `group`
//   send { line }            one command (the language button's switches)
//   log / warn { args }      one journal line

/// The record's fields a `follow` action may name.
var FIELDS = ["settle", "motion", "ask", "keyboards", "inventorySeen",
    "firstKeyboard", "anchor", "switchSet", "group"]

/// The panel properties a `project` action may name.
var PROJECTIONS = ["layoutCodes", "xkbRules", "xkbModel", "xkbLayouts",
    "xkbVariants", "xkbOptions", "xkbFile", "userKeymapObserved",
    "userKeymapLiteral", "userKeymapFile", "activeLayoutCode"]

/// When the settle guard's re-read runs after a held reading: one quiesce
/// later, plus margin, so the re-read is the second agreeing sighting a
/// genuine external switch deserves.
var RECHECK_MS = SettleGuard.QUIESCE_MS + 100

function initial() {
    return {
        settle: SettleGuard.initial(),
        motion: SeatMotion.initial(),
        ask: "idle",
        keyboards: [],
        inventorySeen: false,
        firstKeyboard: "",
        anchor: "",
        switchSet: [],
        group: 0
    }
}

function copy(state) {
    var s = state || initial()
    return {
        settle: s.settle,
        motion: s.motion,
        ask: s.ask,
        keyboards: s.keyboards,
        inventorySeen: s.inventorySeen,
        firstKeyboard: s.firstKeyboard,
        anchor: s.anchor,
        switchSet: s.switchSet,
        group: s.group
    }
}

/// One field written; everything else as it was.
function put(state, key, value) {
    var out = copy(state)
    out[key] = value
    return out
}

function program(state) {
    return { state: copy(state), actions: [] }
}

function emit(p, action) {
    if (action.op === "follow") p.state = put(p.state, action.key, action.value)
    p.actions.push(action)
}

function set(p, key, value) {
    emit(p, { op: "follow", key: key, value: value })
}

function project(p, key, value) {
    emit(p, { op: "project", key: key, value: value })
}

function result(p) {
    return { state: p.state, actions: p.actions }
}

/// A genuinely new helper connection: the settle guard's world resets
/// (SettleGuard.connected). Applied to the live record by the `followConnected`
/// action, so it lands exactly where the hello's program puts it.
function connected(state) {
    return put(state, "settle", SettleGuard.connected((state || initial()).settle))
}

/// The helper has no seat backend: nothing to switch, so the language button
/// draws disabled as well as acting inert. The next good reading refills it.
function unavailable(state) {
    return put(state, "switchSet", [])
}

/// The helper connection is gone (dropped, or reconnected under a fresh
/// hello): its events die with it (SeatMotion.reconnected).
function reconnected(state) {
    var p = program(state)
    set(p, "motion", SeatMotion.reconnected(p.state.motion))
    return result(p)
}

/// The `seat` reply's `safe` list. The first delivery also names the
/// first keyboard, and seeds the anchor from it when nothing better is
/// known (a remembered device seeds it at start instead).
function inventory(state, names) {
    var p = program(state)
    set(p, "keyboards", names)
    if (!p.state.inventorySeen) {
        set(p, "inventorySeen", true)
        set(p, "firstKeyboard", names.length > 0 ? names[0] : "")
        if (!p.state.anchor)
            set(p, "anchor", p.state.firstKeyboard)
    }
    return result(p)
}

/// One `event\tlayout` push: `device` moved to `group` at `now`. Every
/// device but a virtual keyboard is recorded in SeatMotion BEFORE the
/// reading it triggers — pseudo-devices too, as evidence of a burst — with
/// whether the move was the echo of the panel's own click (SettleGuard.isEcho,
/// ECHO_MS). Returns { state, actions, ask }: `ask` when the move asks for
/// a fresh reading — any typed device, or a nameless event. The helper's own
/// virtual keyboard, an IME's and every pseudo-device ask nothing: which
/// TYPED device may answer is LayoutDevices' decision.
function layoutEvent(state, device, group, now) {
    var p = program(state)
    var name = String(device || "").trim()
    if (name !== "") {
        var moved = SeatMotion.event(p.state.motion, name,
            SettleGuard.isEcho(p.state.settle, name, group, now),
            now, p.state.keyboards)
        set(p, "motion", moved.state)
        if (moved.confirmAt >= 0) emit(p, { op: "quietAt", at: moved.confirmAt })
    }
    var r = result(p)
    r.ask = name === "" || Devices.isTyped(name)
    return r
}

/// The quiet timer's tick (SeatMotion.quiet). Returns { state, actions, ask }:
/// `ask` when the lone-looking move stayed alone and the next reading
/// judges it; a candidate still waiting re-arms the timer instead.
function quiet(state, now) {
    var p = program(state)
    var q = SeatMotion.quiet(p.state.motion, now)
    set(p, "motion", q.state)
    if (!q.ask && q.confirmAt >= 0) emit(p, { op: "quietAt", at: q.confirmAt })
    var r = result(p)
    r.ask = q.ask
    return r
}

/// A seat reading, judged for motion (SeatMotion.reading). Returns
/// { state, actions, moved, motion }: `moved` is the newest mover from
/// before this reading, `motion` the lone-move question it answers.
function judge(state, devices) {
    var p = program(state)
    var mover = String((p.state.motion || SeatMotion.initial()).mover || "")
    var judged = SeatMotion.reading(p.state.motion, devices)
    set(p, "motion", judged.state)
    var r = result(p)
    r.moved = mover
    r.motion = judged.motion
    return r
}

/// Whether a reading has a keyboard `reading` can follow (§5): without
/// one there is no group to follow and the switch set empties.
function hasReading(state, devices) {
    return Devices.hasReading(devices, (state || initial()).keyboards)
}

/// Two selections, deliberately different. The reading (group, layout
/// list, RMLVO) comes from whichever typed keyboard the evidence
/// favours: the seat's active keyboard if a filtered device holds it,
/// then a filtered keyboard that moved by itself (alone in time, not
/// the panel's own click, the only one changed — judge
/// asks SeatMotion, and HelperReplies hands the answer over with the reading),
/// then the anchor learned before, then layout progress. The
/// compositor keeps XKB group state per device and announces a layout
/// move not only for deliberate switches but also for hotplug, keymap
/// (re)application and input-config reloads, so an event's device is
/// evidence only when it moved alone — and the flag is what "which
/// device will the next physical key come from" actually means. It
/// moves on every real keypress, which keeps the reading from going
/// stale after the user switches devices.
///
/// The switch target (the devices the language button advances) comes
/// from those same two tiers. At startup the named tier is seeded by the
/// helper's positive physical-device list; a real layout event replaces
/// it. Advancing a guessed device would let a false positive (e.g. a
/// mouse) become the permanent switch target, with the indicator reading
/// it forever after and the label no longer saying what typing produced.
/// Until there is positive evidence, the language button does nothing.
///
/// The active-keyboard flag (`main`) is literally the seat's current
/// keyboard. It only counts inside the filtered list: with an IME
/// running, fcitx5's virtual keyboard re-emits the keys and holds it
/// (on the owner's seat it never leaves), and it lands on this helper's
/// own device right after typing — which is why a keyboard that moved
/// by itself is the other way the anchor is learned. Residual windows
/// no reading can close: hotplug or a mouse's media keys can take the
/// flag until the next physical keypress, and the flag alone does not
/// prove the device was typed on rather than merely plugged in. The
/// upstream fix is an event
/// when the seat's current keyboard changes, or a seat-level layout
/// concept; Sway's keyboard groups are the prior art.
///
/// One caveat the reading cannot answer: tied-at-zero devices are
/// assumed to share the seat's RMLVO, which holds unless the user
/// configures per-device keymaps (device:name { kb_layout }). Which
/// device answers and which ones the button moves is decided in
/// LayoutDevices.js, where it is tested (tests/layout-devices.qml
/// carries the zoo).
///
/// One seat reading through the follow decision. `facts` is HelperReplies'
/// `seatFacts` action: { devices, kbFile, titles, moved, motion }. `ctx`:
///   now          the panel's clock
///   remembered   the persisted group (LayoutDevices' restart fallback)
///   runtimeDir   XDG_RUNTIME_DIR, for the published keymap's identity
///   userKeymapFile   the user's own kb_file as the panel holds it, after
///                the recovery seed ran (§46)
///   kbFileExists whether the reading's kb_file names a file; asked only
///                when it is neither empty nor the published keymap (§114)
///   shared       the generation this panel last shared (ShareQueue), 0
///                when none
///
/// The exits, in order: no readable keyboard (only the switch set
/// empties); a held reading (the last followed group is configured and the
/// re-read armed); a followed one (its group configured, and a lone mover
/// or the seat's flag on a safe keyboard learned as the anchor). Either
/// way the kb_file arm runs: the published keymap feeds the user's own
/// source back; anything else is a live observation of the user's setting,
/// a dead path among them, and re-arms the share when this panel had
/// shared before.
function reading(state, facts, ctx) {
    var p = program(state)
    // Merged before the selection can bail out: the names are a property
    // of the machine's xkb rules, not of which keyboard answers today.
    emit(p, { op: "titles", titles: facts.titles })

    var anchor = p.state.anchor
    var picked = Devices.select(facts.devices, anchor, p.state.keyboards,
        ctx.remembered, facts.moved, facts.motion)
    // Written unconditionally: a refresh that finds no safe target must
    // not leave the language button aiming at a device that has gone
    // missing or was never safe to advance.
    set(p, "switchSet", picked.switchSet)
    // No readable keyboard: no group to follow. The configure typing
    // needs comes from the held defaults (HelperReplies' seat reply emits
    // configureUnseated once per helper world).
    if (!picked.reading) return result(p)

    var reading = picked.reading
    var detected = String(reading.layout || "us").split(",")
        .map(function (code) { return String(code || "").trim() })
        .filter(function (code) { return code.length > 0 })
    if (detected.length) project(p, "layoutCodes", detected)
    var configGroup = (typeof picked.group === "number" && picked.group >= 0)
        ? picked.group : (reading.active_layout_index || 0)
    emit(p, { op: "log", args: ["[oskar] layout reading:", reading.name,
        "group:", configGroup, "named:", anchor || "(none)",
        "lone:", picked.lone || "(none)", "remembered:", ctx.remembered] })
    // The restart-settle guard (§53, §115): for a short window after the
    // establishing configure that follows a helper (re)connect, an
    // UNcommanded group flip is Hyprland's own keymap re-application churn
    // — a fresh vkb registration makes the compositor re-apply keymaps, a
    // devices read can return the reading keyboard at its pre-churn group,
    // and following that echo once split the seat (ITE keyboards on the
    // clicked group, at Translated back on 0) while dragging `remembered`
    // onto the churn. The click's own switches (click) are never gated:
    // only this FOLLOW is. On hold, the panel keeps configuring the group
    // it followed last — so the vkb, the caps, the group and `remembered`
    // (persisted from configure acks) all stay on the clicked group, and
    // one re-read after the quiesce interval supplies the second agreeing
    // reading a genuine external switch deserves to be followed on. The
    // establishing configure itself is never held, which keeps the
    // remembered tie-breaker answering on a cold start (SettleGuard.decide's
    // first arm). Nor is a lone move of the keyboard the panel already
    // reads, while no click was made in the window: that is the user's own
    // toggle.
    var settle = SettleGuard.decide(p.state.settle, configGroup, ctx.now,
        Devices.loneAnchor(picked, anchor))
    set(p, "settle", settle.state)
    if (!settle.follow) {
        emit(p, { op: "log", args: ["[oskar] settle guard: holding group",
            settle.held, "— uncommanded reading", configGroup,
            "inside the post-reconnect window"] })
        configGroup = settle.held
        emit(p, { op: "recheck" })
    }
    // Sticky, and only from typing evidence: the seat's own flag on a safe
    // keyboard, or a safe keyboard that moved by itself — the latter only
    // once its move is followed (LayoutDevices.anchorAfter). The flag lands
    // on the helper's virtual keyboard for a moment after every OSK
    // keystroke, so "no answer" has to mean "keep what we knew".
    var learned = Devices.anchorAfter(picked, settle.follow)
    if (learned) {
        if (learned !== p.state.anchor)
            emit(p, { op: "persistDevice", name: learned })
        set(p, "anchor", learned)
    }
    var active = (configGroup !== (reading.active_layout_index || 0))
        ? Devices.activeLayoutForGroup(reading, configGroup)
        : Devices.activeLayout(reading)
    project(p, "xkbRules", String(reading.rules || ""))
    project(p, "xkbModel", String(reading.model || ""))
    project(p, "xkbLayouts", String(reading.layout || ""))
    project(p, "xkbVariants", String(reading.variant || ""))
    project(p, "xkbOptions", String(reading.options || ""))
    keymapSource(p, facts.kbFile, ctx)

    // Always follow the system: adopting the layout once and freezing
    // would leave the caps showing the previous alphabet after a switch
    // made with Caps Lock or the bar indicator. The group is the
    // compositor's own index, never the code's position in the list: a
    // repeated code (`us,us` with distinct variants) would find only the
    // first twin. The code is a label.
    var codeShown = active || detected[0] || ""
    if (codeShown) {
        project(p, "activeLayoutCode", codeShown)
        set(p, "group", configGroup)
        emit(p, { op: "configure", group: configGroup })
    }
    return result(p)
}

/// The kb_file arm of a reading (§35, §46, §114). A kb_file that is the
/// helper's own published keymap is not an input to the helper: feeding it
/// back would compile our own output and freeze the layout list, so the
/// compositor's configured RMLVO stays the source and the published file
/// stays the compositor's copy of the result. A kb_file the USER set is a
/// real input and is passed on. When the compositor is on the published
/// keymap the helper is fed whatever the user had configured — remembered,
/// or recovered from the helper's sidecar after a shell that died without
/// its destruction hook — so `kb_layout` edits and a custom keymap both
/// keep working. When it is NOT on the published keymap, something dropped
/// it: a `hyprctl reload` for a theme change resets a runtime `kb_file` to
/// whatever the config file says, and the configure that follows is
/// byte-identical, so the helper's generation never moves and the
/// once-per-generation guard would never fire again. Re-arm instead.
///
/// Exact identity, never a substring: a user's own file under a directory
/// ending in our suffix is the user's, and the substring test adopted it
/// as ours.
function keymapSource(p, kbFile, ctx) {
    var file = String(kbFile || "")
    if (Session.isPublishedKeymap(file, ctx.runtimeDir)) {
        project(p, "xkbFile", String(ctx.userKeymapFile || ""))
        return
    }
    // A live observation of the user's own setting — including an
    // explicit empty: from here the recovery seed stays silent.
    project(p, "userKeymapObserved", true)
    project(p, "userKeymapLiteral", file)
    // The live arm of the existence rule: a compositor setting that names
    // a file which does not exist — a foreign runtime's published map,
    // deleted with it while this panel watched — is not a user keymap
    // either, and adopting it wedges every later configure exactly like
    // the seed's dead path. Emptied, this reading compiles from RMLVO and
    // the share points the compositor back at the published keymap.
    if (file !== "" && ctx.kbFileExists !== true) {
        emit(p, { op: "warn", args: ["[oskar] the compositor's kb_file names a"
            + " keymap that no longer exists; configuring from"
            + " RMLVO instead:", file] })
        file = ""
    }
    project(p, "userKeymapFile", file)
    project(p, "xkbFile", file)
    if (ctx.shared !== 0) emit(p, { op: "rearmShare" })
}

/// The language button: move every device in the switch set to one
/// ABSOLUTE group (§34). Bounded against the layout list as it stands now
/// (`layoutCount`), so a pick a configure shrank out of range is a no-op,
/// and inert without a switch set. The click is user intent: told to the
/// settle guard first, so its echo is followed at once inside the window
/// and any flip the guard was holding dies when the user clicks through
/// it. The compositor stores the group per device; the socket keeps the
/// moves ordered, and a refused one is corrected by the next reading.
function click(state, next, layoutCount, now) {
    var p = program(state)
    if (next < 0 || next >= layoutCount) return result(p)
    var targets = p.state.switchSet || []
    if (targets.length === 0) return result(p)
    set(p, "settle", SettleGuard.commanded(p.state.settle, next, now, targets))
    for (var i = 0; i < targets.length; i++)
        emit(p, { op: "send", line: "switch\t" + String(targets[i]) + "\t" + next })
    return result(p)
}
