#!/usr/bin/env python3
"""The desk checklist, driven by real compositor input in the lab.

What the owner's hand checks after a panel change, with the hand replaced
by QMP pointer events from the lab HOST and every verdict read from
something independent of the click: the bytes a real client received, the
files on disk, the compositor's layer list, and the panel's own state.

Two halves, one file:

  * host (default): drives the QMP pointer, the oracle window and the
    checks, over ssh and the virsh monitor;
  * guest (`--frame`, started by the host over ssh): stops the packaged
    service, runs the tree's helper on the session socket, hosts the REAL
    Panel.qml from the tree under PRIVATE config and state dirs
    (XDG_CONFIG_HOME / XDG_STATE_HOME under the runtime dir — never the lab
    user's own files), and serves a command file. The panel is loaded
    through a Loader so the leg can destroy and re-host it, the way a shell
    restart does, and read back only what the files carried.

The checks, in order (each `ok` line names what it read):

  1. typing: q; Shift then q is Q; Ctrl then c is ^C (0x03, through a raw
     tty); BackSpace held down repeats, and stops when released;
  2. paste chip: a click pastes the copied text into the client;
     language: the header's language control (the chooser, with more than
     two layouts) moves every physical keyboard to the clicked group and
     back, and the panel draws it; the physical toggle key (the lab's
     grp:caps_toggle, sent on the QMP keyboard) is followed by the caps
     through every group;
     emoji: the emoji key opens the page, clicked letters build the search
     query (and reach no client), and a click on the result puts the emoji
     into the client;
  3. header chips: hovering the gear and the dismiss shows their tooltips;
     the gear opens settings, the dismiss closes the panel (the layer
     leaves the compositor);
  4. settings: size L, mode Floating, a custom colour, each in config.json;
     the panel closed and reopened, then destroyed and re-hosted, comes
     back with the same values;
  5. drag: the floating card dragged by its bar moves by the drag, the
     centre lands in state.json, and it stands in the same place after a
     close/reopen and after a re-host;
  6. reset all: the confirm empties config.json and the panel is docked M;
  7. helper stopped: the hint line names the stopped service with Retry
     (screenshot kept), character caps are gated while Caps, Fn, the page
     key and the emoji key stay live (real clicks change their state), an
     emoji pick that cannot be pasted
     puts the previous clipboard back, and the Retry chip starts the
     service and the panel types again.

Screenshots land in the guest's runtime dir and are copied to a host
directory printed at the end.

  OSK_DESK_LIVE=1 python3 tools/integration/desk_leg.py
"""

import json
import os
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hold_column import ANSI, Failure, wait_for  # noqa: E402

LAB_HOSTNAME = "testprod"
GUEST = "omarchy-vm"
DOMAIN = "oskar"
GUEST_RUNTIME = "/run/user/1000"
CMD = f"{GUEST_RUNTIME}/osk-desk-cmd"
LOG = f"{GUEST_RUNTIME}/osk-desk-log"
TYPED = "/tmp/osk-desk-typed.bin"
RAW_READER = "/tmp/osk-desk-raw.py"
CLIP_LOG = f"{GUEST_RUNTIME}/osk-desk-clip.log"
ORACLE = "desktarget"
# The compositor's keyboards that are not a physical seat device: the
# helper's and fcitx5's virtual keyboards, and the ACPI buttons.
NOT_PHYSICAL = ("hl-virtual-keyboard", "power-button", "sleep-button",
                "video-bus")
# The lab's input zoo: two QEMU USB keyboards and the PS/2 one.
LAB_PHYSICAL_KEYBOARDS = 3
PANEL_NS = "io.github.vladkarok.oskar"
SETTINGS_NS = "io.github.vladkarok.oskar.settings"
MARK = "[desk] "
# The script the host starts as the guest half; a leg that reuses this
# frame (bench_leg) names itself so its own patches run in the guest.
FRAME_SCRIPT = "desk_leg.py"

# --------------------------------------------------------------------------
# The guest half.
# --------------------------------------------------------------------------

