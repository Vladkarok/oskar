#!/usr/bin/env python3
"""Ticket 40's live-panel canary leg: the real plugin, in the lab, watched.

Extends the ticket-37 live-session harness (hold_column.py's LiveSession
venue and its FileView debug-hook technique) into the audit backlog's
canary: it boots the REAL panel — Panel.qml with the Keyboard inside it,
not a fixture — from the synced tree in the disposable lab session
(docs/vm-handoff.md), opens the keyboard, toggles the language group both
ways, and asserts:

1. zero `keycap fallback` lines in the shell journal for the leg's window
   — the leg's own shell process, and the session's journal too (the
   packaged panel reconnects to the leg's daemon while the service is
   stopped, so its drawing is on the surface the owner actually sees);
2. no NEW QML WARN/ERROR lines naming our files. The pre-existing
   `Cannot anchor to an item that isn't a parent or sibling` warnings
   from Panel.qml are grandfathered: counted at baseline, asserted not to
   grow, and every occurrence must still be exactly that message;
3. the canary itself: keycap facts in hand with AD01 present for BOTH
   groups, and the ua group's AD01 level 1 is й — in the session's stored
   facts and in the map actually drawn in each group (the ticket-39
   failure mode was a silently degraded caps request; this is the tripwire
   that fires the day it returns).

Everything is driven through the command file (the lab has no pointer
synthesis): open, close, group switches and state reads go through the
same properties and functions the omarchy shell's IPC uses — `opened`,
`close()`, `switchToGroup` — with the real items found by walking the
scene. Run inside the VM's lab session:

  cd ~/oskar && python3 tools/integration/panel_canary.py
"""

import json
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hold_column import ANSI, Daemon, Failure, LiveSession, wait_for

RUNTIME = os.environ.get("XDG_RUNTIME_DIR", "")

MAKEFILE = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        "..", "..", "Makefile")


def payload_modules(makefile):
    """The QML and JS names on the Makefile's PLUGIN_RUNTIME list, read as
    tools/package-check.sh reads it: continued lines, comments stripped."""
    names, listing = [], False
    for line in makefile.splitlines():
        if not listing:
            start = re.match(r"PLUGIN_RUNTIME\s*:?=", line)
            if not start:
                continue
            listing, line = True, line[start.end():]
        more = re.search(r"\\\s*$", line)
        names += re.sub(r"\\\s*$", "", line.split("#")[0]).split()
        if not more:
            break
    modules = [name for name in names if name.endswith((".qml", ".js"))]
    if not modules:
        raise Failure("no QML/JS names in the Makefile's PLUGIN_RUNTIME; "
                      "the warning sweep would watch nothing")
    return modules


# Our files, for the warning sweep: a warning naming our tree carries the
# tree's path (the leg loads file:~/oskar/…, the packaged panel
# /usr/share/oskar/…) and one of our basenames. Both halves are
# required, so the omarchy shell's own Commons/Ui files cannot collide.
# The basenames are the package's own list, so a new module is watched as
# soon as it ships; tools/package-check.sh proves it on every test run.
with open(MAKEFILE, encoding="utf-8") as _makefile:
    PAYLOAD = payload_modules(_makefile.read())
OURS = re.compile(r"(?<![\w.-])(?:" + "|".join(map(re.escape, PAYLOAD))
                  + r")(?!\w)")
OURS_LINE = re.compile(r"oskar")
GRANDFATHERED = "Cannot anchor to an item that isn't a parent or sibling"
FALLBACK = "keycap fallback"


LAB_HOSTNAME = "testprod"


def guard():
    # Live-only, and PROVEN live: the nested polygon cannot host the panel,
    # so this leg runs only in the lab session
    # itself — and a wrong machine must refuse before it can stop a service,
    # unlink a control socket or open a panel on someone's working
    # compositor. A check based only on a directory the working HOST also
    # has would pass there too, so two gates are used: the
    # deliberate human opt-in the hold_column leg already uses, and the
    # lab's documented hostname (docs/vm-handoff.md) as the positive proof.
    if os.environ.get("OSK_PANEL_CANARY_LIVE", "") != "1":
        raise Failure("this leg stops the osk service and drives the live "
                      "session — run it only in the omarchy-vm lab, with "
                      "OSK_PANEL_CANARY_LIVE=1 (docs/vm-handoff.md)")
    if os.uname().nodename != LAB_HOSTNAME:
        raise Failure(f"OSK_PANEL_CANARY_LIVE=1 is set, but this host is "
                      f"{os.uname().nodename!r}, not the lab "
                      f"({LAB_HOSTNAME!r}); refusing (docs/vm-handoff.md)")


def journal_lines(since_epoch, until_epoch):
    out = subprocess.run(
        ["journalctl", "--user", "--no-pager", "--since",
         f"@{since_epoch:.0f}", "--until", f"@{until_epoch:.0f}"],
        capture_output=True, text=True,
    ).stdout
    return out.splitlines()


def kb_file_option():
    out = subprocess.run(
        ["hyprctl", "getoption", "input:kb_file", "-j"],
        capture_output=True, text=True,
    ).stdout
    try:
        return json.loads(out).get("str", "")
    except json.JSONDecodeError:
        return out.strip()


def group_names_in_keymap(path):
    """The group display names compiled into one xkb keymap file."""
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return re.findall(r'name\[\d+\]="[^"]*"', handle.read())
    except OSError:
        return []


def wait_compositor_on_published(published_path, group_count):
    """The product's own §35 contract: after the share, the compositor's
    kb_file IS the published keymap, and that keymap carries every group
    the configure declared. The group toggle is meaningless until both."""
    wait_for(lambda: kb_file_option() == published_path, 45,
             f"the compositor's kb_file to reach {published_path} "
             f"(now {kb_file_option()!r})")
    wait_for(lambda: len(group_names_in_keymap(published_path)) >= group_count,
             15, f"{group_count} groups in the published keymap "
             f"(now {group_names_in_keymap(published_path)})")


def sweep(lines):
    """Count the canary's findings in one batch of log lines."""
    fallbacks = 0
    ours = []
    for line in lines:
        if FALLBACK in line:
            fallbacks += 1
        if (OURS.search(line) and OURS_LINE.search(line)
                and re.search(r"(WARN|ERROR|warning|error)", line,
                              re.IGNORECASE)):
            ours.append(line.strip())
    return {"fallbacks": fallbacks, "ours": ours}


def our_warnings(lines):
    """Our-file warning lines, with the grandfathered anchor split out."""
    grandfathered, new = [], []
    for line in lines:
        if not (OURS.search(line) and OURS_LINE.search(line)):
            continue
        if GRANDFATHERED in line and "Panel.qml" in line:
            grandfathered.append(line.strip())
        else:
            new.append(line.strip())
    return grandfathered, new


