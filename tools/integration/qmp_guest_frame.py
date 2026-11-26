#!/usr/bin/env python3
"""Ticket 48's guest half of the QMP canary legs (run BY the host driver).

The canary's QMP legs are two-sided by physics: input comes from the
lab HOST (virsh QMP absolute pointer), while the hosted panel, its
daemon and the observation live in the GUEST. This frame is the guest
side: it boots the same CanaryDaemon + hosted Panel as the standing
canary, opens the keyboard, and then serves a small command file so
the host driver can force the overlay state (the mask-red lever),
bounce the daemon (the pre-47 wedge lever), read the daemon pid for
strace, and read the paste chip's place, state and tooltip for the
hover leg. State goes to one append-only log; commands come from one
file whose mtime the frame polls.

Launched by the host driver as:

  ssh omarchy-vm 'cd <tree> && XDG_RUNTIME_DIR=/run/user/1000 \
      WAYLAND_DISPLAY=wayland-1 \
      HYPRLAND_INSTANCE_SIGNATURE=$(ls /run/user/1000/hypr | head -1) \
      python3 tools/integration/qmp_guest_frame.py <tree>'

Never run it by hand against a session you care about: it stops the
packaged OSK service for its whole lifetime and starts it again on the
way out, whatever the outcome.
"""

import json
import os
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from hold_column import Failure, LiveSession, wait_for  # noqa: E402
from panel_canary import (  # noqa: E402
    CanaryDaemon, Panel, own_socket_or_die, restore_service, service_active,
)

CMD_PATH = os.path.join(os.environ.get("XDG_RUNTIME_DIR", ""),
                        "osk-qmp-cmd")
LOG_PATH = os.path.join(os.environ.get("XDG_RUNTIME_DIR", ""),
                        "osk-qmp-log")
SOCKET = os.path.join(os.environ.get("XDG_RUNTIME_DIR", ""),
                      "oskar/control.sock")
PRIVATE_HOME = os.path.join(os.environ.get("XDG_RUNTIME_DIR", ""),
                            "osk-qmp-home")


def panel_env():
    """With OSK_QMP_CONFIG=<file>, the panel reads that file as its
    config.json from a private XDG_CONFIG_HOME (and keeps its state in a
    private XDG_STATE_HOME), so a leg that needs a setting never writes the
    lab user's own config. Without it, the panel runs under the lab user's
    own dirs, as the canary needs."""
    source = os.environ.get("OSK_QMP_CONFIG")
    if not source:
        return None
    with open(source, encoding="utf-8") as handle:
        json.load(handle)
    shutil.rmtree(PRIVATE_HOME, ignore_errors=True)
    config = os.path.join(PRIVATE_HOME, "config")
    os.makedirs(os.path.join(config, "oskar"))
    os.makedirs(os.path.join(PRIVATE_HOME, "state"))
    # The shell's Commons read the omarchy theme and language here.
    os.symlink(os.path.expanduser("~/.config/omarchy"),
               os.path.join(config, "omarchy"))
    shutil.copyfile(source, os.path.join(config, "oskar", "config.json"))
    note(f"private-config {config}/oskar/config.json")
    return dict(os.environ, XDG_CONFIG_HOME=config,
                XDG_STATE_HOME=os.path.join(PRIVATE_HOME, "state"))


def note(line):
    with open(LOG_PATH, "a", encoding="utf-8") as handle:
        handle.write(f"{time.time():.3f} {line}\n")


# The command text last served. It outlives each wait: a text the frame
# already ran is not a new command, or the frame would run it again every
# poll until the driver wrote the next one.
served = {"text": None}


def wait_cmd(deadline_s=600):
    """Return the next command word, or None when the deadline hits.

    The driver writes "word seq" with a fresh seq every time, so the
    raw file text changing IS the signal — no mtime tricks.
    """
    deadline = time.monotonic() + deadline_s
    while time.monotonic() < deadline:
        try:
            with open(CMD_PATH, encoding="utf-8") as handle:
                text = handle.read().strip()
        except OSError:
            time.sleep(0.1)
            continue
        if text and text != served["text"]:
            served["text"] = text
            return text.rsplit(" ", 1)[0]
        time.sleep(0.1)
    return None


def main():
    # LiveSession starts nothing unless the hold leg's own opt-in is set,
    # and this frame stops the service itself: the start is ours.
    try:
        frame()
    finally:
        restore_service()
        shutil.rmtree(PRIVATE_HOME, ignore_errors=True)


def frame():
    repo = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.getcwd())
    for path in (LOG_PATH, CMD_PATH):
        if os.path.exists(path):
            os.unlink(path)
    note(f"frame-start tree={repo}")

    with LiveSession() as lab:
        for attempt in range(4):
            # The helper bounds its own shutdown at 20 s; the stop gets
            # longer than that, and a slower one is retried, not a crash.
            try:
                subprocess.run(
                    ["systemctl", "--user", "stop", "oskar.service"],
                    capture_output=True, timeout=30)
            except subprocess.TimeoutExpired:
                continue
            try:
                wait_for(lambda: not service_active(), 5,
                         "the packaged service to stop")
                break
            except Failure:
                if attempt == 3:
                    raise
                continue
        # Four stops that each timed out fall out of the loop above.
        if service_active():
            raise Failure("the packaged service would not stop: four "
                          "`systemctl stop` calls timed out")
        if os.path.exists(SOCKET):
            os.unlink(SOCKET)

        daemon = CanaryDaemon(repo)
        panel = None
        try:
            daemon.wait_socket()
            own_socket_or_die()
            note(f"daemon-pid {daemon.process.pid}")
            panel = Panel(repo, panel_env())
            wait_for(lambda: any(l == "alive" for l in panel.marker_lines()),
                     120, "the hosted panel to start")
            panel.command("open", "opened")
            wait_for(lambda: panel.state()["opened"] is True, 20,
                     "the panel window to open")
            wait_for(lambda: panel.state()["ready"] is True, 90,
                     "the keyboard to become ready to type")
            note("frame-ready")

            while True:
                command = wait_cmd()
                if command is None:
                    note("frame-timeout")
                    break
                note(f"cmd {command}")
                if command == "forceoverlay":
                    panel.command("forceoverlay", "overlay-forced")
                    note("overlay-forced")
                elif command == "clearoverlay":
                    panel.command("clearoverlay", "overlay-cleared")
                    note("overlay-cleared")
                elif command == "bounce":
                    daemon.close()
                    if os.path.exists(SOCKET):
                        os.unlink(SOCKET)
                    daemon = CanaryDaemon(repo)
                    daemon.wait_socket()
                    note(f"daemon-pid {daemon.process.pid}")
                    note("bounced")
                elif command in ("chip", "chipgeom", "tip", "tipwatch", "tipprobe"):
                    note(panel.command(command, command + " "))
                elif command == "state":
                    note("state " + " ".join(panel.marker_lines()[-2:]))
                elif command == "quit":
                    note("frame-done")
                    break
                else:
                    note(f"unknown-command {command}")
        finally:
            if panel is not None:
                try:
                    panel.command("close", "closed")
                except Exception:
                    pass
                panel.close()
            daemon.close()
    note("frame-exit")


if __name__ == "__main__":
    if not os.environ.get("XDG_RUNTIME_DIR", "").startswith("/run/user/"):
        raise SystemExit("run me inside the lab guest session (see header)")
    main()
