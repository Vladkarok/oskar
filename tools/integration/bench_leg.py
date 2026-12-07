#!/usr/bin/env python3
"""Numbers, not verdicts: the real panel's latencies and costs in the lab.

The desk leg's frame hosts the REAL Panel.qml from the tree (private config
and state dirs, the tree's helper on the session socket); this leg reuses
it, adds timestamp hooks to the hosted shell, and drives it with QMP input
from the lab host. Every interval is measured inside the guest on ONE clock
(CLOCK_REALTIME): the kernel's evdev timestamp of the physical event (the
QMP tablet's button, the QMP keyboard's Caps), the panel's own Date.now()
marks (group, caps facts, frameSwapped of its window), and the moment a raw
tty client read the typed byte. QMP's own delay on the host is outside
every interval.

Metrics (lower is better; ms unless named otherwise):

  type_press_to_byte    tablet button press -> the byte in a raw tty client
  toggle_to_group       physical Caps (grp:caps_toggle) -> panel group moves
  toggle_to_facts       ... -> the caps' facts for the new group arrive
  toggle_to_frame       ... -> the first frame swapped after those facts
  open_to_frame         panel.opened = true -> its first visible frame
  cold_load             quickshell spawned -> the panel component completed
                        (the first run after a boot reads a cold disk: noise)
  panel_load            the panel component built again, warm (Loader)
  cold_first_frame      first open -> its first visible frame
  cpu_idle_open_pct     shell / helper CPU, panel open, nobody touching it
  cpu_idle_closed_pct   the same, panel closed
  cpu_ms_per_key        shell / helper CPU time per typed click
  cpu_ms_per_toggle     shell / helper CPU time per followed toggle
  rss_open_kb, rss_after_kb, rss_growth_kb, fds, threads

Screenshots of fixed states on defaults (en, ua, emoji page, settings) are
cropped to the hosted shell's layers and copied to the output directory for
tools/bench/visual-diff.py.

  OSK_BENCH_OUT=<dir> python3 tools/integration/bench_leg.py
      (host side; the lab must be up: tools/lab.sh session -- ...)
"""

import json
import os
import random
import statistics
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import desk_leg as D  # noqa: E402
from hold_column import Failure, wait_for  # noqa: E402

D.FRAME_SCRIPT = "bench_leg.py"

EVLOG = f"{D.GUEST_RUNTIME}/osk-bench-evdev.log"
EVPROBE = "/tmp/osk-bench-evdev.py"
TYPED_T = "/tmp/osk-bench-typed.log"
READER_T = "/tmp/osk-bench-reader.py"
TYPE_N = int(os.environ.get("OSK_BENCH_TYPE_N", "60"))
TOGGLE_N = int(os.environ.get("OSK_BENCH_TOGGLE_N", "24"))
OPEN_N = int(os.environ.get("OSK_BENCH_OPEN_N", "10"))

# --------------------------------------------------------------------------
# The guest half: the desk frame, with marks.
# --------------------------------------------------------------------------

