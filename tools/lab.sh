#!/usr/bin/env bash
# The shared lab VM (ssh omarchy-vm, libvirt session domain `oskar`), taken
# one session at a time.
#
# Other projects use the same VM and revert its disk to snapshots of their
# own, so a session never trusts the state it finds: it takes the host-wide
# lock, reverts the disk to oskar's own snapshot, boots, waits for the
# session to settle, runs the command, and powers the guest off from inside.
#
#   tools/lab.sh session [--no-revert] -- <cmd>...
#       the whole cycle around <cmd>; inside it LAB_SESSION=1 and
#       `tools/lab.sh sync` may be called
#   tools/lab.sh sync      rsync this tree to the guest's ~/oskar and build
#                          the helper there (inside a session only)
#   tools/lab.sh make-base [<from-snapshot>]
#       revert to <from-snapshot> (default: none, the disk as found), boot,
#       sync and build, power off, and save the disk as `oskar-base`
#
# The lock is flock on $XDG_RUNTIME_DIR/omarchy-vm.lock, agreed with the
# other tenants: anything that boots, reverts or runs in the guest holds it.
# qemu-img only ever runs on the domain's own disk, with the domain off.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
LAB=omarchy-vm
DOMAIN=oskar
DISK=${OSK_LAB_DISK:-$HOME/.local/share/omarchy-vm/osk-omarchy.qcow2}
BASE_SNAP=oskar-base
LOCK=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/omarchy-vm.lock
LOCK_WAIT=${OSK_LAB_LOCK_WAIT:-900}

note() { echo "lab: $*" >&2; }
die() { echo "lab: $*" >&2; exit 1; }
virsh_() { timeout 60 virsh -c qemu:///session "$@" </dev/null; }
vm_state() { virsh_ domstate "$DOMAIN" 2>/dev/null | head -n1; }
gssh() { timeout -k 10 "${GSSH_TIMEOUT:-60}" ssh -o BatchMode=yes -o ConnectTimeout=5 "$LAB" "$@" </dev/null; }

check_disk() {
  virsh_ domblklist "$DOMAIN" --details | awk '$2 == "disk" { print $4 }' | grep -qxF -- "$DISK" \
    || die "$DISK is not a disk of $DOMAIN; refusing qemu-img"
}
snap_has() {
  timeout 60 qemu-img snapshot -l -U "$DISK" </dev/null | awk 'NR > 2 { print $2 }' | grep -qxF -- "$1"
}
revert() { # <snapshot>
  [[ $(vm_state) == "shut off" ]] || die "refusing qemu-img on a running domain"
  check_disk
  snap_has "$1" || die "no snapshot $1 on $DISK"
  note "reverting the disk to $1"
  timeout 300 qemu-img snapshot -a "$1" "$DISK" </dev/null
}

power_off() {
  [[ $(vm_state) == "shut off" ]] && return 0
  note "powering the guest off from inside"
  GSSH_TIMEOUT=30 gssh 'sudo -n systemctl poweroff' >/dev/null 2>&1 || true
  for _ in $(seq 1 60); do
    [[ $(vm_state) == "shut off" ]] && return 0
    sleep 2
  done
  note "the guest ignored poweroff for 120 s; destroying it"
  virsh_ destroy "$DOMAIN" >/dev/null || true
  [[ $(vm_state) == "shut off" ]] || die "the domain will not stop"
}

boot_and_settle() {
  [[ $(vm_state) == running ]] || { note "booting $DOMAIN"; virsh_ start "$DOMAIN" >/dev/null; }
  # The same settle as the wall's: a live compositor, the user manager done
  # starting, the guest past its first two minutes (a lab fresh from boot
  # dropped a reply once). oskar.service is not required: a revert may land
  # on a disk where it is stopped, and the legs run the tree's helper.
  local t0=$SECONDS
  for _ in $(seq 1 90); do
    if GSSH_TIMEOUT=20 gssh 'export XDG_RUNTIME_DIR=/run/user/$(id -u); \
        up=$(cut -d. -f1 /proc/uptime); [ "$up" -ge 120 ] || exit 1; \
        case "$(systemctl --user is-system-running 2>/dev/null)" in \
          running|degraded) ;; *) exit 1 ;; esac; \
        for s in $(command ls -t $XDG_RUNTIME_DIR/hypr 2>/dev/null); do \
          timeout 2 hyprctl -i "$s" version >/dev/null 2>&1 && exit 0; \
        done; exit 1' >/dev/null 2>&1; then
      note "settled after $((SECONDS - t0)) s"
      # Leftover notifications swallow QMP clicks (vm-handoff.md).
      GSSH_TIMEOUT=20 gssh 'export XDG_RUNTIME_DIR=/run/user/$(id -u); omarchy-shell notifications dismissAll' >/dev/null 2>&1 || true
      return 0
    fi
    sleep 5
  done
  die "the lab session never settled"
}

sync_tree() {
  [[ "${LAB_SESSION:-}" == 1 ]] || die "sync runs inside a session (tools/lab.sh session -- ...)"
  note "rsync $root -> $LAB:~/oskar"
  timeout 300 rsync -a --delete \
    --exclude=/daemon/target --exclude=/.git --exclude=/.claude --exclude=/.scratch \
    --exclude=__pycache__ --exclude=/.tests \
    -e "ssh -o BatchMode=yes" "$root"/ "$LAB":oskar/ </dev/null
  note "building the helper in the guest"
  GSSH_TIMEOUT=900 gssh 'cd ~/oskar && cargo build --release --quiet --manifest-path daemon/Cargo.toml' \
    || die "the helper did not build in the guest"
}

with_lock() { # <cmd>...
  exec 9>>"$LOCK"
  if ! flock -n 9; then
    note "the lab is held by another session; waiting up to ${LOCK_WAIT}s"
    flock -w "$LOCK_WAIT" 9 || die "the lab stayed held for ${LOCK_WAIT}s"
  fi
  "$@"
}

session_body() { # <revert:0|1> <cmd>...
  local do_revert=$1 rc=0
  shift
  trap 'power_off' EXIT
  trap 'exit 130' INT TERM
  power_off
  if (( do_revert )); then revert "$BASE_SNAP"; fi
  boot_and_settle
  LAB_SESSION=1 "$@" || rc=$?
  return "$rc"
}

make_base_body() { # [<from>]
  trap 'power_off' EXIT
  power_off
  if [[ -n "${1:-}" ]]; then revert "$1"; fi
  boot_and_settle
  LAB_SESSION=1 sync_tree
  power_off
  trap - EXIT
  check_disk
  if snap_has "$BASE_SNAP"; then timeout 300 qemu-img snapshot -d "$BASE_SNAP" "$DISK" </dev/null; fi
  timeout 300 qemu-img snapshot -c "$BASE_SNAP" "$DISK" </dev/null
  note "saved $BASE_SNAP"
}

cmd=${1:-}
shift || true
case "$cmd" in
  session)
    do_revert=1
    if [[ "${1:-}" == --no-revert ]]; then do_revert=0; shift; fi
    [[ "${1:-}" == -- ]] && shift
    (( $# )) || die "session needs a command"
    with_lock session_body "$do_revert" "$@"
    ;;
  sync) sync_tree ;;
  make-base) with_lock make_base_body "${1:-}" ;;
  *) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
