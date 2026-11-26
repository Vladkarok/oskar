#!/usr/bin/env bash
# The regression wall: ONE command, every layer, one table.
#
# The breakage classes we actually shipped are netted layer by layer:
#   host battery    — the pure JS seams (13 suites) + qmllint's fatal
#                     class + the packaging file-set gate (renames,
#                     constants, contract drift — classes 1 and 5)
#   clippy          — the daemon's own regressions (class 6)
#   live legs (lab) — the REAL panel from the tree in the disposable
#                     lab: the canary (packaged-panel load + facts,
#                     classes 2 and 3), the restart-settle repro (the
#                     incident's bounce — class 4), the layout audit
#                     (no two click targets collide), the transport
#                     faults (the real panel against a scripted helper
#                     that drops, mutes and stalls), the lone toggle
#                     (one keyboard moved by itself is followed, the
#                     panel's own click is not), the hold column, the
#                     socket rebuild, the missing helper, and the QMP legs
#                     driven from this host: the canary's clicks, emoji
#                     focus, dwell, and the desk checklist (typing, paste,
#                     header chips, settings, drag, helper stopped).
#                     Every leg runs under a timeout. Over ssh, hostname-
#                     gated by the legs themselves; a BUSY lab (another
#                     tenant holds it) skips the live layers LOUDLY —
#                     the wall never hangs or fails silently.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WALL_TMP="$(mktemp -d /tmp/oskar-wall.XXXXXX)" || exit 1
# A failing row's detail points into WALL_TMP, so the logs outlive the run
# whenever anything failed, and so do the desk leg's screenshots, which are
# for a human to glance at; a clean host-only run leaves nothing behind.
trap 'if (( failed || keep )); then echo "logs kept in $WALL_TMP"; else rm -rf "$WALL_TMP"; fi' EXIT
LAB=omarchy-vm
declare -a ROWS
wall=0
failed=0
keep=0

row() { # <name> <status> <detail>
  ROWS+=("$(printf '%-14s %-4s %s' "$1" "$2" "$3")")
  [[ "$2" == "PASS" ]] || wall=1
  [[ "$2" == "FAIL" ]] && failed=1
  return 0
}

echo "== host battery"
if (cd "$root" && ./tools/run-tests.sh >"$WALL_TMP"/host.log 2>&1); then
  row "host-battery" PASS "$(grep -cE 'passed, 0 failed' "$WALL_TMP"/host.log) suites + qml gates"
else
  row "host-battery" FAIL "tail: $(tail -n 3 "$WALL_TMP"/host.log | tr '\n' ' ')"
fi

echo "== clippy"
if (cd "$root" && cargo clippy --manifest-path daemon/Cargo.toml \
      --all-targets --quiet -- -D warnings >"$WALL_TMP"/clippy.log 2>&1); then
  row "clippy" PASS "daemon clean under -D warnings"
else
  row "clippy" FAIL "see $WALL_TMP/clippy.log"
fi

# The lab layers: deliberate (OSK_WALL_LIVE=1), and only when the lab is
# ours — the legs stop the lab's service and drive its session, so a lab
# held by another working agent (a design pass, a choreography) must not
# be barged into on a process-name guess. A held or unreachable lab
# skips LOUDLY; the host layers above always stand on their own.
if [[ "${OSK_WALL_LIVE:-}" != "1" ]]; then
  row "live-legs" SKIP "set OSK_WALL_LIVE=1 for the lab layers"