_QML_STATE = """\
    property var benchMarks: []
    property var benchProbe: null
    function benchMark(kind, value) {
        if (benchMarks.length < 50000) benchMarks.push([kind, Date.now(), value])
    }
    function benchArm() {
        var kb = keyboard()
        if (!kb) return false
        if (benchProbe) return true
        kb.groupCursorChanged.connect(function () {
            benchMark("group", kb.groupCursor) })
        kb.capsFactsChanged.connect(function () {
            var f = kb.capsFacts && kb.capsFacts.AD01
                && kb.capsFacts.AD01.length > 0
                ? String(kb.capsFacts.AD01[0].text) : null
            benchMark("facts", f) })
        kb.inputReadyChanged.connect(function () {
            benchMark("ready", kb.inputReady) })
        panel.openedChanged.connect(function () {
            benchMark("opened", panel.opened) })
        // The emoji page rides the settings overlay, another window: its
        // own frames ("oframe"), its open state and its query.
        var page = findAll(panel, function (o) {
            return o.query !== undefined && o.emojiChosen !== undefined }, [], 0)[0]
        if (page) {
            page.queryChanged.connect(function () { benchMark("query", page.query) })
            var oprobe = Qt.createQmlObject(
                'import QtQuick\n'
                + 'Item {\n'
                + '  id: probe\n'
                + '  signal swapped(bool shown)\n'
                + '  property var w: Window.window\n'
                + '  property var hooked: null\n'
                + '  onWChanged: hook()\n'
                + '  Component.onCompleted: hook()\n'
                + '  function hook() {\n'
                + '    if (!w || hooked === w) return\n'
                + '    hooked = w\n'
                + '    w.frameSwapped.connect(function () { probe.swapped(true) })\n'
                + '  }\n'
                + '}\n', page, "benchOverlayProbe")
            oprobe.swapped.connect(function () { benchMark("oframe", true) })
        }
        panel.emojiOpenChanged.connect(function () {
            benchMark("emoji", panel.emojiOpen) })
        if (panel.placedChanged)
            panel.placedChanged.connect(function () {
                benchMark("placed", panel.placed) })
        // Every line the helper sends, by its first word: the toggle's
        // path through the protocol (the pushed event, the seat answer,
        // the configure ack) lands between the panel's own marks.
        var link = first(function (o) {
            return o.lineReceived !== undefined && o.rebuild !== undefined })
        if (link) link.lineReceived.connect(function (line) {
            var word = String(line).split(/[\t ]/)[0]
            benchMark("rx", word) })
        benchProbe = Qt.createQmlObject(
            'import QtQuick\\n'
            + 'Item {\\n'
            + '  id: probe\\n'
            + '  signal swapped(bool shown)\\n'
            + '  property var w: Window.window\\n'
            + '  property var hooked: null\\n'
            + '  onWChanged: { probe.swapped(false); hook() }\\n'
            + '  Component.onCompleted: hook()\\n'
            + '  function hook() {\\n'
            + '    if (!w || hooked === w) return\\n'
            + '    hooked = w\\n'
            + '    w.frameSwapped.connect(function () {\\n'
            + '      probe.swapped(probe.w ? probe.w.visible === true : false) })\\n'
            + '  }\\n'
            + '}\\n', kb, "benchProbe")
        benchProbe.swapped.connect(function (shown) { benchMark("frame", shown) })
        return true
    }

"""

_QML_CASES = """\
            case "bench-arm":
                log("bench-arm " + JSON.stringify({ armed: benchArm() }))
                break
            case "bench-marks":
                log("bench-marks " + JSON.stringify(benchMarks))
                benchMarks = []
                break
            case "bench-open":
                benchMark("open-cmd", 0)
                panel.opened = true
                log("bench-open {}")
                break
            case "bench-rects": {
                // What the overlay window draws besides the band, in its own
                // (full-screen) coordinates: the settings popover and the
                // emoji page, when shown.
                var rectOf = function (o) {
                    if (!o || o.visible !== true || o.width <= 0) return null
                    var p = o.mapToItem(null, 0, 0)
                    return [p.x, p.y, o.width, o.height]
                }
                var host = layerHost()
                var pop = host ? findAll(host, function (o) {
                    return String(o).indexOf("SettingsPopover") === 0 }, [], 0)[0] : null
                var page = first(function (o) {
                    return o.query !== undefined && o.emojiChosen !== undefined })
                log("bench-rects " + JSON.stringify({ popover: rectOf(pop),
                                                       emoji: rectOf(page) }))
                break
            }
            case "bench-reload": {
                // The panel component torn down and built again, warm:
                // the part of a shell start that is the panel's own.
                var t0 = Date.now()
                panelLoader.active = false
                var t1 = Date.now()
                panelLoader.active = true
                var t2 = Date.now()
                log("bench-reload " + JSON.stringify({ unload: t1 - t0,
                                                        load: t2 - t1,
                                                        loaded: panel !== null }))
                break
            }
            case "bench-close":
                panel.close()
                log("bench-close {}")
                break
"""


def _patch_frame():
    qml = D.SHELL_QML
    anchor = "    FileView {\n"
    assert qml.count(anchor) == 1
    qml = qml.replace(anchor, _QML_STATE + anchor)
    anchor = '            case "state":\n'
    assert qml.count(anchor) == 1
    qml = qml.replace(anchor, _QML_CASES + anchor)
    anchor = '    Component.onCompleted: log("alive {}")\n'
    assert qml.count(anchor) == 1
    qml = qml.replace(anchor, '    Component.onCompleted: { benchMark("alive", 0); '
                      'log("alive {}") }\n')
    D.SHELL_QML = qml
    spawn = D._Hosted.__init__

    def init(self, repo, env, base):
        D._note(f"bench-spawn {time.time() * 1000:.1f}")
        spawn(self, repo, env, base)

    D._Hosted.__init__ = init