SHELL_QML = """\
import Quickshell
import Quickshell.Io
import QtQuick
import "file:__TREE__" as Plugin
import "file:__TREE__/UiStrings.js" as UiStrings

Item {
    id: root

    // The real panel, loaded so the leg can destroy it and host it again
    // from what the files on disk say.
    Loader {
        id: panelLoader
        sourceComponent: Component { Plugin.Panel {} }
    }
    property var panel: panelLoader.item

    function log(line) { console.log("[desk] " + line) }

    function kidsOf(obj) {
        var list = []
        if (obj.contentItem !== undefined && obj.contentItem)
            list.push(obj.contentItem)
        var kids = obj.data !== undefined ? obj.data : obj.children
        if (kids)
            for (var i = 0; i < kids.length; i++) list.push(kids[i])
        return list
    }

    function findAll(obj, test, out, depth) {
        if (!obj || depth > 80) return out
        if (test(obj)) out.push(obj)
        var list = kidsOf(obj)
        for (var j = 0; j < list.length; j++) findAll(list[j], test, out, depth + 1)
        return out
    }

    function first(test) {
        var all = findAll(panel, test, [], 0)
        for (var i = 0; i < all.length; i++)
            if (all[i].visible !== false) return all[i]
        return null
    }

    function keyboard() {
        return first(function (o) { return o.capsPositions !== undefined })
    }
    function layerHost() {
        return first(function (o) {
            return o.popoverVisible !== undefined && o.openPopover !== undefined
        })
    }

    function cap(name) {
        return first(function (o) {
            return o.capData !== undefined && o.capData
                && (o.capData.xkb === name || o.capData.key === name
                    || o.capData.glyph === name)
        })
    }

    function tipHost(prefix) {
        return first(function (o) {
            return o.popup !== undefined && o.hovered !== undefined
                && typeof o.text === "string" && o.text.indexOf(prefix) === 0
        })
    }

    // The thing a hand would aim at, by a short selector.
    function target(spec) {
        var colon = spec.indexOf(":")
        var kind = colon < 0 ? spec : spec.slice(0, colon)
        var arg = colon < 0 ? "" : spec.slice(colon + 1).replace(/_/g, " ")
        if (kind === "cap") return cap(arg)
        if (kind === "tip") {
            var host = tipHost(arg)
            return host ? host.parent : null
        }
        if (kind === "text") return first(function (o) {
            return o.text === arg && o.mapToItem !== undefined
                && o.width > 0 && o.height > 0
        })
        if (kind === "chip") return first(function (o) {
            return o.restLabel !== undefined && o.mapToItem !== undefined
        })
        if (kind === "dragline") return first(function (o) {
            return o.carried !== undefined && o.grabbed !== undefined
                && o.shortenBy !== undefined
        })
        // The header's language control (a toggle or the chooser's
        // opener, by the installed layout count).
        if (kind === "langchip") return first(function (o) {
            return o.shape !== undefined && o.mapToItem !== undefined
                && (o.shape === "direct" || o.shape === "menu")
        })
        if (kind === "langrow") return first(function (o) {
            return o.entry !== undefined && o.entry
                && String(o.entry.group) === arg && o.mapToItem !== undefined
        })
        if (kind === "swatch") return first(function (o) {
            return o.hex !== undefined && typeof o.hex === "string"
                && o.width > 0
        })
        if (kind === "confirm") return first(function (o) {
            return o.confirmed !== undefined && o.accessName !== undefined
        })
        // A grid cell of the first page: U+1F603 is in the smileys'
        // first row and on no tab or tone chip.
        if (kind === "emojicell") return first(function (o) {
            return o.text === String.fromCodePoint(0x1F603) && o.width > 0
                && o.mapToItem !== undefined
        })
        if (kind === "emojisearch") return first(function (o) {
            return o.cursorPosition !== undefined && o.maximumLength === 64
                && o.width > 0 && o.mapToItem !== undefined
        })
        return null
    }

    function geomOf(item) {
        var top = item
        while (top.parent) top = top.parent
        var c = item.mapToItem(null, item.width / 2, item.height / 2)
        // A target scrolled out of a clipping ancestor (the settings
        // popover's Flickable) is drawn nowhere: a hand would scroll first.
        var clipped = false
        var clipCentre = null
        for (var a = item.parent; a; a = a.parent) {
            if (a.clip !== true) continue
            var p = item.mapToItem(a, item.width / 2, item.height / 2)
            if (p.x < 0 || p.y < 0 || p.x > a.width || p.y > a.height) {
                clipped = true
                var cc = a.mapToItem(null, a.width / 2, a.height / 2)
                clipCentre = { x: cc.x, y: cc.y, below: p.y > a.height }
                break
            }
        }
        return { x: c.x, y: c.y, w: top.width, h: top.height,
                 iw: item.width, ih: item.height, visible: item.visible,
                 clipped: clipped, clipCentre: clipCentre,
                 text: typeof item.text === "string" ? item.text : null }
    }

    function state() {
        var kb = keyboard()
        var host = layerHost()
        var caps = {}
        var names = ["AD01", "AB03", "shift", "ctrl", "BackSpace", "caps",
                     "fn", "page", "emoji"]
        for (var i = 0; i < names.length; i++) {
            // The drawn cap (the delegate's capRect) carries the gate.
            var c = cap(names[i])
            var drawn = c ? findAll(c, function (o) {
                return o.inputGated !== undefined }, [], 0)[0] : null
            caps[names[i]] = drawn ? { disabled: drawn.disabled === true,
                                       gated: drawn.inputGated === true } : null
        }
        return {
            opened: panel ? panel.opened : null,
            ready: kb ? kb.inputReady : null,
            codes: kb ? kb.layoutCodes : null,
            group: kb ? kb.groupCursor : null,
            switchSet: kb ? kb.switchKeyboards : null,
            factsAD01: kb && kb.capsFacts && kb.capsFacts.AD01
                && kb.capsFacts.AD01.length > 0
                ? String(kb.capsFacts.AD01[0].text) : null,
            mode: panel ? panel.mode : null,
            sizePreset: panel ? panel.sizePreset : null,
            overrides: panel ? panel.userOverrides : null,
            center: panel ? panel.floatingCenter : null,
            settingsOpen: host ? host.popoverVisible : null,
            qtClipboardSafe: host && host.surfaces
                ? host.surfaces.qtClipboardSafe : null,
            editor: panel ? panel.customEditorField : null,
            emojiOpen: panel ? panel.emojiOpen : null,
            emojiSearchActive: panel ? panel.emojiSearchActive : null,
            query: (function () {
                var page = first(function (o) {
                    return o.query !== undefined && o.emojiChosen !== undefined })
                return page ? page.query : null })(),
            page: kb ? kb.page : null,
            capsOn: kb ? kb.modifierState.caps : null,
            fnOn: kb ? kb.modifierState.fn : null,
            hint: panel ? panel.hintState : null,
            txn: null,
            caps: caps,
            pid: Quickshell.processId
        }
    }

    FileView {
        id: commandFile
        path: "__RUNTIME__/osk-desk-qml-cmd"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            var command = String(text() || "").trim()
            if (command === "") return
            var parts = command.split(" ")
            // The answer below follows this line: the driver takes only an
            // answer after its own sequence number, never a late duplicate.
            log("seq " + parts[parts.length - 1])
            switch (parts[0]) {
            case "open":
                panel.opened = true
                log("open {}")
                break
            case "close":
                // The shell-IPC contract's own arm.
                panel.close()
                log("close {}")
                break
            case "unload":
                panelLoader.active = false
                log("unload {}")
                break
            case "load":
                panelLoader.active = true
                log("load " + JSON.stringify({ loaded: panel !== null }))
                break
            case "group": {
                var kb = keyboard()
                if (kb) kb.switchToGroup(parseInt(parts[1]))
                log("group {}")
                break
            }
            case "state":
                log("state " + JSON.stringify(state()))
                break
            case "geom": {
                var item = target(parts[1])
                log("geom " + JSON.stringify(item ? geomOf(item) : {}))
                break
            }
            case "tip": {
                var host = tipHost(parts[1].replace(/_/g, " "))
                var shown = host ? host.popup : null
                log("tip " + JSON.stringify({
                    found: host !== null,
                    hovered: host ? host.hovered : null,
                    visible: shown ? shown.visible : null,
                    text: shown ? shown.text : null }))
                break
            }
            case "chip":
                log("chip " + JSON.stringify(panel.chip))
                break
            }
        }
        onLoadFailed: function (error) {}
    }

    Component.onCompleted: log("alive {}")
}
"""


def _note(line):
    with open(LOG, "a", encoding="utf-8") as handle:
        handle.write(f"{time.time():.3f} {line}\n")