SHELL_QML = """\
import Quickshell
import Quickshell.Io
import QtQuick
import QtQuick.Controls
import "file:__TREE__" as Plugin

Item {
    id: root

    // The real panel: the same component the omarchy shell loads from the
    // plugin manifest's panel entry point. It brings its own PanelWindows,
    // its config and state files, and the socket client. Loaded, so the
    // leg can destroy it the way a clean shell quit or a plugin disable
    // does (every tracked child process dies with it).
    Loader {
        id: panelLoader
        sourceComponent: Component { Plugin.Panel {} }
    }
    property var panel: panelLoader.item

    property var kb: null

    function walkItem(item) {
        if (item && item.capsPositions !== undefined) return item
        if (!item) return null
        var kids = item.data !== undefined ? item.data : item.children
        if (!kids) return null
        for (var i = 0; i < kids.length; i++) {
            var found = walkItem(kids[i])
            if (found) return found
        }
        return null
    }

    function walkObject(obj, depth) {
        if (!obj || depth > 25) return null
        if (obj.capsPositions !== undefined) return obj
        // A window exposes its scene through contentItem; an Item keeps
        // its declared children (windows included) in data.
        if (obj.contentItem !== undefined) return walkItem(obj.contentItem)
        var kids = obj.data !== undefined ? obj.data : obj.children
        if (!kids) return null
        for (var i = 0; i < kids.length; i++) {
            var found = walkObject(kids[i], depth + 1)
            if (found) return found
        }
        return null
    }

    function findKeyboard() {
        // The panel's keyboard is under one of its PanelWindows: the walk
        // goes root -> data -> window -> contentItem -> scene, the same
        // scene walk the hold leg uses once it is under a window.
        return walkObject(panel, 0)
    }

    function keyboard() {
        if (!root.kb) root.kb = findKeyboard()
        return root.kb
    }

    function log(line) { console.log("[canary] " + line) }

    // The first object under `obj` that answers `test`, across every
    // window the panel owns (a window's scene is its contentItem).
    function findObject(obj, test, depth) {
        if (!obj || depth > 60) return null
        if (test(obj)) return obj
        var list = []
        if (obj.contentItem !== undefined && obj.contentItem)
            list.push(obj.contentItem)
        var kids = obj.data !== undefined ? obj.data : obj.children
        if (kids)
            for (var i = 0; i < kids.length; i++) list.push(kids[i])
        for (var j = 0; j < list.length; j++) {
            var found = findObject(list[j], test, depth + 1)
            if (found) return found
        }
        return null
    }

    // The tooltip's timeline for one hover of the paste chip, sampled every
    // 5 ms from `tipwatch`: when the chip's host saw the pointer, and when
    // each text first reached the host and first stood on screen.
    property var tipHost: null
    property var tipLine: ({ hoverAt: 0, texts: {}, shown: {} })
    Timer {
        id: tipWatch
        interval: 5
        repeat: true
        onTriggered: {
            var host = root.tipHost
            if (!host) return
            var now = Date.now()
            var line = root.tipLine
            if (host.hovered && !line.hoverAt) line.hoverAt = now
            if (host.hovered && host.text !== "" && line.texts[host.text] === undefined)
                line.texts[host.text] = now
            var shared = host.popup
            if (shared && shared.visible && shared.text !== ""
                    && line.shown[shared.text] === undefined)
                line.shown[shared.text] = now
        }
    }

    function chipTooltipHost() {
        var chipNow = pasteChip()
        return chipNow ? findObject(chipNow, function (o) {
            return o.held !== undefined && o.hovered !== undefined
                && o.refresh !== undefined
        }, 0) : null
    }

    // A HoverTooltip of our own on a small window: hovered, then its text
    // changed 300 ms into the wait — the peek's shape, pushed late enough
    // that a wait restarted by the text would show at ~800 ms, not ~500.
    FloatingWindow {
        id: probeWindow
        visible: false
        implicitWidth: 160
        implicitHeight: 60
        Item {
            anchors.fill: parent
            Plugin.HoverTooltip { id: probeTip }
        }
    }
    property double probeStart: 0
    Timer {
        id: probeLate
        interval: 300
        onTriggered: probeTip.text = "probe-late"
    }
    Timer {
        id: probePoll
        interval: 5
        repeat: true
        onTriggered: {
            var shared = probeTip.popup
            var waited = Date.now() - root.probeStart
            if (shared && shared.visible && shared.text === "probe-late") {
                running = false
                probeTip.hovered = false
                probeWindow.visible = false
                log("tipprobe " + JSON.stringify({ shownMs: waited }))
            } else if (waited > 3000) {
                running = false
                probeTip.hovered = false
                probeWindow.visible = false
                log("tipprobe " + JSON.stringify({ shownMs: -1 }))
            }
        }
    }

    // The paste chip: the one item carrying the chip's rest label.
    function pasteChip() {
        return findObject(panel, function (o) {
            return o.restLabel !== undefined && o.mapToItem !== undefined
        }, 0)
    }

    // The clipboard and emoji host (ClipboardHost.qml), found by its own state.
    function delivery() {
        var kids = panel.data
        for (var i = 0; i < kids.length; i++)
            if (kids[i] && kids[i].emojiTxnState !== undefined) return kids[i]
        return null
    }

    function state() {
        var kb = keyboard()
        if (!kb) { log("state no-keyboard"); return }
        var caps = kb.session ? kb.session.caps : null
        var byGroup = {}
        if (caps) {
            for (var g in caps.byGroup) {
                var record = caps.byGroup[g]
                byGroup[g] = record && record.AD01 && record.AD01.length > 0
                    && record.AD01[0].text !== undefined
                    ? String(record.AD01[0].text) : null
            }
        }
        var facts = kb.capsFacts
        log("state " + JSON.stringify({
            opened: panel.opened,
            ready: kb.inputReady,
            codes: kb.layoutCodes,
            group: kb.groupCursor,
            lifecycle: kb.lifecycleKind,
            facts: facts !== null,
            factsAD01: facts && facts.AD01 && facts.AD01.length > 0
                && facts.AD01[0].text !== undefined
                ? String(facts.AD01[0].text) : null,
            byGroupAD01: byGroup,
            switchSet: kb.switchKeyboards,
            anchor: kb.anchorKeyboardName
        }))
    }

    // The command file: the FileView debug-hook technique (tickets
    // 28/34/37) — the lab has no pointer synthesis, so the leg drives the
    // exact properties and functions the shell's own toggle and the
    // language chooser's rows drive.
    FileView {
        id: commandFile
        path: "__RUNTIME__/osk-canary-cmd"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            var command = String(text() || "").trim()
            if (command === "") return
            var parts = command.split(" ")
            switch (parts[0]) {
            case "open":
                panel.opened = true
                log("opened")
                break
            case "close":
                // The shell-IPC contract's own arm: the shell invokes
                // close() by name.
                panel.close()
                log("closed")
                break
            case "group": {
                var kb = keyboard()
                if (!kb) { log("no-keyboard"); break }
                kb.switchToGroup(parseInt(parts[1]))
                log("grouped")
                break
            }
            case "state":
                state()
                break
            case "forceoverlay":
                // Ticket 48's mask-red lever: the only sanctioned way to
                // hold the settings layer in its overlay-open state from
                // outside — the same property the custom colour cap sets.
                panel.openCustomEditor("custom", "")
                log(panel.customEditorField === "custom" ? "overlay-forced" : "overlay-not-opened")
                break
            case "clearoverlay":
                panel.closeCustomEditor()
                log("overlay-cleared")
                break
            case "chip":
                // The paste chip's whole state: at rest it must carry the
                // kind and the size, never clipboard text.
                log("chip " + JSON.stringify({ shown: panel.clipboardKind,
                    chip: panel.chip }))
                break
            case "chipgeom": {
                // The chip's centre in its window, and that window's size
                // (its scene root) — the host matches the size to a layer
                // to place the point on screen.
                var chipItem = pasteChip()
                if (!chipItem) { log("chipgeom {}"); break }
                var top = chipItem
                while (top.parent) top = top.parent
                var centre = chipItem.mapToItem(null, chipItem.width / 2,
                    chipItem.height / 2)
                log("chipgeom " + JSON.stringify({ x: centre.x, y: centre.y,
                    w: top.width, h: top.height, visible: chipItem.visible }))
                break
            }
            case "tip": {
                // The tooltip actually on screen: the chip's own host and
                // the popup it owns (each HoverTooltip has its own).
                var host = chipTooltipHost()
                var shared = host ? host.popup : null
                log("tip " + JSON.stringify({
                    visible: shared ? shared.visible : null,
                    text: shared ? shared.text : null,
                    hostText: host ? host.text : null,
                    hovered: host ? host.hovered : null,
                    timeline: root.tipLine }))
                break
            }
            case "tipprobe":
                probeWindow.visible = true
                probeTip.hovered = false
                probeTip.text = "probe-early"
                Qt.callLater(function () {
                    root.probeStart = Date.now()
                    probeTip.hovered = true
                    probeLate.restart()
                    probePoll.restart()
                })
                break
            case "tipwatch":
                root.tipHost = chipTooltipHost()
                root.tipLine = { hoverAt: 0, texts: {}, shown: {} }
                tipWatch.running = root.tipHost !== null
                log("tipwatch " + JSON.stringify({ armed: tipWatch.running }))
                break
            case "unload":
                root.kb = null
                panelLoader.active = false
                log("unloaded")
                break
            case "pick": {
                // One pick through the whole transaction: publish, the
                // verify reads, the chord.
                var dp = delivery()
                if (!dp) { log("no-delivery"); break }
                dp.request(parts[1], "foot", { none: "canary" })
                log("picked")
                break
            }
            case "txn": {
                var dt = delivery()
                log("txn " + (dt ? dt.emojiTxnState.phase : "none"))
                break
            }
            case "publish": {
                // The one clipboard publisher a pick and a restore use.
                var d = delivery()
                if (!d) { log("no-delivery"); break }
                d.publishClipboard(parts[1])
                log("published")
                break
            }
            }
        }
        onLoadFailed: function (error) {
            // The command file not existing yet is the starting state.
        }
    }

    Component.onCompleted: log("alive")
}
"""