# --------------------------------------------------------------------------
# The host half.
# --------------------------------------------------------------------------

# Every EV_KEY event of every input device, kernel-stamped on CLOCK_REALTIME
# (EVIOCSCLOCKID), so it compares with the panel's Date.now() and the
# reader's time.time(). Runs as root in the guest (evdev nodes are root's).
_EVPROBE = r"""
import fcntl, glob, os, select, struct, sys
EVIOCSCLOCKID = 0x400445a0
fmt = "llHHi"
size = struct.calcsize(fmt)
fds = {}
for path in glob.glob("/dev/input/event*"):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    except OSError:
        continue
    fcntl.ioctl(fd, EVIOCSCLOCKID, struct.pack("i", 0))
    fds[fd] = path
out = open(sys.argv[1], "a", buffering=1)
out.write("probe-ready\n")
while True:
    ready, _, _ = select.select(list(fds), [], [])
    for fd in ready:
        try:
            data = os.read(fd, size * 64)
        except OSError:
            continue
        for at in range(0, len(data) - size + 1, size):
            sec, usec, kind, code, value = struct.unpack_from(fmt, data, at)
            if kind == 1:
                out.write(f"{sec * 1000 + usec / 1000:.3f} {code} {value} "
                          f"{fds[fd]}\n")
"""

_READER = r"""
import os, sys, time, tty
tty.setraw(0)
out = open(sys.argv[1], "a", buffering=1)
while True:
    data = os.read(0, 4096)
    if not data:
        break
    out.write(f"{time.time() * 1000:.3f} {data.hex()}\n")
"""

BTN_LEFT = 272
KEY_CAPSLOCK = 58


def _put(path, text):
    done = subprocess.run(["ssh", "-o", "BatchMode=yes", D.GUEST,
                           f"command cat > {path}"], input=text, text=True,
                          capture_output=True, timeout=30)
    if done.returncode != 0:
        raise Failure(f"cannot write {path} in the guest: {done.stderr}")


def start_probe():
    _put(EVPROBE, _EVPROBE)
    # Two calls: a pkill -f on a command line that also names the probe in
    # plain text would match, and kill, the very shell that starts it.
    stop_probe()
    D.guest(f"sudo -n rm -f {EVLOG}; sudo -n nohup python3 {EVPROBE} {EVLOG} "
            ">/dev/null 2>&1 & sleep 1; true")
    wait_for(lambda: "probe-ready" in D.guest(f"command cat {EVLOG}").stdout,
             10, "the evdev probe")


def guest_now():
    """The guest's CLOCK_REALTIME in ms: every cut-off is on the guest's clock,
    never the host's (they drift apart by more than a click's spacing)."""
    out = D.guest("date +%s%3N").stdout.strip()
    if not out.isdigit():
        raise Failure(f"cannot read the guest clock: {out!r}")
    return float(out)


def stop_probe():
    D.guest("sudo -n pkill -f '[o]sk-bench-evdev.py'; true")


def events(code, value):
    out = D.guest(f"command cat {EVLOG}").stdout.splitlines()
    found = []
    for line in out:
        parts = line.split()
        if len(parts) >= 3 and parts[1] == str(code) and parts[2] == str(value):
            found.append(float(parts[0]))
    return found


def launch_timed_oracle():
    D.guest("pkill -f '[k]itty --title=" + D.ORACLE + "' 2>/dev/null; "
            "omarchy-shell -q notifications dismissAll 2>/dev/null; "
            "pkill -f '[a]pp-id=org.omarchy.agent' 2>/dev/null; sleep 0.5; true")
    _put(READER_T, _READER)
    D.guest(f"rm -f {TYPED_T}; nohup kitty --title={D.ORACLE} python3 "
            f"{READER_T} {TYPED_T} >/dev/null 2>&1 & sleep 2.5; true")


def reads():
    """[(ms, bytes)] the raw tty client read, in order."""
    out = D.guest(f"command cat {TYPED_T} 2>/dev/null").stdout.splitlines()
    got = []
    for line in out:
        parts = line.split()
        if len(parts) == 2:
            got.append((float(parts[0]), bytes.fromhex(parts[1])))
    return got


def marks():
    return D.ask("bench-marks", timeout=60)