class _Hosted:
    """The hosted shell under the private config and state dirs."""

    def __init__(self, repo, env, base):
        self.seq = 0
        self.cfg = os.path.join(base, "shell")
        os.makedirs(self.cfg, exist_ok=True)
        for name in ("Commons", "Ui"):
            os.symlink(f"/usr/share/omarchy/shell/{name}",
                       os.path.join(self.cfg, name))
        self.command_path = os.path.join(GUEST_RUNTIME, "osk-desk-qml-cmd")
        if os.path.exists(self.command_path):
            os.unlink(self.command_path)
        shell = os.path.join(self.cfg, "shell.qml")
        with open(shell, "w", encoding="utf-8") as handle:
            handle.write(SHELL_QML.replace("__TREE__", repo)
                         .replace("__RUNTIME__", GUEST_RUNTIME))
        self.log = open(os.path.join(GUEST_RUNTIME, "osk-desk-shell.log"), "w+")
        # OSK_QS_ARGS: extra quickshell arguments for diagnostics runs
        # (`--debug <port>` for a QML profiler); empty on a plain leg.
        extra = os.environ.get("OSK_QS_ARGS", "").split()
        self.process = subprocess.Popen(["quickshell", *extra, "-p", shell],
                                        stdout=self.log,
                                        stderr=subprocess.STDOUT, env=env)

    def marker_lines(self):
        self.log.flush()
        self.log.seek(0)
        out = []
        for line in self.log.read().splitlines():
            clean = ANSI.sub("", line)
            at = clean.find(MARK)
            if at != -1:
                out.append(clean[at + len(MARK):])
        return out

    def command(self, line, timeout=20):
        """Write one command; return the panel's first answer to it.

        Rewriting the command file is a truncate and a write, and the
        FileView can reload between the two, read nothing and miss the
        write (measured: one command in a few hundred went unanswered).
        Every command the shell serves is idempotent, so a silent one is
        written again with a fresh sequence number. The shell logs `seq N`
        before each answer, and only an answer after one of THIS command's
        numbers counts: a late or doubled answer to an earlier command is
        never read as this one's."""
        word = line.split(" ")[0]
        start = len(self.marker_lines())
        deadline = time.monotonic() + timeout
        sent = set()
        while time.monotonic() < deadline:
            self.seq += 1
            sent.add(f"seq {self.seq}")
            with open(self.command_path, "w", encoding="utf-8") as handle:
                handle.write(f"{line} {self.seq}\n")
            resend = time.monotonic() + 4
            while time.monotonic() < min(resend, deadline):
                armed = False
                for out in self.marker_lines()[start:]:
                    if out in sent:
                        armed = True
                    elif armed and out.startswith(word + " "):
                        return out
                time.sleep(0.05)
        raise Failure(f"the hosted panel never answered {line!r}")

    def state(self):
        return json.loads(self.command("state")[len("state "):])

    def close(self):
        self.process.terminate()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
        self.log.close()


class _Helper:
    """The tree's helper on the session socket, one lifetime per instance."""

    def __init__(self, repo, tag):
        self.socket_path = os.path.join(GUEST_RUNTIME, "oskar/control.sock")
        if os.path.exists(self.socket_path):
            os.unlink(self.socket_path)
        self.log = open(os.path.join(GUEST_RUNTIME,
                                     f"osk-desk-daemon-{tag}.log"), "w+")
        self.process = subprocess.Popen(
            [os.path.join(repo, "daemon/target/release/oskar-daemon")],
            stdout=self.log, stderr=subprocess.STDOUT)

    def close(self):
        if self.log.closed:
            return
        self.process.terminate()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
        self.log.close()
        if os.path.exists(self.socket_path):
            os.unlink(self.socket_path)


def frame():
    """The guest half: own the socket, host the panel, serve commands."""
    from panel_canary import own_socket_or_die, restore_service
    from restart_settle import LabSession

    if os.uname().nodename != LAB_HOSTNAME:
        raise SystemExit("the desk frame runs only in the lab guest")
    repo = os.path.dirname(os.path.dirname(os.path.dirname(
        os.path.abspath(__file__))))
    for path in (LOG, CMD):
        if os.path.exists(path):
            os.unlink(path)
    base = os.path.join(GUEST_RUNTIME, "osk-desk")
    shutil.rmtree(base, ignore_errors=True)
    os.makedirs(os.path.join(base, "config"))
    os.makedirs(os.path.join(base, "state"))
    # The shell's own Commons read the omarchy theme and language under the
    # config home; the leg lends it the lab's, read-only in practice.
    os.symlink(os.path.expanduser("~/.config/omarchy"),
               os.path.join(base, "config", "omarchy"))
    env = dict(os.environ,
               XDG_CONFIG_HOME=os.path.join(base, "config"),
               XDG_STATE_HOME=os.path.join(base, "state"))
    _note(f"frame-start tree={repo} config={base}/config/oskar "
          f"state={base}/state/oskar")
    helper = None
    hosted = None
    served = None
    try:
        with LabSession():
            helper = _Helper(repo, "1")
            own_socket_or_die()
            hosted = _Hosted(repo, env, base)
            wait_for(lambda: "alive {}" in hosted.marker_lines(), 120,
                     "the hosted panel to start")
            _note("frame-ready")
            deadline = time.monotonic() + 900
            while time.monotonic() < deadline:
                try:
                    with open(CMD, encoding="utf-8") as handle:
                        text = handle.read().strip()
                except OSError:
                    text = ""
                if not text or text == served:
                    time.sleep(0.05)
                    continue
                served = text
                command, seq = text.rsplit(" ", 1)
                # Every reply names the command it answers, so the host
                # never takes a late reply to an earlier command.
                reply = f"reply#{seq} "
                if command == "quit":
                    _note(reply + "quit {}")
                    break
                if command == "helper-stop":
                    helper.close()
                    _note(reply + "helper-stop {}")
                    continue
                if command == "helper-start":
                    helper = _Helper(repo, "2")
                    own_socket_or_die()
                    _note(reply + "helper-start {}")
                    continue
                try:
                    _note(reply + hosted.command(command))
                except Failure as failure:
                    _note(reply + f"error {json.dumps(str(failure))}")
            else:
                _note("frame-timeout")
    finally:
        if hosted is not None:
            hosted.close()
        if helper is not None:
            helper.close()
        restore_service()
        _note("frame-exit")


# --------------------------------------------------------------------------
# The host half.
# --------------------------------------------------------------------------

_ENV = ("export XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-1; "
        "export HYPRLAND_INSTANCE_SIGNATURE=$(for s in $(command ls -t "
        "/run/user/1000/hypr); do timeout 2 hyprctl -i $s version "
        ">/dev/null 2>&1 && { echo $s; break; }; done); ")


def guest(command, timeout=30):
    return subprocess.run(["ssh", "-o", "BatchMode=yes", GUEST, _ENV + command],
                          capture_output=True, text=True, timeout=timeout,
                          stdin=subprocess.DEVNULL)