class CanaryDaemon(Daemon):
    """hold_column's private-runtime helper, with the canary's log names."""

    def __init__(self, repo):
        self.socket_path = os.path.join(RUNTIME, "oskar/control.sock")
        self.log = open(os.path.join(RUNTIME, "osk-canary-daemon.log"), "w+")
        self.process = subprocess.Popen(
            [os.path.join(repo, "daemon/target/release/oskar-daemon")],
            stdout=self.log, stderr=subprocess.STDOUT,
        )


class Panel:
    """The real panel, hosted by a minimal shell and driven by command file."""

    def __init__(self, repo, env=None):
        self.seq = 0
        self.cfg = os.path.join(RUNTIME, "osk-canary-shell")
        os.makedirs(self.cfg, exist_ok=True)
        # Panel.qml and Keyboard.qml import qs.Commons and qs.Ui: the `qs`
        # prefix resolves beside the -p shell.qml, so the shell's own two
        # directories are symlinked in, exactly as the hold leg does.
        for name in ("Commons", "Ui"):
            target = os.path.join(self.cfg, name)
            if not os.path.exists(target):
                os.symlink(f"/usr/share/omarchy/shell/{name}", target)
        self.command_path = os.path.join(RUNTIME, "osk-canary-cmd")
        if os.path.exists(self.command_path):
            os.unlink(self.command_path)
        shell = os.path.join(self.cfg, "shell.qml")
        with open(shell, "w", encoding="utf-8") as handle:
            handle.write(SHELL_QML
                         .replace("__TREE__", repo)
                         .replace("__RUNTIME__", RUNTIME))
        self.log = open(os.path.join(RUNTIME, "osk-canary-shell.log"), "w+")
        self.process = subprocess.Popen(
            ["quickshell", "-p", shell],
            stdout=self.log, stderr=subprocess.STDOUT, env=env,
        )

    def raw_lines(self):
        self.log.flush()
        self.log.seek(0)
        return [ANSI.sub("", line) for line in self.log.read().splitlines()]

    def marker_lines(self):
        out = []
        for line in self.raw_lines():
            marker = line.find("[canary] ")
            if marker != -1:
                out.append(line[marker + len("[canary] "):])
        return out

    def command(self, line, expect, timeout=30):
        """Write one command; return the first matching [canary] line.

        A sequence number rides along so two identical commands in a row
        still change the file the FileView watches.
        """
        self.seq += 1
        # Counted before the write: a fast answer must not land below it.
        start = len(self.marker_lines())
        with open(self.command_path, "w", encoding="utf-8") as handle:
            handle.write(f"{line} {self.seq}\n")
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            lines = self.marker_lines()
            for out in lines[start:]:
                if expect in out:
                    return out
            time.sleep(0.1)
        raise Failure(f"panel never answered {line!r} with {expect!r}; "
                      f"shell log tail: {lines[-12:]}")

    def state(self):
        line = self.command("state", "state ")
        return json.loads(line[len("state "):])

    def warnings(self):
        """Our-file warnings from the leg's own shell log."""
        return sweep(self.raw_lines())["ours"]

    def close(self):
        self.process.terminate()
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
        self.log.close()


def assert_no_growth(baseline, final, where):
    # The baseline is PINNED TO ZERO: a dynamic baseline would silently
    # re-grandfather a future regression that emits anchor warnings from
    # boot. Zero means zero, in every phase, forever.
    base_grand, base_new = baseline
    final_grand, final_new = final
    if final_new:
        for line in final_new[:8]:
            print("      new warning: " + line)
        raise Failure(f"{where}: {len(final_new)} QML warning(s) naming our "
                      "files appeared")
    if base_grand or base_new:
        raise Failure(f"{where}: the pinned-zero anchor baseline measured "
                      f"{len(base_grand)} grandfathered + {len(base_new)} "
                      "new at start — the anchors regressed")
    if final_grand:
        for line in final_grand[:8]:
            print("      anchor warning: " + line)
        raise Failure(f"{where}: {len(final_grand)} anchor warning(s) — "
                      "the baseline is ZERO since ticket 57")


def service_active():
    out = subprocess.run(
        ["systemctl", "--user", "is-active", "oskar.service"],
        capture_output=True, text=True,
    ).stdout.strip()
    return out == "active"


# The cap-text pixel floor per lab output size, about half of a measured
# drawn keyboard: 1280x800 measured ~900-1300 (US and Cyrillic differ),
# 1920x1080 measured 7387 (2026-09-24). A half-blank keyboard falls under
# it; a flat slab measures a handful.
TEXT_PIXEL_FLOOR_BY_OUTPUT = {
    (1280, 800): 600,
    (1920, 1080): 3500,
}