def proc(pids):
    """{pid: {rss_kb, hwm_kb, ticks, fds, threads}} for the given pids."""
    script = ("for p in " + " ".join(str(p) for p in pids) + "; do "
              "s=$(cut -d' ' -f14,15 /proc/$p/stat 2>/dev/null); "
              "r=$(awk '/^VmRSS/{print $2}' /proc/$p/status); "
              "h=$(awk '/^VmHWM/{print $2}' /proc/$p/status); "
              "t=$(awk '/^Threads/{print $2}' /proc/$p/status); "
              "f=$(command ls /proc/$p/fd 2>/dev/null | wc -l); "
              "echo $p $s $r $h $t $f; done")
    out = D.guest(script).stdout.splitlines()
    found = {}
    for line in out:
        f = line.split()
        if len(f) == 7:
            found[int(f[0])] = {"ticks": int(f[1]) + int(f[2]),
                                "rss_kb": int(f[3]), "hwm_kb": int(f[4]),
                                "threads": int(f[5]), "fds": int(f[6])}
    if len(found) != len(pids):
        raise Failure(f"cannot read /proc for {pids}: {out}")
    return found


def helper_pid():
    out = D.guest("pgrep -n -f '[o]skar/daemon/target/release/oskar-daemon'"
                  ).stdout.strip()
    if not out.isdigit():
        raise Failure("the tree's helper is not running in the guest")
    return int(out)


METRICS = {}


def record(name, unit, samples):
    samples = [s for s in samples if s is not None]
    if not samples:
        METRICS[name] = {"unit": unit, "n": 0, "error": "no samples"}
        return
    ordered = sorted(samples)
    median = statistics.median(ordered)
    METRICS[name] = {
        "unit": unit, "n": len(ordered),
        "min": round(ordered[0], 3),
        "p50": round(median, 3),
        "p95": round(ordered[min(len(ordered) - 1,
                                 int(round(0.95 * (len(ordered) - 1))))], 3),
        "max": round(ordered[-1], 3),
        "mad": round(statistics.median(abs(s - median) for s in ordered), 3),
    }
    print(f"bench {name}: {METRICS[name]}", flush=True)


def first_after(series, t, kind, pred=lambda v: True):
    for (k, at, value) in series:
        if k == kind and at >= t and pred(value):
            return at
    return None


def cpu_window(pids, seconds):
    before = proc(pids)
    time.sleep(seconds)
    after = proc(pids)
    return {p: (after[p]["ticks"] - before[p]["ticks"]) / 100.0 / seconds * 100
            for p in pids}, after


def crop_shot(name, pid):
    """The band's layer, plus whatever the overlay draws (the popover, the
    emoji page): never the desktop around them, whose clock, windows and
    notifications are not the panel's."""
    rects = list(D.layers(pid).get(D.PANEL_NS, []))
    if not rects:
        raise Failure(f"no panel layer to shoot for {name}")
    extra = D.ask("bench-rects")
    for key in ("popover", "emoji"):
        if extra.get(key):
            rects.append(tuple(int(round(v)) for v in extra[key]))
    # One file per region: a bounding box of the band and the popover
    # would carry the desktop between them.
    for index, (x, y, w, h) in enumerate(rects):
        path = f"{D.GUEST_RUNTIME}/osk-desk-bench-{name}-{index}.png"
        D.guest(f"grim -g '{x},{y} {w}x{h}' {path}")
        D.SHOTS.append(path)