def qmp(arg):
    try:
        result = subprocess.run(
            ["virsh", "-c", "qemu:///session", "qemu-monitor-command",
             DOMAIN, arg], capture_output=True, text=True, timeout=30,
            stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        raise Failure(f"QMP monitor wedged on {arg}")
    if result.returncode != 0 or '"error"' in result.stdout:
        raise Failure(f"QMP rejected {arg}: {result.stdout.strip()} "
                      f"{result.stderr.strip()}")


_SIZE = {}


def screen_size():
    if "wh" not in _SIZE:
        out = guest("hyprctl monitors -j").stdout
        try:
            monitor = json.loads(out)[0]
        except (json.JSONDecodeError, IndexError):
            raise Failure(f"cannot read the lab output size: {out[:200]!r}")
        _SIZE["wh"] = (monitor["width"], monitor["height"])
    return _SIZE["wh"]


def move(x, y):
    width, height = screen_size()
    qmp('{"execute":"input-send-event","arguments":{"events":['
        f'{{"type":"abs","data":{{"axis":"x","value":{int(x) * 32767 // width}}}}},'
        f'{{"type":"abs","data":{{"axis":"y","value":{int(y) * 32767 // height}}}}}]}}}}')


def button(down):
    qmp('{"execute":"input-send-event","arguments":{"events":['
        '{"type":"btn","data":{"down":%s,"button":"left"}}]}}'
        % ("true" if down else "false"))


def click(point, settle=0.5):
    move(*point)
    time.sleep(0.25)
    button(True)
    time.sleep(0.12)
    button(False)
    time.sleep(settle)


def frame_log():
    return guest(f"command cat {LOG} 2>/dev/null").stdout.splitlines()


_SEQ = {"n": 0}


def ask(command, timeout=30):
    """One frame command; its JSON answer."""
    _SEQ["n"] += 1
    word = command.split(" ")[0]
    start = len(frame_log())
    guest(f"printf '%s\\n' '{command} {_SEQ['n']}' > {CMD}")
    tag = f" reply#{_SEQ['n']} "
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for line in frame_log()[start:]:
            at = line.find(tag)
            if at == -1:
                continue
            body = line[at + len(tag):]
            if body.startswith("error "):
                raise Failure(f"frame: {command!r}: {body[6:]}")
            if body.startswith(word + " "):
                return json.loads(body[len(word) + 1:])
        time.sleep(0.15)
    raise Failure(f"the guest frame never answered {command!r}")


def state():
    return ask("state")


def layers(pid):
    """{namespace: [(x, y, w, h)]} of one process's mapped layers."""
    out = guest("hyprctl layers -j").stdout
    found = {}
    try:
        for monitor in json.loads(out).values():
            for level in monitor["levels"].values():
                for layer in level:
                    if layer.get("pid") == pid:
                        found.setdefault(layer["namespace"], []).append(
                            (layer["x"], layer["y"], layer["w"], layer["h"]))
    except (json.JSONDecodeError, KeyError, AttributeError):
        pass
    return found


def sendkey(key):
    """One physical key on the lab's QMP keyboard."""
    result = subprocess.run(
        ["virsh", "-c", "qemu:///session", "qemu-monitor-command", "--hmp",
         DOMAIN, f"sendkey {key}"], capture_output=True, text=True,
        timeout=30, stdin=subprocess.DEVNULL)
    if result.returncode != 0:
        raise Failure(f"QMP sendkey {key} failed: {result.stderr.strip()}")


def wheel(down):
    name = "wheel-down" if down else "wheel-up"
    for pressed in ("true", "false"):
        qmp('{"execute":"input-send-event","arguments":{"events":['
            f'{{"type":"btn","data":{{"down":{pressed},"button":"{name}"}}}}]}}}}')


def _place(geom, x, y, pid, spec):
    for spaces in layers(pid).values():
        for (lx, ly, w, h) in spaces:
            if abs(w - geom["w"]) <= 1 and abs(h - geom["h"]) <= 1:
                return (lx + int(x), ly + int(y))
    raise Failure(f"no layer of the hosted shell is {geom['w']}x{geom['h']} "
                  f"for {spec}: {layers(pid)}")


def point_of(spec, pid):
    """A target's centre on screen: its window-relative centre, placed by
    the hosted shell's layer of that window's size. A target scrolled out
    of view is scrolled in with the real wheel first."""
    for _ in range(12):
        geom = ask(f"geom {spec}")
        if not geom or not geom.get("visible"):
            raise Failure(f"no visible {spec} on the panel: {geom}")
        if not geom.get("clipped"):
            return _place(geom, geom["x"], geom["y"], pid, spec)
        centre = geom["clipCentre"]
        move(*_place(geom, centre["x"], centre["y"], pid, spec))
        time.sleep(0.15)
        for _ in range(3):
            wheel(centre["below"])
            time.sleep(0.05)
        time.sleep(0.4)
    raise Failure(f"{spec} stayed scrolled out of view: {geom}")


def typed():
    out = guest(f"python3 -c \"import sys; sys.stdout.write(open('{TYPED}',"
                "'rb').read().hex())\" 2>/dev/null").stdout.strip()
    return bytes.fromhex(out) if out else b""


def wait_typed(predicate, timeout, note):
    deadline = time.monotonic() + timeout
    got = typed()
    while time.monotonic() < deadline:
        if predicate(got):
            return got
        time.sleep(0.3)
        got = typed()
    raise Failure(f"{note}: the client received {got!r}")


def disk(name):
    """One private file the hosted panel writes, parsed; None if absent."""
    out = guest(f"command cat {GUEST_RUNTIME}/osk-desk/{name} 2>/dev/null")
    if out.returncode != 0:
        return None
    try:
        return json.loads(out.stdout)
    except json.JSONDecodeError:
        raise Failure(f"{name} on disk is not JSON: {out.stdout[:200]!r}")


def shot(name):
    path = f"{GUEST_RUNTIME}/osk-desk-{name}.png"
    guest(f"grim {path}")
    SHOTS.append(path)
    return path


SHOTS = []


def ok(line):
    print(f"ok    {line}", flush=True)


def launch_oracle():
    # The lab collects Omarchy's crash notifications, and a click on one
    # opens an agent terminal (app-id org.omarchy.agent) that takes focus
    # from the oracle: dismiss them, and close any such terminal, first.
    # Each `pkill -f` pattern starts with a bracket so it cannot match the
    # guest shell running this very command line, which a plain pattern
    # kills before the rest of the line runs.
    guest("pkill -f '[k]itty --title=" + ORACLE + "' 2>/dev/null; "
          "omarchy-shell -q notifications dismissAll 2>/dev/null; "
          "pkill -f '[a]pp-id=org.omarchy.agent' 2>/dev/null; sleep 0.5; true")
    reader = ("import os, sys, tty\n"
              "tty.setraw(0)\n"
              "out = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | "
              "os.O_TRUNC, 0o600)\n"
              "while True:\n"
              "    data = os.read(0, 4096)\n"
              "    if not data:\n"
              "        break\n"
              "    os.write(out, data)\n")
    subprocess.run(["ssh", GUEST, f"command cat > {RAW_READER}"],
                   input=reader, text=True, capture_output=True, timeout=30)
    guest(f"rm -f {TYPED}; nohup kitty --title={ORACLE} python3 {RAW_READER} "
          f"{TYPED} >/dev/null 2>&1 & sleep 2.5; true")


def oracle_point(band_top):
    out = guest("hyprctl clients -j").stdout
    try:
        for client in json.loads(out):
            if client.get("title") == ORACLE:
                (x, y), (w, h) = client["at"], client["size"]
                py = y + h // 4
                if py >= band_top:
                    py = y + max(10, (band_top - y) // 2)
                return (x + w // 4, py)
    except json.JSONDecodeError:
        pass
    raise Failure(f"no oracle window titled {ORACLE}")


def active_title():
    try:
        return json.loads(guest("hyprctl activewindow -j").stdout).get("title", "")
    except json.JSONDecodeError:
        return ""


def focus_oracle(pid):
    rect = layers(pid).get(PANEL_NS, [])
    band_top = min([r[1] for r in rect] or [screen_size()[1]])
    click(oracle_point(band_top))
    wait_for(lambda: active_title() == ORACLE, 5, "the oracle window to focus")


def tip_check(spec, prefix, pid):
    """Hover a target and read the tooltip that opens, then leave."""
    point = point_of(spec, pid)
    move(*point)
    time.sleep(1.4)
    tip = ask(f"tip {prefix.replace(' ', '_')}")
    if tip.get("visible") is not True or not str(tip.get("text", "")).startswith(prefix):
        raise Failure(f"hovering {spec} at {point} shows tooltip {tip}, "
                      f"expected {prefix!r} on screen")
    return point


def watchers():
    """The panel clipboard watchers alive in the guest, pid -> parent pid.
    The lab's own clipboard plugin watches with another command."""
    out = guest("ps -eo pid=,ppid=,args= | grep '[w]l-paste --watch echo'; "
                "true").stdout
    return {f[0]: f[1] for f in (l.split() for l in out.splitlines())
            if len(f) > 2}


def run_host():
    if os.environ.get("OSK_DESK_LIVE") != "1":
        raise Failure("set OSK_DESK_LIVE=1 to drive the lab")
    if os.uname().nodename == LAB_HOSTNAME:
        raise Failure("the desk leg's driver runs on the lab HOST, not the guest")
    check_only()
    if subprocess.run(["virsh", "-c", "qemu:///session", "domstate", DOMAIN],
                      capture_output=True, stdin=subprocess.DEVNULL,
                      timeout=30).returncode != 0:
        raise Failure("the lab domain is not reachable via virsh")
    if guest("hostname").stdout.strip() != LAB_HOSTNAME:
        raise Failure("cannot reach the lab guest over ssh")
    tree = os.environ.get("OSK_CANARY_TREE", "~/oskar")
    guest(f"rm -f {LOG} {CMD}")
    watchers_before = set(watchers())
    frame_proc = subprocess.Popen(
        ["ssh", "-o", "BatchMode=yes", GUEST,
         _ENV + f"cd {tree} && python3 tools/integration/{FRAME_SCRIPT} --frame"
         f" >{GUEST_RUNTIME}/osk-desk-frame.out 2>&1"],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL)
    out_dir = os.environ.get("OSK_DESK_SHOTS") or os.path.join(
        "/tmp", f"oskar-desk-shots-{int(time.time())}")
    try:
        try:
            wait_for(lambda: any("frame-ready" in l for l in frame_log()),
                     180, "the guest frame to host the panel")
        except Failure:
            out = guest(f"tail -n 15 {GUEST_RUNTIME}/osk-desk-frame.out "
                        f"{LOG} 2>&1").stdout
            raise Failure("the guest frame never hosted the panel; its "
                          f"output: {out.strip()[-1500:]!r}")
        try:
            body()
        except Failure:
            # The evidence with the verdict: what was on screen and what
            # the panel said at the failure.
            shot("failure")
            try:
                print("      state at failure: " + json.dumps(state())[:1500],
                      flush=True)
            except Failure:
                pass
            raise
    finally:
        try:
            ask("quit", timeout=20)
        except Failure:
            guest(f"pkill -f '[{FRAME_SCRIPT[0]}]{FRAME_SCRIPT[1:]} --frame' "
                  "2>/dev/null; true")
        try:
            frame_proc.wait(timeout=40)
        except subprocess.TimeoutExpired:
            frame_proc.kill()
        guest("pkill -f '[k]itty --title=" + ORACLE + "' 2>/dev/null; "
              f"rm -f {RAW_READER} {TYPED}; true")
        os.makedirs(out_dir, exist_ok=True)
        for path in SHOTS:
            subprocess.run(["scp", "-q", f"{GUEST}:{path}", out_dir],
                           capture_output=True, timeout=60,
                           stdin=subprocess.DEVNULL)
        if SHOTS:
            print(f"shots {out_dir}", flush=True)
        exited = any("frame-exit" in l for l in frame_log())
        if guest("systemctl --user is-active oskar.service").stdout.strip() \
                != "active":
            guest("systemctl --user start oskar.service")
            raise Failure("oskar.service was not active after the leg")
        orphans = {p: pp for p, pp in watchers().items()
                   if p not in watchers_before}
        if orphans:
            guest("kill " + " ".join(orphans) + " 2>/dev/null; true")
            raise Failure("the hosted shell was ended by a signal and left "
                          f"its clipboard watcher running: {orphans}")
        if exited:
            print("ok    lab restored: the frame exited, restarted "
                  "oskar.service and left no clipboard watcher", flush=True)


SECTIONS = ("typing", "paste", "language", "emoji", "chrome", "helper")


def wanted(section):
    """OSK_DESK_ONLY=typing,paste,language,emoji,chrome,helper narrows a run to those
    sections (mutation runs); unset runs all of them."""
    only = os.environ.get("OSK_DESK_ONLY", "")
    return not only or section in only.split(",")


def check_only():
    """A misspelt section would run nothing and still end green."""
    only = os.environ.get("OSK_DESK_ONLY", "")
    unknown = [name for name in only.split(",") if only and name not in SECTIONS]
    if unknown:
        raise Failure(f"OSK_DESK_ONLY names unknown sections {unknown}; "
                      f"known: {','.join(SECTIONS)}")


def body():
    ask("open")
    wait_for(lambda: state()["opened"] is True, 20, "the panel to open")
    wait_for(lambda: state()["ready"] is True, 90, "the keyboard to be ready")
    s = state()
    pid = s["pid"]
    if s["codes"][s["group"]] != "us":
        ask(f"group {s['codes'].index('us')}")
        wait_for(lambda: (lambda t: t["codes"][t["group"]] == "us"
                          and t["ready"])(state()), 30, "the us group")
    wait_for(lambda: PANEL_NS in layers(pid), 15,
             "the panel layer on the compositor")
    ok(f"hosted panel open and ready under private config/state dirs "
       f"(quickshell pid {pid}, layers {sorted(layers(pid))})")

    launch_oracle()
    focus_oracle(pid)
    # ---- 1. typing ----
    if wanted("typing"):
        q = point_of("cap:AD01", pid)
        click(q)
        wait_typed(lambda b: b == b"q", 6, "a click on q")
        click(point_of("cap:shift", pid))
        click(q)
        wait_typed(lambda b: b == b"qQ", 6, "Shift then q")
        if state()["caps"]["shift"] is None:
            raise Failure("no Shift cap found")
        click(point_of("cap:ctrl", pid))
        click(point_of("cap:AB03", pid))
        wait_typed(lambda b: b == b"qQ\x03", 6, "Ctrl then c")
        ok("clicks typed q, Shift+q = Q, Ctrl+c = 0x03 into a raw tty "
           "(the bytes the client read)")
        move(*point_of("cap:BackSpace", pid))
        time.sleep(0.3)
        button(True)
        time.sleep(1.5)
        button(False)
        time.sleep(0.4)
        held = typed().count(b"\x7f")
        time.sleep(1.2)
        after = typed().count(b"\x7f")
        if held < 5:
            raise Failure(f"BackSpace held 1.5 s reached the client {held} "
                          "time(s): no auto-repeat")
        if after != held:
            raise Failure(f"BackSpace kept repeating after its release: "
                          f"{held} -> {after}")
        ok(f"BackSpace held 1.5 s repeated {held} times and stopped on release")
        before_syms = typed()
        click(point_of("cap:page", pid))
        wait_for(lambda: state()["page"] == "symbols", 6, "the symbols page")
        click(point_of("cap:×", pid))
        click(point_of("cap:shift", pid))
        click(point_of("cap:×", pid))
        click(point_of("cap:÷", pid))
        click(point_of("cap:shift", pid))
        click(point_of("cap:÷", pid))
        click(point_of("cap:£", pid))
        expected_syms = "×≈÷≠£".encode("utf-8")
        wait_typed(lambda b: b == before_syms + expected_syms, 8,
                   "reserved symbols ×≈÷≠£ to reach kitty")
        click(point_of("cap:page", pid))
        wait_for(lambda: state()["page"] == "main", 6, "back to the main page")
        ok("symbols page typed ×≈÷≠£ into kitty")

    # ---- 2. the paste chip pastes ----
    if wanted("paste"):
        phrase = f"oskar-desk-{os.getpid()}"
        guest(f"wl-copy -- '{phrase}' </dev/null >/dev/null 2>&1")
        wait_for(lambda: ask("chip").get("count") == len(phrase), 10,
                 "the chip to count the copied text")
        before = typed()
        focus_oracle(pid)
        click(point_of("chip", pid))
        wait_typed(lambda b: phrase.encode() in b[len(before):], 8,
                   "a click on the paste chip")
        ok(f"a click on the paste chip pasted {phrase!r} into the client")
        move(*oracle_point(layers(pid)[PANEL_NS][0][1]))

    # ---- 2a. the language control moves the physical keyboards ----
    if wanted("language"):
        s = state()
        codes, switch_set = s["codes"], s["switchSet"]
        if not switch_set:
            raise Failure(f"the panel names no keyboards to switch: {s}")

        def seat_groups():
            """Every PHYSICAL keyboard the compositor lists, by its own
            list: the panel's switch set is what is under test, so it
            cannot also be the list the verdict is read over."""
            try:
                keyboards = json.loads(guest("hyprctl devices -j").stdout)[
                    "keyboards"]
            except (json.JSONDecodeError, KeyError):
                return {}
            return {k["name"]: k["active_layout_index"] for k in keyboards
                    if not k["name"].startswith(NOT_PHYSICAL)}

        physical = sorted(seat_groups())
        if len(physical) < LAB_PHYSICAL_KEYBOARDS:
            raise Failure(f"the lab seat lists {physical}, expected "
                          f"{LAB_PHYSICAL_KEYBOARDS} physical keyboards")
        missing = [name for name in physical if name not in switch_set]
        if missing:
            raise Failure(f"the panel's switch set {switch_set} leaves out "
                          f"the physical keyboards {missing}")

        def choose(code):
            group = codes.index(code)
            click(point_of("langchip", pid), settle=0.8)
            if len(codes) > 2:
                click(point_of(f"langrow:{group}", pid), settle=0.8)
            wait_for(lambda: (lambda seat: set(seat.values()) == {group}
                              and sorted(seat) == physical)(seat_groups()), 10,
                     f"every physical keyboard at group {group} ({code}); "
                     f"seat {seat_groups()}")
            wait_for(lambda: state()["group"] == group, 10,
                     f"the panel to draw group {group}")
            return seat_groups()

        moved = choose("ua")
        back = choose("us")
        ok(f"clicks on the language control moved the physical keyboards to "
           f"ua {moved} and back to us {back}")

        # The physical toggle (the lab's grp:caps_toggle) on the QMP
        # keyboard: the caps follow it through every group and back. A
        # flip nobody commanded is held inside SettleGuard's window (10 s
        # from the ready, re-anchored by a click inside it, as the chooser
        # clicks above were); past it, it is followed at first sight.
        time.sleep(11.0)
        drawn = []
        for step in range(1, len(codes) + 1):
            sendkey("caps_lock")
            group = step % len(codes)
            wait_for(lambda: (lambda t: t["group"] == group and t["ready"])(
                state()), 10, f"the caps to follow the physical toggle to "
                f"group {group} ({codes[group]})")
            drawn.append(f"{codes[group]}:{state()['factsAD01']}")
        if not drawn[0].endswith("\u0439"):
            raise Failure(f"after the physical toggle to ua the caps draw "
                          f"{drawn[0]}, expected AD01 = \u0439")
        ok(f"the physical layout toggle was followed by the caps through "
           f"every group and back: {drawn}")

    # ---- 2b. the emoji page: search, pick, the character in the client ----
    if wanted("emoji"):
        focus_oracle(pid)
        before = typed()
        click(point_of("cap:emoji", pid), settle=1.0)
        wait_for(lambda: state()["emojiOpen"] is True, 5,
                 "the emoji key to open the page")
        if state()["emojiSearchActive"] is not False:
            raise Failure("opening the emoji page must not steal focus "
                          f"into search: {state()}")
        wait_for(lambda: state()["qtClipboardSafe"] is True, 5,
                 "fresh-session Qt >= 6.12.1 probe before Settings ever opens")
        click(point_of("emojisearch", pid), settle=0.5)
        wait_for(lambda: state()["emojiSearchActive"] is True, 5,
                 "clicking the emoji search field to arm search")
        # Prove physical keyboard input lands directly in the TextInput on a
        # fresh session (before Settings has ever been opened), AND that
        # hovering over the oracle window under follow_mouse=1 does NOT
        # disarm search while the input shield is up.
        fm = json.loads(guest("hyprctl getoption input:follow_mouse -j").stdout)
        if fm.get("int") != 1:
            raise Failure(f"lab follow_mouse must be 1 for shield check, got {fm}")
        band_top = min([r[1] for r in layers(pid).get(PANEL_NS, [])]
                       or [screen_size()[1]])
        oracle_pt = oracle_point(band_top)
        move(*oracle_pt)
        time.sleep(0.7)
        if state()["emojiSearchActive"] is not True:
            raise Failure("hovering the shielded oracle window disarmed "
                          f"emoji search: {state()}")
        sendkey("x")
        wait_for(lambda: state()["query"] == "x", 5,
                 "physical keystroke to land in Emoji TextInput after hovering shield")
        sendkey("backspace")
        wait_for(lambda: state()["query"] == "", 5,
                 "physical backspace to clear Emoji TextInput")
        # Clicking the shielded oracle window disarms search WITHOUT closing
        # the emoji page and immediately restores typing to the SAME client.
        click(oracle_pt, settle=0.4)
        wait_for(lambda: state()["emojiSearchActive"] is False
                 and state()["emojiOpen"] is True, 5,
                 "clicking the background shield to disarm search while keeping emoji open")
        sendkey("z")
        wait_typed(lambda b: b"z" in b[len(before):], 5,
                   "physical keystroke to reach the same background client right after shield click")
        before = typed()
        # Re-arm search and verify OSK caps + pick.
        click(point_of("emojisearch", pid), settle=0.5)
        wait_for(lambda: state()["emojiSearchActive"] is True, 5,
                 "re-arming emoji search after shield disarm")
        for position in ("AD06", "AC01", "AD06"):
            click(point_of(f"cap:{position}", pid), settle=0.3)
        wait_for(lambda: state()["query"] == "yay", 5,
                 "the clicked letters to build the query 'yay'")
        if typed() != before:
            raise Failure(f"the search letters reached the client: "
                          f"{typed()[len(before):]!r}")
        cell = point_of("emojicell", pid)
        click(cell, settle=0.5)
        smiley = "\U0001F603".encode()
        wait_typed(lambda b: smiley in b[len(before):], 8,
                   "a pick of the searched emoji")
        ok("the emoji page opened without stealing focus; shield kept armed "
           "search alive across background hover, shield click disarmed back "
           "to the same client, and OSK search + pick delivered the emoji")
        click(point_of("cap:emoji", pid), settle=0.8)
        wait_for(lambda: state()["emojiOpen"] is False, 5,
                 "the emoji key to close the page")

    # ---- 3-6. the gear, settings, the dismiss, drag, reset ----
    if wanted("chrome"):
        gear = tip_check("tip:Settings", "Settings", pid)
        ok(f"hovering the gear shows its tooltip 'Settings'")
        click(gear, settle=0.8)
        wait_for(lambda: state()["settingsOpen"] is True, 5,
                 "the gear click to open settings")
        wait_for(lambda: state()["qtClipboardSafe"] is True, 5,
                 "the runtime Qt >= 6.12.1 guard to verify libQt6Quick")
        if SETTINGS_NS not in layers(pid):
            raise Failure("settings opened but no settings layer is mapped")
        ok("a click on the gear opened the settings popover")
        shot("settings")
        click(point_of("text:L", pid))
        wait_for(lambda: (disk("config/oskar/config.json") or {})
                 .get("size_preset") == "large", 5, "size_preset large on disk")
        click(point_of("text:Floating", pid), settle=1.0)
        wait_for(lambda: (disk("config/oskar/config.json") or {})
                 .get("mode") == "floating", 5, "mode floating on disk")
        click(point_of("text:Custom", pid))
        wait_for(lambda: (disk("config/oskar/config.json") or {})
                 .get("follow_theme") is False, 5, "follow_theme false on disk")
        click(point_of("tip:Open_the_custom_colour_editor_for", pid), settle=0.8)
        click(point_of("swatch", pid))
        click(point_of("confirm", pid), settle=0.8)
        config = disk("config/oskar/config.json") or {}
        colours = {k: v for k, v in config.items()
                   if k in ("key_background", "control_key_background",
                            "panel_background", "text_color",
                            "accent_color", "border_color")}
        if not colours:
            raise Failure(f"applying a swatch wrote no colour: {config}")
        ok(f"settings clicks landed in config.json: size_preset large, mode "
           f"floating, follow_theme false, {colours} (a suggestion swatch)")
        want = state()
        if want["sizePreset"] != "large" or want["mode"] != "floating":
            raise Failure(f"the panel did not apply its own clicks: {want}")
        # The gear moved with the floating card: aim at where it is now.
        click(point_of("tip:Settings", pid), settle=0.6)
        wait_for(lambda: state()["settingsOpen"] is False, 5,
                 "a second gear click to close settings")

        dismiss = tip_check("tip:Close_keyboard", "Close keyboard", pid)
        ok("hovering the dismiss shows its tooltip 'Close keyboard'")
        click(dismiss, settle=1.0)
        wait_for(lambda: state()["opened"] is False, 5,
                 "the dismiss click to close the panel")
        wait_for(lambda: PANEL_NS not in layers(pid), 5,
                 "the panel layer to leave the compositor")
        ok("a click on the dismiss closed the panel; its layer left the compositor")

        def same_settings(note):
            now = state()
            for key in ("sizePreset", "mode", "overrides"):
                if now[key] != want[key]:
                    raise Failure(f"{note}: {key} is {now[key]!r}, was "
                                  f"{want[key]!r}")
            return now

        ask("open")
        wait_for(lambda: state()["opened"] is True, 10, "the reopen")
        same_settings("after a close and reopen")
        ok("reopened: size, mode and colour as set")

        # ---- 5. drag ----
        wait_for(lambda: PANEL_NS in layers(pid), 10, "the panel layer")
        time.sleep(0.8)
        start = point_of("dragline", pid)
        centre_before = (disk("state/oskar/state.json") or {}).get("center")
        dx, dy = -260, -180
        move(*start)
        time.sleep(0.3)
        button(True)
        time.sleep(0.2)
        for step in range(1, 11):
            move(start[0] + dx * step // 10, start[1] + dy * step // 10)
            time.sleep(0.05)
        time.sleep(0.3)
        button(False)
        time.sleep(1.0)
        landed = point_of("dragline", pid)
        # The card follows the pointer once the drag has started: Qt starts a
        # drag only past its threshold, so the first step of the motion is
        # spent there and the card moves by most of the drag, never more.
        moved = (landed[0] - start[0], landed[1] - start[1])
        for got, asked in zip(moved, (dx, dy)):
            if not (abs(asked) * 0.8 <= abs(got) <= abs(asked) + 3) \
                    or (got > 0) != (asked > 0):
                raise Failure(f"the drag from {start} by ({dx}, {dy}) moved the "
                              f"bar by {moved} (to {landed})")
        wait_for(lambda: (disk("state/oskar/state.json") or {}).get("center")
                 not in (None, centre_before), 5, "the dragged centre on disk")
        centre = disk("state/oskar/state.json")["center"]
        ok(f"dragged the floating card by ({dx}, {dy}): the bar moved by "
           f"{moved} ({start} -> {landed}), state.json center {centre}")
        shot("dragged")
        ask("close")
        wait_for(lambda: PANEL_NS not in layers(pid), 5, "the close")
        ask("open")
        wait_for(lambda: PANEL_NS in layers(pid), 10, "the reopen")
        time.sleep(0.8)
        again = point_of("dragline", pid)
        if abs(again[0] - landed[0]) > 2 or abs(again[1] - landed[1]) > 2:
            raise Failure(f"after a close and reopen the card stands at {again}, "
                          f"it was dragged to {landed}")
        ok(f"close and reopen: the card stands where it was dragged ({again})")

        ask("unload")
        time.sleep(1.0)
        ask("load")
        time.sleep(1.5)
        ask("open")
        wait_for(lambda: state()["opened"] is True, 10, "the re-hosted panel")
        wait_for(lambda: state()["ready"] is True, 60, "the re-hosted keyboard")
        same_settings("after a re-host from disk")
        time.sleep(0.8)
        rehosted = point_of("dragline", pid)
        if abs(rehosted[0] - landed[0]) > 2 or abs(rehosted[1] - landed[1]) > 2:
            raise Failure(f"re-hosted from disk the card stands at {rehosted}, "
                          f"it was dragged to {landed}")
        ok(f"destroyed and re-hosted: settings and the dragged place came back "
           f"from disk ({rehosted})")

        # ---- 6. reset all ----
        click(point_of("tip:Settings", pid), settle=0.8)
        wait_for(lambda: state()["settingsOpen"] is True, 5, "settings")
        click(point_of("text:Reset_all", pid), settle=0.6)
        click(point_of("text:Reset", pid), settle=1.0)
        wait_for(lambda: disk("config/oskar/config.json") == {}, 5,
                 "config.json to empty")
        s = state()
        if s["mode"] != "docked" or s["sizePreset"] != "medium" or s["overrides"]:
            raise Failure(f"reset all left the panel at {s['mode']}, "
                          f"{s['sizePreset']}, {s['overrides']}")
        ok("reset all: config.json is {} and the panel is docked, medium")
        if s["settingsOpen"]:
            click(point_of("tip:Settings", pid), settle=0.8)

    # ---- 7. helper stopped ----
    if wanted("helper"):
        ask("helper-stop")
        wait_for(lambda: state()["ready"] is False, 30, "the panel to lose the helper")
        wait_for(lambda: (state()["hint"] or {}).get("action") == "retry", 20,
                 "the hint line to offer Retry")
        s = state()
        shot("helper-stopped")
        if "not running" not in s["hint"]["text"]:
            raise Failure(f"the hint line says {s['hint']}")
        gated = {k: v["disabled"] for k, v in s["caps"].items() if v}
        want_gated = {"AD01": True, "AB03": True, "BackSpace": True, "shift": True,
                      "ctrl": True, "caps": False, "fn": False, "page": False,
                      "emoji": False}
        if gated != want_gated:
            raise Failure(f"with the helper stopped the caps draw disabled as "
                          f"{gated}, expected {want_gated}")
        ok(f"helper stopped: hint '{s['hint']['text']}' with Retry; character "
           "and modifier caps gated, Caps/Fn/page/emoji live")
        caps_was = s["capsOn"]
        click(point_of("cap:caps", pid))
        wait_for(lambda: state()["capsOn"] is (not caps_was), 3, "Caps to toggle")
        click(point_of("cap:caps", pid))
        wait_for(lambda: state()["capsOn"] is caps_was, 3, "Caps to toggle back")
        click(point_of("cap:fn", pid))
        wait_for(lambda: state()["fnOn"] is True, 3, "Fn to latch")
        click(point_of("cap:fn", pid))
        wait_for(lambda: state()["fnOn"] is False, 3, "Fn to release")
        page_was = s["page"]
        click(point_of("cap:page", pid))
        wait_for(lambda: state()["page"] != page_was, 3, "the page key to turn")
        click(point_of("cap:page", pid))
        wait_for(lambda: state()["page"] == page_was, 3, "the page key back")
        ok("while not ready, real clicks toggled Caps, latched Fn and turned "
           "the page, and back")
        focus_oracle(pid)

        seed = f"oskar-desk-prev-{os.getpid()}"
        guest(f"wl-copy -- '{seed}' </dev/null >/dev/null 2>&1")
        time.sleep(0.6)
        click(point_of("cap:emoji", pid), settle=1.0)
        wait_for(lambda: state()["emojiOpen"] is True, 5, "the emoji page to open")
        cell = ask("geom emojicell")
        # Every clipboard change from here on, one record each: the seed
        # coming back proves a restore only after the pick replaced it.
        guest(f"rm -f {CLIP_LOG}; nohup wl-paste --watch sh -c "
              f"'printf \"<%s>\\n\" \"$(cat)\" >> {CLIP_LOG}' "
              ">/dev/null 2>&1 </dev/null & sleep 0.8; true")
        try:
            click(point_of("emojicell", pid), settle=0.4)

            def records():
                return guest(f"command cat {CLIP_LOG} 2>/dev/null").stdout

            wait_for(lambda: state()["hint"]["text"].startswith(
                "The pick did not"), 8, "the failed pick's notice")
            emoji = f"<{cell.get('text')}>"
            seeded = f"<{seed}>"
            wait_for(lambda: emoji in records() and seeded in
                     records()[records().index(emoji):], 8,
                     f"the clipboard to serve {emoji} and then {seeded} "
                     "again")
        finally:
            # By the log path: the lab's own clipboard watchers stay.
            guest(f"pkill -f '[w]l-paste --watch sh -c .*{CLIP_LOG}' "
                  f"2>/dev/null; rm -f {CLIP_LOG}; true")
        shot("pick-failed")
        ok(f"the emoji key opened the page while not ready; a pick of "
           f"{cell.get('text')!r} that could not paste took the clipboard, "
           f"said so and put {seed!r} back")
        click(point_of("cap:emoji", pid), settle=0.8)
        wait_for(lambda: state()["emojiOpen"] is False, 5, "the emoji page to close")

        click(point_of("text:Retry", pid), settle=1.0)
        wait_for(lambda: guest("systemctl --user is-active oskar.service")
                 .stdout.strip() == "active", 20, "Retry to start oskar.service")
        wait_for(lambda: state()["ready"] is True, 60,
                 "the panel to recover on the started helper")
        focus_oracle(pid)
        before = typed()
        click(point_of("cap:AD01", pid))
        wait_typed(lambda b: b[len(before):] == b"q", 6,
                   "a click after the recovery")
        ok("Retry started oskar.service; the panel recovered and typed q again")
    # The panel's clipboard watcher is a child that never exits by itself:
    # alive under this shell for the whole run here, gone with the shell
    # in run_host's restore.
    if state()["opened"] is not True:
        raise Failure("the panel was not open at the end of the run")
    if str(pid) not in watchers().values():
        raise Failure(f"no clipboard watcher under the shell {pid} after "
                      f"the whole run: {watchers()}")
    ok(f"the clipboard watcher is still the shell's child at the end "
       f"({watchers()})")
    # No close here: the frame ends the shell by a signal with the panel
    # open, which is the only way a watcher is ever left behind.
    ok("DESK LEG GREEN" if not os.environ.get("OSK_DESK_ONLY")
       else f"DESK LEG GREEN for {os.environ['OSK_DESK_ONLY']}")


if __name__ == "__main__":
    if "--frame" in sys.argv:
        frame()
        sys.exit(0)
    try:
        run_host()
    except Failure as failure:
        print(f"FAIL  desk leg: {failure}", flush=True)
        sys.exit(1)