def band_statistics():
    """Ticket 47's visibility facts for the open, docked panel band.

    grim writes a binary PPM for the strip's geometry (no imaging
    dependency in the lab); the counts are the two numbers that separate
    a drawn keyboard from a flat slab: pixels in the cap-text luminance
    band, and distinct sampled colours (card background, cap fill, cap
    border, accent, text antialiasing). Measured live on this lab's
    1280x800 output: a drawn keyboard reads ~900-1300 text-band pixels
    (US and Cyrillic groups differ) over ~190 sampled colours. The very
    bottom screen rows carry a bright compositor edge that would pollute
    the count, so the capture stops five pixels short of it.
    """
    out = subprocess.run(
        ["hyprctl", "monitors", "-j"], capture_output=True, text=True).stdout
    try:
        monitor = json.loads(out)[0]
        width, height = monitor["width"], monitor["height"]
    except (ValueError, IndexError, KeyError):
        raise Failure(f"cannot read the lab output's geometry: {out!r}")
    path = os.path.join(RUNTIME, "osk-canary-band.ppm")
    geometry = f"0,{max(0, height - 305)} {width}x295"
    shot = subprocess.run(["grim", "-t", "ppm", "-g", geometry, path],
                          capture_output=True, text=True)
    if shot.returncode != 0:
        raise Failure(f"grim could not capture the panel band: "
                      f"{shot.stderr.strip()}")
    with open(path, "rb") as handle:
        data = handle.read()
    if not data.startswith(b"P6"):
        raise Failure(f"unexpected band capture format: {data[:15]!r}")
    fields = []
    cursor = 2
    while len(fields) < 3:
        while cursor < len(data) and data[cursor:cursor + 1].isspace():
            cursor += 1
        if data[cursor:cursor + 1] == b"#":
            while cursor < len(data) and data[cursor:cursor + 1] != b"\n":
                cursor += 1
            continue
        start = cursor
        while cursor < len(data) and not data[cursor:cursor + 1].isspace():
            cursor += 1
        fields.append(int(data[start:cursor]))
    cursor += 1  # the single whitespace byte before the raster
    px_w, px_h, _ = fields
    raster = data[cursor:cursor + px_w * px_h * 3]
    textish = 0
    colors = set()
    for index in range(0, len(raster) - 2, 3):
        r, g, b = raster[index], raster[index + 1], raster[index + 2]
        lum = (r + g + b) / 3
        if 140 <= lum <= 230:
            textish += 1
        if index % 12 == 0:  # sampled: the spread, not the census
            colors.add((r // 8, g // 8, b // 8))
    return {"textish": textish, "colors": len(colors), "output": (width, height)}


def own_socket_or_die():
    """The leg daemon must own the socket it is about to be judged by.

    The lab's stop/start cycle can leave a stale socket file behind, which
    the helper reads as 'another daemon is running' — the leg would then
    quietly interview the packaged daemon instead of the synced tree's own
    helper (measured live). Prove ownership the direct way: say hello.
    """
    path = os.path.join(RUNTIME, "oskar/control.sock")
    wait_for(lambda: os.path.exists(path), 10, "the helper socket to appear")
    import socket as socket_mod

    def answers():
        try:
            client = socket_mod.socket(socket_mod.AF_UNIX, socket_mod.SOCK_STREAM)
            client.settimeout(3)
            client.connect(path)
            client.sendall(b"hello 6\n")
            reply = client.recv(200)
            client.close()
            return reply.startswith(b"hello")
        except OSError:
            return False
    wait_for(answers, 15, "the leg's own daemon to answer hello")


def main():
    guard()
    repo = os.path.dirname(os.path.dirname(os.path.dirname(
        os.path.abspath(__file__))))
    window_start = time.time()
    try:
        _run_leg(repo, window_start)
    finally:
        restore_service()


def _run_leg(repo, window_start):
    """The leg's window: every assertion runs inside this frame; the lab
    restore runs in the caller's finally, whatever the outcome."""
    with LiveSession() as lab:
        # The stop must be TRUE: a service that survived it would leave the
        # leg interviewing the packaged daemon (its keymap, its generation)
        # and the findings would be about the wrong tree. One observed
        # transient had a stop return 0 with the unit still running, so
        # verify and retry rather than trust the exit code.
        for attempt in range(4):
            # The helper bounds its own shutdown at 20 s; the stop gets
            # longer than that, and a slower one is retried, not a crash.
            try:
                subprocess.run(
                    ["systemctl", "--user", "stop", "oskar.service"],
                    capture_output=True, timeout=30,
                )
            except subprocess.TimeoutExpired:
                continue
            try:
                wait_for(lambda: not service_active(), 5,
                         "the packaged service to stop")
                break
            except Failure:
                if attempt == 3:
                    state = subprocess.run(
                        ["systemctl", "--user", "show", "oskar.service",
                         "-p", "ActiveState,SubState,MainPID,NRestarts"],
                        capture_output=True, text=True).stdout
                    raise Failure("the packaged service would not stop: "
                                  + state.strip())
                continue
        # Four stops that each timed out fall out of the loop above.
        if service_active():
            raise Failure("the packaged service would not stop: four "
                          "`systemctl stop` calls timed out")
        # A stale socket file from the dying daemon reads as 'another
        # daemon owns the socket' to the fresh one. With the service
        # confirmed down, the path is ours to clear.
        socket_path = os.path.join(RUNTIME, "oskar/control.sock")
        if os.path.exists(socket_path):
            os.unlink(socket_path)
        daemon = CanaryDaemon(repo)
        panel = None
        try:
            own_socket_or_die()
            panel = Panel(repo)
            started = time.monotonic()
            wait_for(lambda: any(l == "alive" for l in panel.marker_lines()),
                     120, "the hosted panel to start")
            print(f"ok    hosted panel started "
                  f"({time.monotonic() - started:.1f}s after launch)")

            # Open the keyboard the way the shell's toggle does and wait
            # for the full readiness chain: configure acked, caps facts
            # accepted, typing gate open.
            panel.command("open", "opened")
            wait_for(lambda: panel.state()["opened"] is True, 20,
                     "the panel window to open")
            wait_for(lambda: panel.state()["ready"] is True, 90,
                     "the keyboard to become ready to type")
            state = panel.state()
            if state["facts"] is not True:
                raise Failure(f"capsFacts never arrived: {state}")
            print(f"ok    keyboard open and ready, codes {state['codes']}, "
                  f"group {state['group']}, facts in hand")

            # ---- the visibility tripwire ----
            # A panel that draws nothing at all (transparent tokens, a
            # lost font) can read as "near-invisible dark-on-dark" with
            # no log line naming it.
            # This is the pixels' own assertion: the open band must carry
            # cap text and a colour spread, whatever the logs say. The
            # text-pixel floor is per output size (the cap text scales
            # with the output, not with the capture); a flat slab measures
            # a handful either way; the typing gate itself is the ready
            # wait's business, not the pixels'.
            band = band_statistics()
            floor = TEXT_PIXEL_FLOOR_BY_OUTPUT.get(band["output"])
            if floor is None:
                raise Failure(f"no cap-text calibration for a "
                              f"{band['output'][0]}x{band['output'][1]} lab "
                              f"output (measured {band['textish']}) — add "
                              f"one to TEXT_PIXEL_FLOOR_BY_OUTPUT")
            if band["textish"] < floor:
                raise Failure(f"the open panel band has only "
                              f"{band['textish']} cap-text pixels (a drawn "
                              f"keyboard measures well above {floor} on "
                              f"this output): "
                              f"the caps are blank or invisible — the "
                              f"ticket-47 symptom")
            if band["colors"] < 6:
                raise Failure(f"the open panel band carries only "
                              f"{band['colors']} sampled colours — a flat "
                              f"slab, not card/fill/border/accent")
            print(f"ok    panel band visible: {band['textish']} cap-text "
                  f"pixels, {band['colors']} sampled colours")

            # Baseline: the open's own warnings are pre-existing from here
            # on; everything after this line must be zero-growth.
            leg_base = our_warnings(panel.warnings())
            print(f"ok    baseline: {len(leg_base[0])} grandfathered "
                  f"Panel.qml anchor warnings, {len(leg_base[1])} new")

            codes = state["codes"]
            if "ua" not in codes:
                raise Failure(f"the seat's layout list {codes} carries no "
                              "ua group; the lab guest's configuration "
                              "changed under this leg")
            ua_group = codes.index("ua")

            # The product's share contract: an accepted caps reply points the
            # compositor at the published keymap. The group toggle is only
            # meaningful once that share has landed — before it, the seat
            # may still compile a stale map whose group count cannot carry
            # the switch (measured live: `layout idx out of range`).
            published = os.path.join(RUNTIME, "oskar/keymap.xkb")
            wait_compositor_on_published(published, len(codes))
            print(f"ok    compositor kb_file on the published keymap "
                  f"({len(group_names_in_keymap(published))} groups)")

            # The session must hold facts for EVERY group of the install
            # (the helper answers them all at once) — AD01 present in each.
            by_group = state["byGroupAD01"]
            missing = [g for g in range(len(codes))
                       if by_group.get(str(g)) is None]
            if missing:
                raise Failure(f"session facts miss AD01 for groups {missing}: "
                              f"{by_group}")
            print(f"ok    session facts carry AD01 for all "
                  f"{len(codes)} groups: {by_group}")

            # Toggle to ua the way the chooser's row does — the absolute
            # group move — and read the drawn map. The move is issued
            # through a detached compositor call by the panel itself, so a
            # settle-and-retry is the honest driving rhythm.
            moved = False
            for attempt in range(5):
                panel.command(f"group {ua_group}", "grouped")
                try:
                    wait_for(lambda: (lambda s: s["codes"][s["group"]] == "ua")(
                        panel.state()), 12, f"the ua group (attempt {attempt})")
                    moved = True
                    break
                except Failure:
                    continue
            if not moved:
                raise Failure("the keyboard never reached the ua group "
                              "after 5 toggles")
            wait_for(lambda: panel.state()["ready"] is True, 30,
                     "the keyboard to be ready again after the switch")
            ua_state = panel.state()
            if ua_state["factsAD01"] != "\u0439":
                raise Failure(f"the ua group draws AD01 = "
                              f"{ua_state['factsAD01']!r}, expected "
                              f"\u0439 (the ticket-39 symptom)")
            print("ok    ua group drawn: AD01 = "
                  + ua_state["factsAD01"])

            # And back, with the same patience.
            for attempt in range(5):
                panel.command("group 0", "grouped")
                try:
                    wait_for(lambda: (lambda s: s["codes"][s["group"]] == "us")(
                        panel.state()), 12, f"the us group (attempt {attempt})")
                    break
                except Failure:
                    continue
            wait_for(lambda: panel.state()["ready"] is True, 30,
                     "the keyboard to be ready again after the return")
            us_state = panel.state()
            if us_state["factsAD01"] not in ("q", None):
                raise Failure(f"the us group draws AD01 = "
                              f"{us_state['factsAD01']!r}, expected q")
            if us_state["factsAD01"] != "q":
                raise Failure(f"us AD01 unreadable: {us_state}")
            print("ok    us group drawn again: AD01 = "
                  + us_state["factsAD01"])

            # ---- the daemon-bounce wedge: regression net ----
            # A GRACEFUL daemon stop under a connected panel. Quickshell's
            # socket can keep reporting `connected: true` on the
            # peer-closed transport (see SocketWatch.js); a reconnect
            # policy that only ever re-helloes an open-looking socket
            # wedges the panel at "Starting oskar.service…" with every
            # key click a silent no-op until a shell restart. The hello
            # watchdog must recover it on its own.
            daemon.process.terminate()
            daemon.process.wait(timeout=10)
            daemon.log.close()
            daemon = CanaryDaemon(repo)
            own_socket_or_die()
            bounced = time.monotonic()
            wait_for(lambda: panel.state()["ready"] is True, 45,
                     "the keyboard to become ready again after the "
                     "graceful daemon bounce (the ticket-47 wedge)")
            print(f"ok    recovered from the graceful daemon bounce in "
                  f"{time.monotonic() - bounced:.1f}s")
            facts = daemon.caps(0, ["AD01"])
            if not facts["AD01"] or facts["AD01"][0] != "q":
                raise Failure(f"the bounced-back helper answers us AD01 = "
                              f"{facts['AD01']!r}, expected ['q', …]")
            print("ok    bounced-back helper answers us AD01 = "
                  + repr(facts["AD01"]))

            # The paste chip at rest: a known string on the clipboard is
            # counted, never read into the panel.
            word = f"oskar-chip-{os.getpid()}-{int(time.time())}"
            subprocess.run(["wl-copy", word], timeout=5, check=True)

            def chip():
                line = panel.command("chip", "chip ")
                return json.loads(line[len("chip "):])

            wait_for(lambda: chip()["chip"]["count"] == len(word), 10,
                     "the paste chip to count the copied text")
            at_rest = chip()
            if word in json.dumps(at_rest) or at_rest["chip"]["peek"] != "":
                raise Failure(f"the paste chip at rest carries clipboard text: {at_rest!r}")
            shot = os.environ.get("OSK_CANARY_CHIP_SHOT", "")
            if shot:
                subprocess.run(["grim", shot], timeout=10)
            print(f"ok    paste chip at rest: {at_rest['shown']}, "
                  f"{at_rest['chip']['count']} characters, no text in its state")

            panel.command("close", "closed")

            # ---- the window closes here: sweep everything ----
            window_end = time.time()

            # 1. The leg's own shell: zero fallback lines, zero new
            #    warnings, grandfathered count unchanged.
            leg_final = our_warnings(panel.warnings())
            assert_no_growth(leg_base, leg_final, "the leg's shell log")
            leg_fallbacks = sum(
                1 for line in panel.raw_lines() if FALLBACK in line)
            if leg_fallbacks:
                raise Failure(f"the leg's shell logged {leg_fallbacks} "
                              "keycap fallback line(s)")
            print(f"ok    leg shell: 0 keycap fallback lines; anchor "
                  f"warnings stable at {len(leg_final[0])}; no new kinds")

            # 2. The session journal across the leg's whole window: the
            #    packaged panel draws there while the service is stopped.
            journ = journal_lines(window_start, window_end)
            found = sweep(journ)
            if found["fallbacks"]:
                for line in journ:
                    if FALLBACK in line:
                        print("      journal: " + line.strip()[:200])
                        break
                raise Failure(f"the shell journal carries "
                              f"{found['fallbacks']} keycap fallback "
                              "line(s) in the leg's window")
            grand, new = our_warnings(found["ours"])
            if new:
                for line in new[:8]:
                    print("      journal warning: " + line[:200])
                raise Failure(f"the shell journal carries {len(new)} QML "
                              "warning(s) naming our files that are not "
                              "the grandfathered anchor warning")
            print(f"ok    shell journal ({len(journ)} lines in window): "
                  f"0 keycap fallback, {len(grand)} grandfathered anchor "
                  "warnings, no new kinds")

            # 3. The independent keymap truth: the helper's own caps reply
            #    names й at AD01 level 1 of the ua group — the panel's
            #    facts and the keymap agree from both ends.
            codes_now = us_state["codes"]
            facts = daemon.caps(ua_group, ["AD01"])
            if not facts["AD01"] or facts["AD01"][0] != "\u0439":
                raise Failure(f"the installed keymap answers ua AD01 = "
                              f"{facts['AD01']!r}, expected "
                              f"['\u0439', \u2026]")
            print(f"ok    helper caps reply: ua group {ua_group} AD01 = "
                  f"{facts['AD01']!r}")

            # 4a. One pick through the real transaction: the verify reads
            #     must see the pick (no drop), and the clipboard serves it.
            emoji = "\U0001F9EA"
            panel.command(f"pick {emoji}", "picked")
            wait_for(lambda: panel.command("txn", "txn ") == "txn idle", 15,
                     "the pick's transaction to settle")
            dropped = [line for line in panel.raw_lines()
                       if "publication not confirmed" in line or "verify stalled" in line]
            if dropped:
                raise Failure(f"the pick's verify never saw it: {dropped[-1]!r}")
            if wl_paste() != emoji:
                raise Failure(f"after the pick the clipboard serves {wl_paste()!r}")
            print("ok    a pick published, verified and settled; the clipboard serves it")

            # 4. The clipboard OSKar publishes: never on any process's
            #    argv, and still served after the shell that published it
            #    has exited (the owner is not the shell's child).
            word = f"oskar-canary-{os.getpid()}-{int(time.time())}"
            panel.command(f"publish {word}", "published")
            wait_for(lambda: wl_paste() == word, 10,
                     "the published text on the clipboard")
            on_argv = [pid for pid, args in process_argv() if word in args]
            if on_argv:
                raise Failure(f"the published text is on the argv of pid(s) {on_argv}")
            # Destroyed the way a clean shell quit (`omarchy restart shell`)
            # or a plugin disable destroys it: every process the panel
            # tracks dies with the component.
            panel.command("unload", "unloaded")
            time.sleep(1.0)
            if wl_paste() != word:
                raise Failure(f"the clipboard lost the published text when the "
                              f"panel was destroyed: it serves {wl_paste()!r}")
            print("ok    published text rides stdin (on no process's argv) and "
                  "outlives the panel that published it")

            print("ok    CANARY GREEN: the real panel opened, both groups "
                  "drew their keymaps, the journal stayed clean")
        finally:
            if panel:
                panel.close()
            daemon.close()


def wl_paste():
    try:
        return subprocess.run(["wl-paste", "--no-newline"], capture_output=True,
                              text=True, timeout=5).stdout
    except subprocess.TimeoutExpired:
        return None


def process_argv():
    """Every readable process's argv, as (pid, joined args)."""
    out = []
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        try:
            with open(f"/proc/{entry}/cmdline", "rb") as handle:
                raw = handle.read()
        except OSError:
            continue
        out.append((int(entry), raw.replace(b"\0", b" ").decode("utf-8", "replace")))
    return out


def restore_service():
    # The lab is disposable, not abandoned: LiveSession started the
    # service again on exit, and one observed transient swallowed that
    # start — so verify it, retry the start, and only then leave.
    for attempt in range(3):
        if not service_active():
            subprocess.run(
                ["systemctl", "--user", "start", "oskar.service"],
                capture_output=True, timeout=15,
            )
        try:
            wait_for(service_active, 10, "the packaged service to come "
                     "back after the leg")
            break
        except Failure:
            if attempt == 2:
                raise
    print("ok    lab restored: oskar.service active")


# --------------------------------------------------------------------------
# The QMP legs (mask click-through, real-click). These run on
# the LAB HOST, not in the guest: the input only exists as virsh QMP
# events (the guest has no pointer synthesis), so the legs are two-sided
# by physics. The guest half is tools/integration/qmp_guest_frame.py,
# which boots this file's own CanaryDaemon + hosted Panel and serves a
# command file; the host half here drives the QMP pointer, the oracle
# window and the strace observation through ssh.
#
#   OSK_CANARY_QMP=1 [OSK_CANARY_TREE=~/osk-head] \
#       python3 tools/integration/panel_canary.py
#
# OSK_CANARY_TREE is the GUEST-side tree to host (default: the tree the
# guest frame is launched from). For the red run, point it at a tree
# without the reconnect fix and pass OSK_CANARY_RED=1 to expect the
# real-click leg to fail after a daemon bounce (dead clicks: the wedge).
# --------------------------------------------------------------------------

QMP_DOMAIN = "oskar"
GUEST = "omarchy-vm"
# The Q cap's screen point per lab output size, docked at the default size
# preset. The key grid is fixed-width and centred, so a point does not scale
# with the band; each entry is read off a live screenshot and re-verified at
# runtime by the daemon-side press assertion. A new output size needs a new
# entry (grim the band, find the cap).
CAP_Q_BY_OUTPUT = {
    (1280, 800): (320, 621),
    (1920, 1080): (643, 902),
}
PANEL_NAMESPACE = "io.github.vladkarok.oskar"


def _screen_size():
    """The lab output's pixel size: QMP abs coordinates span 0..32767 over
    it, so a click scaled with any other size lands somewhere else."""
    result = _guest("hyprctl monitors -j 2>/dev/null")
    try:
        monitor = json.loads(result.stdout)[0]
        return monitor["width"], monitor["height"]
    except (json.JSONDecodeError, IndexError, KeyError):
        raise Failure("cannot read the lab output size from hyprctl")


def _panel_rect():
    """The keyboard band's layer rect (x, y, w, h), or None when the panel's
    main layer is not mapped."""
    result = _guest("hyprctl layers -j 2>/dev/null")
    try:
        for monitor in json.loads(result.stdout).values():
            for level in monitor["levels"].values():
                for layer in level:
                    if layer.get("namespace") == PANEL_NAMESPACE:
                        return layer["x"], layer["y"], layer["w"], layer["h"]
    except (json.JSONDecodeError, KeyError, AttributeError):
        pass
    return None


def _cap_q():
    size = _screen_size()
    if size not in CAP_Q_BY_OUTPUT:
        raise Failure(f"no Q cap calibration for a {size[0]}x{size[1]} lab "
                      "output — add one to CAP_Q_BY_OUTPUT")
    return CAP_Q_BY_OUTPUT[size]


def _host_guard():
    if os.environ.get("OSK_CANARY_QMP") != "1":
        return False
    if subprocess.run(["hostname"], capture_output=True,
                      text=True).stdout.strip() == LAB_HOSTNAME:
        raise Failure("QMP legs run on the lab HOST, not the guest")
    if subprocess.run(["virsh", "-c", "qemu:///session", "domstate",
                       QMP_DOMAIN], capture_output=True).returncode != 0:
        raise Failure("the lab domain is not reachable via virsh")
    if subprocess.run(["ssh", "-o", "BatchMode=yes", "-o",
                       "ConnectTimeout=5", GUEST, "true"],
                      capture_output=True).returncode != 0:
        raise Failure("cannot ssh the guest (omarchy-vm)")
    # Passwordless sudo BEFORE any leg touches the lab: finding out only at
    # the real-click leg would let the mask leg stop the service first.
    if _guest("sudo -n true").returncode != 0:
        raise Failure("the QMP legs need passwordless sudo in the lab guest "
                      "(for the strace oracle) — refusing before any teardown")
    return True


def _guest(command, timeout=30):
    return subprocess.run(
        ["ssh", GUEST,
         "export XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-1 "
         "HYPRLAND_INSTANCE_SIGNATURE=$(ls /run/user/1000/hypr | head -1); "
         + command],
        capture_output=True, text=True, timeout=timeout)


def _qmp(json_arg):
    # Loud and bounded: virsh reports failure on
    # stderr with a nonzero rc — a wedged monitor must abort the leg,
    # not hang the host half forever (the guest frame self-heals at
    # 600 s; this side needs its own bound).
    try:
        result = subprocess.run(
            ["virsh", "-c", "qemu:///session", "qemu-monitor-command",
             QMP_DOMAIN, json_arg], capture_output=True, text=True,
            timeout=30)
    except subprocess.TimeoutExpired:
        raise Failure(f"QMP monitor wedged on {json_arg} (30s timeout)")
    if result.returncode != 0 or '"error"' in result.stdout:
        raise Failure(f"QMP rejected {json_arg}: rc={result.returncode} "
                      f"out={result.stdout.strip()} err={result.stderr.strip()}")


def _qmp_click(x, y):
    width, height = _screen_size()
    ax, ay = x * 32767 // width, y * 32767 // height
    _qmp('{"execute":"input-send-event","arguments":{"events":['
         f'{{"type":"abs","data":{{"axis":"x","value":{ax}}}}},'
         f'{{"type":"abs","data":{{"axis":"y","value":{ay}}}}}]}}}}')
    time.sleep(0.3)
    _qmp('{"execute":"input-send-event","arguments":{"events":['
         '{"type":"btn","data":{"down":true,"button":"left"}}]}}')
    time.sleep(0.3)
    _qmp('{"execute":"input-send-event","arguments":{"events":['
         '{"type":"btn","data":{"down":false,"button":"left"}}]}}')
    time.sleep(0.7)


def _qmp_move(x, y):
    """An absolute pointer move and nothing else: hover, never a click."""
    width, height = _screen_size()
    ax, ay = x * 32767 // width, y * 32767 // height
    _qmp('{"execute":"input-send-event","arguments":{"events":['
         f'{{"type":"abs","data":{{"axis":"x","value":{ax}}}}},'
         f'{{"type":"abs","data":{{"axis":"y","value":{ay}}}}}]}}}}')


def _frame_log():
    result = _guest("cat /run/user/1000/osk-qmp-log 2>/dev/null")
    return result.stdout.splitlines()


def _frame_cmd(word, expect, timeout=90):
    seq = str(int(time.time() * 1000) % 100000)
    # Counted before the write: the frame can answer before the next read.
    started = len(_frame_log())
    _guest(f"echo '{word} {seq}' > /run/user/1000/osk-qmp-cmd")
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        lines = _frame_log()
        if any(expect in line for line in lines[started:]):
            return
        time.sleep(0.3)
    raise Failure(f"guest frame never answered {word} with {expect}")


def _frame_query(word, timeout=30):
    """One frame command whose answer is `<word> {json}`: the JSON."""
    seq = str(int(time.time() * 1000) % 100000)
    started = len(_frame_log())
    _guest(f"echo '{word} {seq}' > /run/user/1000/osk-qmp-cmd")
    marker = f" {word} {{"
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for line in _frame_log()[started:]:
            at = line.find(marker)
            if at != -1:
                return json.loads(line[at + len(word) + 2:])
        time.sleep(0.3)
    raise Failure(f"guest frame never answered {word}")


def _wait_frame(expect, timeout=300):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if any(expect in line for line in _frame_log()):
            return
        time.sleep(1.0)
    raise Failure(f"guest frame never reached {expect}")


def _daemon_pid():
    for line in _frame_log():
        if "daemon-pid" in line:
            return int(line.rsplit(" ", 1)[1])
    raise Failure("no daemon pid in the frame log")


def _activewindow_title():
    result = _guest("hyprctl activewindow -j 2>/dev/null")
    try:
        return json.loads(result.stdout).get("title", "")
    except json.JSONDecodeError:
        return ""


def _launch_oracle(title, capture=None):
    _guest("pkill -x kitty 2>/dev/null; sleep 0.5; true")
    if capture:
        _guest(f"rm -f {capture} /tmp/{title}.log; nohup kitty --title={title} "
               f"--debug-input sh -c 'cat > {capture}' "
               f">/tmp/{title}.log 2>&1 & sleep 2.5; true")
    else:
        _guest(f"rm -f /tmp/{title}.log; nohup kitty --title={title} "
               "sh -c 'sleep 600' >/dev/null 2>&1 & sleep 2.5; true")


def _oracle_presses(title):
    result = _guest(f"grep -c Press /tmp/{title}.log 2>/dev/null")
    try:
        return int(result.stdout.strip() or 0)
    except ValueError:
        return 0


def _strace_on(pid):
    # The lab guest grants its user passwordless sudo; `-n` never prompts,
    # so a lab without that grant fails here at once instead of hanging.
    result = _guest("sudo -n pkill strace; "
                    "sudo -n rm -f /run/user/1000/osk-qmp-strace; "
                    f"sudo -n -b strace -f -e trace=recvfrom -p {pid} "
                    "-o /run/user/1000/osk-qmp-strace "
                    # Detached from ssh's channel, or ssh waits on strace.
                    "</dev/null >/dev/null 2>&1 && sleep 1",
                    timeout=20)
    if result.returncode != 0:
        raise Failure("the strace oracle needs passwordless sudo in the lab "
                      f"guest: {result.stderr.strip()[-200:]}")


def _strace_presses():
    result = _guest("grep -h 'recvfrom.*\"down ' "
                    "/run/user/1000/osk-qmp-strace 2>/dev/null | wc -l")
    try:
        return int(result.stdout.strip() or 0)
    except ValueError:
        return 0


def _flush_oracle():
    # Enter via the leg daemon's own socket: the capture child's PTY is
    # line-buffered (venue lesson V-4), so the byte lands on disk only
    # after a Return. Harness action, not a user simulation.
    _guest("python3 - <<'EOF'\n"
           "import socket\n"
           "s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)\n"
           "s.settimeout(3)\n"
           "s.connect('/run/user/1000/oskar/control.sock')\n"
           "s.sendall(b'hello 6\\n'); s.recv(200)\n"
           "s.sendall(b'down RTRN\\n'); s.recv(100)\n"
           "s.sendall(b'up RTRN\\n'); s.recv(100)\n"
           "s.close()\n"
           "EOF")


def _window_rect(title):
    result = _guest("hyprctl clients -j 2>/dev/null")
    try:
        for client in json.loads(result.stdout):
            if client.get("title") == title:
                return client["at"], client["size"]
    except json.JSONDecodeError:
        pass
    return None


def _settled_rect(title, timeout=10):
    """The titled window's rect once the tiler stops moving it: a window
    opened a moment ago can still be re-tiled by the next one, and a point
    computed from the first rect then lands in a neighbour."""
    deadline = time.time() + timeout
    rect = _window_rect(title)
    while time.time() < deadline:
        time.sleep(0.5)
        again = _window_rect(title)
        if again == rect:
            return rect
        rect = again
    return rect


def _interior_point(title, band_top=None):
    """A point inside the titled window's rect, above the keyboard band
    and away from edges — recomputed from live geometry, never assumed."""
    rect = _settled_rect(title)
    if rect is None:
        raise Failure(f"no window titled {title!r}")
    if band_top is None:
        panel = _panel_rect()
        band_top = panel[1] if panel else _screen_size()[1]
    (x, y), (w, h) = rect
    px, py = x + w // 4, y + h // 4
    if py >= band_top:
        py = y + min(h // 2, (band_top - y) // 2)
    return px, py


def mask_leg():
    """Ticket 48 leg 1: with no overlay open, the settings layer carries
    no input region — a real compositor-level click at coordinates NOT on
    the panel must reach and focus the client beneath. The red half
    forces the overlay state (the layer's own mask) and proves the
    assertion detects a mask-eater: the same click must NOT focus."""
    print("leg   mask click-through (green)")
    # The lab accumulates Omarchy's crash notifications (hyprland-welcome
    # dies on every nested run) in the top-right corner, and a click on
    # one launches an agent terminal that takes focus: dismiss them and
    # any such terminal before the first real click.
    _guest("omarchy-shell -q notifications dismissAll; "
           "pkill -f '[a]pp-id=org.omarchy.agent' 2>/dev/null; "
           "pkill -x kitty 2>/dev/null; sleep 1; true")
    _guest("nohup kitty --title=mtarget sh -c 'sleep 600' >/dev/null "
           "2>&1 & sleep 2; true")
    _guest("nohup kitty --title=mother sh -c 'sleep 600' >/dev/null "
           "2>&1 & sleep 2; true")
    mother_point = _interior_point("mother")
    mtarget_point = _interior_point("mtarget")
    _qmp_click(*mother_point)
    time.sleep(0.5)
    before = _activewindow_title()
    if before != "mother":
        raise Failure(f"expected focus on mother before the probe, "
                      f"got {before!r}")
    _qmp_click(*mtarget_point)
    after = _activewindow_title()
    if after != "mtarget":
        raise Failure(f"click through closed-overlay settings layer did "
                      f"not reach the client beneath (focus {after!r})")
    print("ok    closed overlays pass clicks through to the client")

    print("leg   mask click-through (red: forced overlay must eat it)")
    # Focus mother FIRST while the overlay is closed, then force the
    # overlay — a click under it now must land on the dismiss area,
    # not on mtarget.
    _qmp_click(*mother_point)
    time.sleep(0.5)
    _frame_cmd("forceoverlay", "overlay-forced")
    _qmp_click(*mtarget_point)
    after = _activewindow_title()
    if after == "mtarget":
        raise Failure("forced overlay did NOT eat the click — the mask "
                      "red assertion cannot detect a mask-eater")
    print("ok    forced overlay eats the click (detection power proven)")
    _frame_cmd("clearoverlay", "overlay-cleared")


def real_click_leg(red=False):
    """Ticket 48 leg 2: a real QMP click on a letter cap must (a) reach
    the DAEMON as a protocol down/up — asserted from the daemon's own
    syscalls, the only observation the daemon offers — and (b) land in
    the focused real window as text. Handler-driving cannot catch a
    mask-eater; this is the compositor's own delivery verdict."""
    label = "red " if red else ""
    print(f"leg   {label}real click on a letter cap")
    pid = _daemon_pid()
    _strace_on(pid)
    _launch_oracle("rtarget", capture="/tmp/rtyped.txt")
    rtarget_point = _interior_point("rtarget")
    _qmp_click(*rtarget_point)   # keyboard focus onto the oracle window
    time.sleep(0.5)
    title = _activewindow_title()
    if title != "rtarget":
        raise Failure(f"oracle window not focused before the cap click "
                      f"({title!r})")
    presses_before = _oracle_presses("rtarget")
    downs_before = _strace_presses()

    _qmp_click(*_cap_q())
    downs = _strace_presses() - downs_before
    presses = _oracle_presses("rtarget") - presses_before
    if red:
        if downs == 0 and presses == 0:
            print("ok    RED: the click reached nothing (the wedge ate "
                  "it) — as the pre-47 run predicts")
            return
        raise Failure(f"expected RED (dead click) but observed "
                      f"downs=+{downs} presses=+{presses}")
    if downs == 0:
        raise Failure("the cap click never reached the daemon as a "
                      "protocol down (dead panel? recalibrate CAP_Q_BY_OUTPUT)")
    if presses == 0:
        raise Failure(f"daemon saw +{downs} down(s) but the focused "
                      "window received nothing")
    _flush_oracle()
    time.sleep(0.8)
    result = _guest("cat /tmp/rtyped.txt 2>/dev/null")
    if "q" not in result.stdout:
        raise Failure(f"character never landed on disk: {result.stdout!r}")
    print(f"ok    cap click -> daemon down ({downs}) -> window text "
          f"({presses} presses) -> byte on disk ('q' in "
          f"{result.stdout!r})")


# The paste chip's tooltip waits this long before it opens (HoverTooltip's
# `opening`); the clipboard peek it shows lands inside that wait, and the
# tooltip must open with it by TOOLTIP_BOUND_MS after the pointer lands —
# the wait plus a frame budget, and short of the wait restarted by the text.
TOOLTIP_DELAY_S = 0.5
TOOLTIP_BOUND_MS = 800
# A restarted wait would open the probe at 300 + 500 ms.
TOOLTIP_PROBE_BOUND_MS = 700


def _chip_point():
    """The paste chip's centre on screen: its window-relative centre, placed
    by the layer of the panel's namespace whose size is that window's."""
    geom = _frame_query("chipgeom")
    if not geom or not geom.get("visible"):
        raise Failure(f"the paste chip is not shown: {geom}")
    result = _guest("hyprctl layers -j 2>/dev/null")
    try:
        for monitor in json.loads(result.stdout).values():
            for level in monitor["levels"].values():
                for layer in level:
                    if layer.get("namespace") == PANEL_NAMESPACE \
                            and abs(layer["w"] - geom["w"]) <= 1 \
                            and abs(layer["h"] - geom["h"]) <= 1:
                        return (layer["x"] + int(geom["x"]),
                                layer["y"] + int(geom["y"]), layer["y"])
    except (json.JSONDecodeError, KeyError, AttributeError):
        pass
    raise Failure(f"no {PANEL_NAMESPACE} layer of the chip window's size "
                  f"{geom['w']}x{geom['h']}")


def chip_hover_leg():
    """A pointer resting on the paste chip shows the copied text: the peek
    lands about 35 ms after the pointer, inside the tooltip's delay, and
    the tooltip that opens must carry it rather than the chip's name. The
    pointer leaving ends the peek: the chip's state holds no text."""
    print("leg   paste chip hover")
    phrase = f"oskar-hover-{os.getpid()}-{int(time.time())}"
    copied = _guest(f"wl-copy -- '{phrase}' </dev/null >/dev/null 2>&1")
    if copied.returncode != 0:
        raise Failure(f"wl-copy failed in the guest: {copied.stderr.strip()}")
    deadline = time.monotonic() + 10
    while True:
        chip = _frame_query("chip")
        if chip["chip"].get("count") == len(phrase):
            break
        if time.monotonic() > deadline:
            raise Failure(f"the chip never counted the copied text: {chip}")
        time.sleep(0.3)
    if phrase in json.dumps(chip):
        raise Failure(f"the chip holds the text before any hover: {chip}")
    x, y, band_top = _chip_point()
    if not _frame_query("tipwatch").get("armed"):
        raise Failure("the chip's tooltip host was not found to time it")
    _qmp_move(x, y)
    time.sleep(TOOLTIP_DELAY_S + 0.7)
    tip = _frame_query("tip")
    if tip.get("visible") is not True or tip.get("text") != phrase:
        raise Failure(f"hovering the chip at ({x}, {y}) shows tooltip "
                      f"{tip}, expected the copied {phrase!r} on screen")
    line = tip["timeline"]
    hover_at = line.get("hoverAt") or 0
    shown_at = line.get("shown", {}).get(phrase)
    text_at = line.get("texts", {}).get(phrase)
    if not hover_at or shown_at is None:
        raise Failure(f"the tooltip timeline is incomplete: {line}")
    opened = shown_at - hover_at
    if opened > TOOLTIP_BOUND_MS:
        raise Failure(f"the copied text reached the screen {opened} ms after "
                      f"the pointer landed (bound {TOOLTIP_BOUND_MS} ms; the "
                      f"text landed at +{(text_at or 0) - hover_at} ms): the "
                      "wait restarted on the text")
    print(f"ok    hover on the chip at ({x}, {y}): the copied text landed at "
          f"+{(text_at or 0) - hover_at} ms and stood on screen at "
          f"+{opened} ms (bound {TOOLTIP_BOUND_MS} ms)")
    _qmp_move(x, max(0, band_top - 120))
    time.sleep(0.6)
    chip = _frame_query("chip")
    tip = _frame_query("tip")
    if phrase in json.dumps(chip) or chip["chip"].get("peek") != "":
        raise Failure(f"the chip still holds the text after the pointer "
                      f"left: {chip}")
    if tip.get("visible") and tip.get("text") == phrase:
        raise Failure(f"the tooltip still shows the text after the pointer "
                      f"left: {tip}")
    print("ok    pointer away: the chip's state holds no text, the tooltip "
          "is gone")
    # The wait itself: a text that changes 300 ms into it must not restart
    # it. The chip's peek lands too early (tens of ms) for its timing to
    # tell a restarted wait from a kept one; this probe does not.
    probe = _frame_query("tipprobe")
    shown = probe.get("shownMs", -1)
    if shown < 0 or shown > TOOLTIP_PROBE_BOUND_MS:
        raise Failure(f"a HoverTooltip whose text changed 300 ms into its wait "
                      f"opened at {shown} ms (bound {TOOLTIP_PROBE_BOUND_MS} "
                      "ms): the text restarted the wait")
    print(f"ok    a text changed 300 ms into the wait opens at {shown} ms, "
          f"not a wait after the change (bound {TOOLTIP_PROBE_BOUND_MS} ms)")


def _start_frame(tree, env=""):
    """`env` is a guest-shell assignment prefix for the frame, such as
    `OSK_QMP_CONFIG=<file> ` for a private config home."""
    _guest("rm -f /run/user/1000/osk-qmp-log /run/user/1000/osk-qmp-cmd")
    subprocess.Popen(
        ["ssh", GUEST,
         "export XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-1 "
         "HYPRLAND_INSTANCE_SIGNATURE=$(ls /run/user/1000/hypr | head -1); "
         f"cd {tree} && pwd && {env}python3 tools/integration/qmp_guest_frame.py"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    _wait_frame("frame-ready")


def _stop_frame():
    try:
        _frame_cmd("quit", "frame-done", timeout=30)
    except Failure:
        _guest("pkill -f qmp_guest_frame 2>/dev/null; true")
    _guest("pkill strace 2>/dev/null; true", timeout=15)


def run_qmp_legs():
    """Host-side entry for ticket 48's two legs and the chip hover leg."""
    if not _host_guard():
        return False
    tree = os.environ.get("OSK_CANARY_TREE", "~/oskar")
    red = os.environ.get("OSK_CANARY_RED") == "1"
    if red:
        # The wedge needs the daemon to die under the panel once, then
        # the click lands on a socket the panel believes is alive.
        print("mode  RED: expecting the real-click leg to fail "
              "(pre-47 wedge)")
    _start_frame(tree)
    try:
        mask_leg()
        if red:
            _frame_cmd("bounce", "bounced", timeout=60)
            time.sleep(2)
        real_click_leg(red=red)
        if not red:
            chip_hover_leg()
    finally:
        _stop_frame()
    print("ok    qmp legs complete")
    return True


if __name__ == "__main__":
    try:
        if os.environ.get("OSK_CANARY_QMP") == "1":
            run_qmp_legs()
        else:
            main()
    except Failure as failure:
        print(f"FAIL  canary leg: {failure}")
        sys.exit(1)