elif ssh -o ConnectTimeout=5 "$LAB" true 2>/dev/null; then
  # Tenancy: BOTH halves of a standing leg must be visible — the QMP
  # legs run their host half (virsh monitor + this script's children)
  # while the guest frame runs in the lab, so a running qmp_guest_frame
  # means the lab is held even though no guest-side leg process matches
  # the other legs' pattern.
  if pgrep -f "integration/(panel_canary|emoji_focus_host|dwell_leg|desk_leg)" >/dev/null 2>&1 \
      || ssh "$LAB" 'pgrep -f "integration/(panel_canary|restart_settle|chooser35|emoji_focus|hold_column|qmp_guest_frame|layout_leg|socket_rebuild|summon_output|transport_faults|lone_toggle|helper_missing|desk_leg)" >/dev/null 2>&1'; then
    row "live-legs" SKIP "another tenant holds the lab — rerun when free"
  else
    # A lab fresh from boot is not settled (observed: the first leg after
    # a boot dropped a `state` answer right after its click; every rerun
    # passed). Wait, bounded, for the session the legs need: a live
    # compositor signature, the user manager done starting, the service
    # up, and the guest past its first two minutes.
    echo "== lab settle"
    settled=0
    for _ in $(seq 1 60); do
      if timeout 20 ssh "$LAB" 'export XDG_RUNTIME_DIR=/run/user/$(id -u); \
          up=$(cut -d. -f1 /proc/uptime); [ "$up" -ge 120 ] || exit 1; \
          case "$(systemctl --user is-system-running 2>/dev/null)" in \
            running|degraded) ;; *) exit 1 ;; esac; \
          systemctl --user is-active --quiet oskar.service || exit 1; \
          for s in $(command ls -t $XDG_RUNTIME_DIR/hypr 2>/dev/null); do \
            timeout 2 hyprctl -i "$s" version >/dev/null 2>&1 && exit 0; \
          done; exit 1' </dev/null >/dev/null 2>&1; then
        settled=1
        break
      fi
      sleep 5
    done
    if (( ! settled )); then
      row "lab-settle" FAIL "the lab session never settled (uptime, user manager, oskar.service, compositor)"
    fi
    # The live legs need the lab session's own environment (the wall's
    # first live run found the latent bug: ssh without it dies at the
    # socket wait) — the vm-handoff.md pattern, sourced guest-side.
    for leg in panel_canary restart_settle layout_leg summon_output transport_faults lone_toggle hold_column socket_rebuild helper_missing; do
      echo "== live: $leg"
      env_var="OSK_$(echo "$leg" | tr 'a-z' 'A-Z')_LIVE=1"
      # Each leg's own convention: the canary gate is OSK_PANEL_CANARY_LIVE.
      case "$leg" in
        panel_canary) env_var="OSK_PANEL_CANARY_LIVE=1" ;;
        restart_settle) env_var="OSK_RESTART_SETTLE_LIVE=1" ;;
        layout_leg) env_var="OSK_LAYOUT_LIVE=1" ;;
        summon_output) env_var="OSK_SUMMON_LIVE=1" ;;
        transport_faults) env_var="OSK_TRANSPORT_LIVE=1" ;;
        lone_toggle) env_var="OSK_LONE_TOGGLE_LIVE=1" ;;
        hold_column) env_var="OSK_HOLD_LEG_LIVE=1" ;;
        socket_rebuild) env_var="OSK_SOCKET_REBUILD_LIVE=1" ;;
        helper_missing) env_var="OSK_HELPER_MISSING_LIVE=1" ;;
      esac
      # The live signature is PROBED, not guessed: `ls -t | head -1`
      # can grab a corpse, since interrupted leg runs leave
      # dead sig dirs behind, and the live session's dir can be the
      # OLDEST of the bunch. Newest-first, but only a signature whose
      # socket actually answers hyprctl counts; none answering is a lab
      # without a session — loud, not a fake run.
      if timeout 900 ssh "$LAB" "cd ~/oskar \
          && export XDG_RUNTIME_DIR=/run/user/\$(id -u) \
          && sig=\$(for s in \$(ls -t \$XDG_RUNTIME_DIR/hypr 2>/dev/null); do \
                timeout 2 hyprctl -i \"\$s\" version >/dev/null 2>&1 \
                  && { echo \"\$s\"; break; }; \
              done) \
          && { [ -n \"\$sig\" ] || { \
                echo 'no live Hyprland signature in the lab — is the session up?'; \
                exit 1; }; } \
          && export HYPRLAND_INSTANCE_SIGNATURE=\$sig \
          && export WAYLAND_DISPLAY=wayland-1 \
          && env $env_var python3 tools/integration/$leg.py" \
          </dev/null >"$WALL_TMP/$leg.log" 2>&1; then
        row "$leg" PASS "$(grep -cE '^ok ' "$WALL_TMP/$leg.log") assertions"
      else
        row "$leg" FAIL "see $WALL_TMP/$leg.log"
      fi
    done
    # The QMP half: the canary's mask and real-click legs run
    # HOST-side against the lab over the virsh monitor — the one row that
    # proves compositor-routed clicks reach the daemon. Same tenancy as
    # the guest legs above; the strace oracle uses the lab's passwordless
    # sudo.
    host_leg() { # <row> <script> <ENV=1>...
      local name=$1 script=$2
      shift 2
      echo "== live: $name (host half)"
      if (cd "$root" && env "$@" timeout 900 python3 "tools/integration/$script") \
          </dev/null >"$WALL_TMP/$name.log" 2>&1; then
        row "$name" PASS "$(grep -cE '^ok ' "$WALL_TMP/$name.log") assertions"
      else
        row "$name" FAIL "see $WALL_TMP/$name.log"
      fi
    }
    host_leg canary-qmp panel_canary.py OSK_PANEL_CANARY_LIVE=1 OSK_CANARY_QMP=1
    # The emoji-focus leg is started by its host half: the guest half alone
    # waits for physical keys nobody sends.
    host_leg emoji_focus emoji_focus_host.py OSK_EMOJI_FOCUS_LIVE=1
    host_leg dwell_leg dwell_leg.py OSK_DWELL_LIVE=1
    # The desk checklist; its screenshots go beside the logs.
    host_leg desk_leg desk_leg.py OSK_DESK_LIVE=1 OSK_DESK_SHOTS="$WALL_TMP/desk-shots"
    [[ -d "$WALL_TMP/desk-shots" ]] && keep=1
  fi
else
  row "live-legs" SKIP "lab unreachable — host layers above still stand"
fi

echo
echo "==================== regression wall ===================="
printf '%s\n' "${ROWS[@]}"
echo "========================================================="
if [[ -d "$WALL_TMP/desk-shots" ]]; then
  echo "desk screenshots (settings, drag, helper stopped, failed pick): $WALL_TMP/desk-shots"
fi
exit "$wall"