def body():
    t_start = time.time() * 1000
    armed = D.ask("bench-arm")
    D.ask("bench-open")
    wait_for(lambda: D.state()["opened"] is True, 20, "the panel to open")
    wait_for(lambda: D.state()["ready"] is True, 90, "the keyboard to be ready")
    if not armed.get("armed"):
        if not D.ask("bench-arm").get("armed"):
            raise Failure("the bench hooks found no keyboard")
    s = D.state()
    pid = s["pid"]
    codes = s["codes"]
    if codes[s["group"]] != "us":
        D.ask(f"group {codes.index('us')}")
        wait_for(lambda: (lambda t: t["codes"][t["group"]] == "us"
                          and t["ready"])(D.state()), 30, "the us group")
    wait_for(lambda: D.PANEL_NS in D.layers(pid), 15, "the panel layer")
    hpid = helper_pid()
    pids = [pid, hpid]
    start_probe()

    # ---- cold start, from the frame's own log ----
    log = D.frame_log()
    spawn = [float(l.split()[2]) for l in log if " bench-spawn " in l]
    first = marks()
    alive = first_after(first, 0, "alive")
    opened = first_after(first, 0, "open-cmd")
    shown = first_after(first, opened or 0, "frame", lambda v: v is True)
    record("cold_load", "ms", [alive - spawn[-1]] if alive and spawn else [])
    record("cold_first_frame", "ms",
           [shown - opened] if shown and opened else [])

    # ---- idle, open ----
    time.sleep(3)
    cpu, snap = cpu_window(pids, 10)
    record("cpu_idle_open_pct.shell", "%", [cpu[pid]])
    record("cpu_idle_open_pct.helper", "%", [cpu[hpid]])
    record("rss_open_kb.shell", "kB", [snap[pid]["rss_kb"]])
    record("rss_open_kb.helper", "kB", [snap[hpid]["rss_kb"]])

    # ---- typing ----
    launch_timed_oracle()
    D.focus_oracle(pid)
    q = D.point_of("cap:AD01", pid)
    D.move(*q)
    time.sleep(0.4)
    before_reads = len(reads())
    t0 = guest_now()
    pre = proc(pids)
    rng = random.Random(7)
    for _ in range(TYPE_N):
        D.button(True)
        time.sleep(0.06)
        D.button(False)
        time.sleep(rng.uniform(0.18, 0.32))
    time.sleep(1.0)
    post = proc(pids)
    got = reads()[before_reads:]
    stamps = []
    for (at, data) in got:
        stamps.extend([at] * data.count(b"q"))
    presses = [t for t in events(BTN_LEFT, 1) if t >= t0]
    releases = [t for t in events(BTN_LEFT, 0) if t >= t0]
    if len(stamps) != TYPE_N or len(presses) != TYPE_N or len(releases) != TYPE_N:
        raise Failure(f"typing: {TYPE_N} clicks, {len(presses)} presses, "
                      f"{len(releases)} releases, {len(stamps)} q bytes read")
    record("type_press_to_byte", "ms", [b - p for b, p in zip(stamps, presses)])
    for p, name in ((pid, "shell"), (hpid, "helper")):
        record(f"cpu_ms_per_key.{name}", "ms",
               [(post[p]["ticks"] - pre[p]["ticks"]) * 10.0 / TYPE_N])
        record(f"rss_after_typing_kb.{name}", "kB", [post[p]["rss_kb"]])
        record(f"rss_growth_typing_kb.{name}", "kB",
               [post[p]["rss_kb"] - snap[p]["rss_kb"]])
    marks()  # drop the typing's frames

    # ---- the physical toggle, past the settle window ----
    time.sleep(11.0)
    t0 = guest_now()
    pre = proc(pids)
    rounds = TOGGLE_N - TOGGLE_N % len(codes) or len(codes)
    for _ in range(rounds):
        D.sendkey("caps_lock")
        time.sleep(1.5)
    post = proc(pids)
    series = marks()
    presses = [t for t in events(KEY_CAPSLOCK, 1) if t >= t0]
    if len(presses) != rounds:
        raise Failure(f"toggle: {rounds} sent, {len(presses)} Caps presses seen")
    to_group, to_facts, to_frame = [], [], []
    for t in presses:
        g = first_after(series, t, "group")
        f = first_after(series, t, "facts")
        fr = first_after(series, f, "frame") if f else None
        to_group.append(g - t if g and g - t < 1400 else None)
        to_facts.append(f - t if f and f - t < 1400 else None)
        to_frame.append(fr - t if fr and fr - t < 1400 else None)
    # The protocol between them: the helper's pushed event, its seat
    # answer, the configure ack the drawn facts wait for.
    for word in ("event", "seat", "configured"):
        stage = []
        for t in presses:
            at = first_after(series, t, "rx", lambda v, w=word: v == w)
            stage.append(at - t if at and at - t < 1400 else None)
        record(f"toggle_to_rx_{word}", "ms", stage)
    METRICS["_toggle_trace"] = {"presses": presses[:4], "marks": [
        m for m in series if m[0] != "frame" and presses
        and presses[0] - 5 <= m[1] <= presses[min(3, len(presses) - 1)] + 1400]}
    missed = sum(1 for v in to_group if v is None)
    record("toggle_to_group", "ms", to_group)
    record("toggle_to_facts", "ms", to_facts)
    record("toggle_to_frame", "ms", to_frame)
    record("toggle_missed", "count", [missed])
    for p, name in ((pid, "shell"), (hpid, "helper")):
        record(f"cpu_ms_per_toggle.{name}", "ms",
               [(post[p]["ticks"] - pre[p]["ticks"]) * 10.0 / rounds])
    s = D.state()
    if s["codes"][s["group"]] != "us":
        D.ask(f"group {s['codes'].index('us')}")

    # ---- open/close ----
    opens = []
    for _ in range(OPEN_N):
        D.ask("bench-close")
        time.sleep(0.8)
        D.ask("bench-open")
        time.sleep(1.2)
    series = marks()
    for (k, at, _) in series:
        if k == "open-cmd":
            fr = first_after(series, at, "frame", lambda v: v is True)
            opens.append(fr - at if fr else None)
    record("open_to_frame", "ms", opens)
    METRICS["_open_trace"] = [m for m in series][:80]

    # ---- the emoji page: open, and a search letter by letter ----
    D.ask("bench-open")
    wait_for(lambda: D.state()["ready"] is True, 30, "the panel ready again")
    marks()
    emoji_pt = D.point_of("cap:emoji", pid)
    t0 = guest_now()
    for _ in range(8):
        D.click(emoji_pt, settle=0.8)
    series = marks()
    presses = [t for t in events(BTN_LEFT, 1) if t >= t0]
    opened = []
    for t in presses:
        e = first_after(series, t, "emoji")
        if e is None or e - t > 1500:
            opened.append(None)
            continue
        value = [m[2] for m in series if m[0] == "emoji" and m[1] == e][0]
        if value is True:
            f = first_after(series, e, "oframe")
            opened.append(f - t if f and f - t < 1500 else None)
    record("emoji_open_to_frame", "ms", opened)
    if D.state()["emojiOpen"] is not False:
        D.click(emoji_pt, settle=0.8)
    D.click(emoji_pt, settle=1.0)
    wait_for(lambda: D.state()["emojiOpen"] is True, 5, "the emoji page")
    word = ["AC02", "AB07", "AD08", "AC09", "AD03", "AC05", "AD09", "AC06"]
    points = [D.point_of(f"cap:{p}", pid) for p in word]
    marks()
    t0 = guest_now()
    for point in points:
        D.click(point, settle=0.4)
    series = marks()
    presses = [t for t in events(BTN_LEFT, 1) if t >= t0]
    to_query, to_frame = [], []
    for t in presses:
        q = first_after(series, t, "query")
        f = first_after(series, q, "oframe") if q else None
        to_query.append(q - t if q and q - t < 1500 else None)
        to_frame.append(f - t if f and f - t < 1500 else None)
    record("emoji_letter_to_query", "ms", to_query)
    record("emoji_letter_to_frame", "ms", to_frame)
    D.click(emoji_pt, settle=0.8)
    wait_for(lambda: D.state()["emojiOpen"] is False, 5, "the page to close")

    # ---- the settings card: its first open in this shell, then re-opens ----
    # Every second click closes it. The first open stands apart: a card
    # built on demand pays for its construction there. Timed from the
    # RELEASE: the gear acts on click, and D.click holds the button 120 ms.
    gear = D.point_of("tip:Settings", pid)
    marks()
    t0 = guest_now()
    for _ in range(8):
        D.click(gear, settle=0.8)
    series = marks()
    presses = [t for t in events(BTN_LEFT, 0) if t >= t0]
    shown = []
    for n, t in enumerate(presses):
        if n % 2:
            continue
        f = first_after(series, t, "oframe")
        shown.append(f - t if f and f - t < 1500 else None)
    record("settings_first_open_to_frame", "ms", shown[:1])
    record("settings_open_to_frame", "ms", shown[1:])
    if D.state()["settingsOpen"] is not False:
        D.click(gear, settle=0.8)
    wait_for(lambda: D.state()["settingsOpen"] is False, 5, "settings to close")

    # ---- idle, closed ----
    D.ask("bench-close")
    time.sleep(3)
    cpu, _ = cpu_window(pids, 10)
    record("cpu_idle_closed_pct.shell", "%", [cpu[pid]])
    record("cpu_idle_closed_pct.helper", "%", [cpu[hpid]])

    # ---- the fixed states, on defaults ----
    # Nothing of the desktop's own may change under a translucent panel:
    # the oracle window and any notification go first.
    D.guest("pkill -f '[k]itty --title=" + D.ORACLE + "' 2>/dev/null; "
            "omarchy-shell -q notifications dismissAll 2>/dev/null; true")
    D.ask("bench-open")
    wait_for(lambda: D.state()["ready"] is True, 30, "the panel ready again")
    D.move(5, 5)
    time.sleep(1.0)
    crop_shot("en", pid)
    ua = [i for i, c in enumerate(codes) if c == "ua"]
    if ua:
        D.ask(f"group {ua[0]}")
        wait_for(lambda: D.state()["group"] == ua[0], 10, "the ua group")
        time.sleep(1.0)
        crop_shot("ua", pid)
        D.ask(f"group {codes.index('us')}")
        wait_for(lambda: D.state()["group"] == codes.index("us"), 10, "us")
    D.click(D.point_of("cap:emoji", pid), settle=1.0)
    wait_for(lambda: D.state()["emojiOpen"] is True, 5, "the emoji page")
    D.move(5, 5)
    time.sleep(0.8)
    crop_shot("emoji", pid)
    D.click(D.point_of("cap:emoji", pid), settle=0.8)
    D.click(D.point_of("tip:Settings", pid), settle=1.0)
    wait_for(lambda: D.state()["settingsOpen"] is True, 5, "settings")
    D.move(5, 5)
    time.sleep(0.8)
    crop_shot("settings", pid)
    D.click(D.point_of("tip:Settings", pid), settle=0.8)

    # ---- the panel component, rebuilt warm (last: it drops the hooks) ----
    loads, unloads = [], []
    for _ in range(5):
        r = D.ask("bench-reload", timeout=60)
        if not r.get("loaded"):
            raise Failure(f"the panel did not load again: {r}")
        loads.append(r["load"])
        unloads.append(r["unload"])
        time.sleep(1.0)
    record("panel_load", "ms", loads)
    record("panel_unload", "ms", unloads)

    final = proc(pids)
    for p, name in ((pid, "shell"), (hpid, "helper")):
        record(f"fds.{name}", "count", [final[p]["fds"]])
        record(f"threads.{name}", "count", [final[p]["threads"]])
        record(f"rss_hwm_kb.{name}", "kB", [final[p]["hwm_kb"]])
    stop_probe()
    METRICS["_meta"] = {"codes": codes, "elapsed_s": round(
        (time.time() * 1000 - t_start) / 1000, 1)}
    D.ok("BENCH LEG DONE")


D.body = body


if __name__ == "__main__":
    if "--frame" in sys.argv:
        _patch_frame()
        D.frame()
        sys.exit(0)
    out = os.environ.get("OSK_BENCH_OUT") or f"/tmp/oskar-bench-{int(time.time())}"
    os.makedirs(out, exist_ok=True)
    # Diagnostics only (QSG_RENDER_TIMING=1 and the like): exported in the
    # guest shell that starts the frame, so the hosted panel inherits it.
    if os.environ.get("OSK_BENCH_GUEST_ENV"):
        D._ENV += "export " + os.environ["OSK_BENCH_GUEST_ENV"] + "; "
    os.environ["OSK_DESK_LIVE"] = "1"
    os.environ["OSK_DESK_SHOTS"] = os.path.join(out, "shots")
    os.environ.pop("OSK_DESK_ONLY", None)
    rc = 0
    try:
        D.run_host()
    except Failure as failure:
        print(f"FAIL  bench leg: {failure}", flush=True)
        rc = 1
    finally:
        try:
            stop_probe()
        except Exception:
            pass
        D.guest(f"rm -f {EVPROBE} {READER_T} {TYPED_T}; true")
    commit = subprocess.run(["git", "rev-parse", "--short", "HEAD"],
                            capture_output=True, text=True).stdout.strip()
    dirty = subprocess.run(["git", "status", "--porcelain", "--untracked-files=no"],
                           capture_output=True, text=True).stdout.strip() != ""
    with open(os.path.join(out, "lab-bench.json"), "w") as handle:
        json.dump({"schema": 1, "commit": commit, "dirty": dirty, "ok": rc == 0,
                   "metrics": METRICS}, handle, indent=1)
    print(f"results {out}/lab-bench.json", flush=True)
    sys.exit(rc)
