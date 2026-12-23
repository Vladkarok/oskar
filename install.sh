#!/usr/bin/env bash
# Builds and installs the input helper, then enables it for the graphical
# session. Run again after updating the plugin: the QML side and the helper
# share a protocol version, and a plugin updated without the helper will report
# that it needs reinstalling rather than typing nothing.
#
# Without a Rust toolchain: `install.sh --prebuilt <tarball>` installs the
# helper from the release page's oskar-daemon-<version>-<arch>.tar.gz
# (tools/make-release-assets.sh builds it). A tarball placed beside this
# script is picked up without the flag.
#
# Three files live outside the checkout: the user unit, the helper binary
# and the ~/.local/bin command. Each is replaced only when the install
# record (bin/oskar, `oskar record`) proves it is what OSKar wrote there
# and unchanged since; anything else under those names is someone else's.
# It is never overwritten: without consent the install stops and names it,
# and `--force` moves it aside under a free dated name before writing.
# Nothing outside the checkout is touched until the install record and
# every destination directory are known writable and a helper is in
# hand, so a failed build, a missing tarball, an unusable record or an
# unwritable destination leaves the home directory as it was. Each file
# is recorded as soon as it is written.
set -euo pipefail

# Root would build inside the user's checkout and install into root's
# home and root's (absent) session, leaving root-owned files the user
# cannot rebuild or remove.
if ((EUID == 0)); then
  echo "install.sh: run it as your own user, not with sudo or as root: it builds in this checkout and installs into your home and your user session. Nothing was changed." >&2
  exit 1
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
binary="$HOME/.local/libexec/oskar-daemon"
unit="$HOME/.config/systemd/user/oskar.service"
cli="$HOME/.local/bin/oskar"

prebuilt=""
force=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --prebuilt)
      prebuilt="${2:-}"
      [[ -n "$prebuilt" ]] || { echo "usage: install.sh [--prebuilt <tarball>] [--force]" >&2; exit 2; }
      [[ -f "$prebuilt" ]] || { echo "no such file: $prebuilt" >&2; exit 2; }
      shift 2 ;;
    --force) force=1; shift ;;
    *) echo "usage: install.sh [--prebuilt <tarball>] [--force]" >&2; exit 2 ;;
  esac
done

# Any failure of the record call — a missing bash, a broken checkout —
# reads as "not ours".
record() { bash "$here/bin/oskar" record "$@"; }
ours() { record matches "$1" >/dev/null 2>&1; }

# ---- 0. the Qt version and record must hold before anything is decided ----
# Require qt6-declarative >= 6.12.1 on both source and --prebuilt install paths
# (QTBUG-149610: older Qt TextInput reads the full clipboard offer on every
# clipboard change; decisions §120).
if ! command -v pacman >/dev/null 2>&1; then
  echo "install.sh: cannot verify qt6-declarative >= 6.12.1 (pacman not found); nothing was changed" >&2
  exit 1
fi
if ! pacman -T 'qt6-declarative>=6.12.1' >/dev/null 2>&1; then
  qt_line="$(pacman -Q qt6-declarative 2>/dev/null || true)"
  if [[ -n "$qt_line" ]]; then
    echo "install.sh: $qt_line is older than 6.12.1 (QTBUG-149610: older Qt triggers unbounded clipboard reads in colour fields). Update qt6-declarative first; nothing was changed" >&2
  else
    echo "install.sh: qt6-declarative >= 6.12.1 is required (not installed); nothing was changed" >&2
  fi
  exit 1
fi
if ! record usable; then
  echo "install.sh: the install record cannot be kept (reason above); nothing was changed" >&2
  exit 1
fi
# So must each destination's directory, or its nearest existing ancestor:
# a write that fails half-way through step 4 would leave some files
# written and others not.
for path in "$binary" "$unit" "$cli"; do
  dir="$(dirname "$path")"
  probe="$dir"
  while [[ ! -e "$probe" && ! -L "$probe" ]]; do probe="$(dirname "$probe")"; done
  if [[ ! -d "$probe" || ! -w "$probe" || ! -x "$probe" ]]; then
    if [[ "$probe" == "$dir" ]]; then
      echo "install.sh: $dir is not a writable directory, so $path cannot be installed; nothing was changed" >&2
    else
      echo "install.sh: $probe is not a writable directory, so $dir cannot be created for $path; nothing was changed" >&2
    fi
    exit 1
  fi
done

# ---- 1. the helper, obtained before anything outside the checkout moves ----
version="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$here/manifest.json" | head -1)"
expected_prebuilt="oskar-daemon-$version-$(uname -m).tar.gz"
if [[ -z "$prebuilt" ]]; then
  candidate="$here/$expected_prebuilt"
  [[ -f "$candidate" ]] && prebuilt="$candidate"
fi

staged=""
if [[ -n "$prebuilt" ]]; then
  echo "Installing the prebuilt helper from $(basename -- "$prebuilt")..."
  # Every prebuilt archive must match the exact SHA256 pinned in this commit's
  # `prebuilt.sha256` before extraction — never extract an unverified or
  # mismatched release asset, even under --force.
  sums="$here/prebuilt.sha256"
  if [[ ! -f "$sums" ]]; then
    echo "install.sh: missing pinned prebuilt digest file $sums; refusing to extract an unverified archive. Nothing was changed." >&2
    exit 1
  fi
  expected_sum=""
  while read -r digest file rest || [[ -n "${digest:-}" ]]; do
    [[ -n "${digest:-}" && "${digest:0:1}" != "#" ]] || continue
    if [[ "$file" == "$expected_prebuilt" && -z "$rest" && "$digest" =~ ^[0-9a-f]{64}$ ]]; then
      expected_sum="$digest"
      break
    fi
  done < "$sums"
  if [[ -z "$expected_sum" ]]; then
    echo "install.sh: $sums has no pinned sha256 for $expected_prebuilt; refusing to extract an unverified archive. Nothing was changed." >&2
    exit 1
  fi
  if ! command -v sha256sum >/dev/null 2>&1; then
    echo "install.sh: sha256sum is required to verify $(basename -- "$prebuilt"); nothing was changed." >&2
    exit 1
  fi
  # Snapshot into a private 0700 work directory before hashing and extracting
  # so a concurrent swap of $prebuilt (or special tar names like '-' or 'a:b')
  # cannot divert extraction from the exact bytes verified.
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  cat < "$prebuilt" > "$work/prebuilt.tar.gz"
  actual_sum="$(sha256sum < "$work/prebuilt.tar.gz" | cut -c1-64)"
  if [[ "$actual_sum" != "$expected_sum" ]]; then
    echo "install.sh: sha256 mismatch for $(basename -- "$prebuilt") (expected $expected_sum for $expected_prebuilt, got $actual_sum); refusing to extract. Nothing was changed." >&2
    exit 1
  fi
  tar -xzf "$work/prebuilt.tar.gz" -C "$work"
  staged="$(find "$work" -type f -name oskar-daemon | head -n1)"
  [[ -n "$staged" ]] || { echo "$prebuilt holds no oskar-daemon" >&2; exit 1; }
elif command -v cargo >/dev/null; then
  echo "Building the input helper..."
  # Clear any previous build artifact so a misplaced build can never
  # silently install a stale binary; run from daemon/ so an unrelated
  # caller .cargo/config.toml is not inherited, and pass --target when
  # rustc reports the host triple so ~/.cargo/config.toml [build].target
  # cannot redirect the build either.
  rm -f "$here/daemon/target/release/oskar-daemon" \
        "$here/daemon/target"/*/release/oskar-daemon
  host_triple="$(rustc -vV 2>/dev/null | sed -n 's/^host: //p' || true)"
  (
    cd "$here/daemon"
    unset CARGO_BUILD_TARGET
    if [[ -n "$host_triple" ]]; then
      exec cargo build --locked --release \
        --manifest-path "$here/daemon/Cargo.toml" \
        --target-dir "$here/daemon/target" \
        --target "$host_triple"
    else
      exec cargo build --locked --release \
        --manifest-path "$here/daemon/Cargo.toml" \
        --target-dir "$here/daemon/target"
    fi
  )
  if [[ -n "$host_triple" && -f "$here/daemon/target/$host_triple/release/oskar-daemon" ]]; then
    staged="$here/daemon/target/$host_triple/release/oskar-daemon"
  elif [[ -f "$here/daemon/target/release/oskar-daemon" ]]; then
    staged="$here/daemon/target/release/oskar-daemon"
  else
    echo "install.sh: cargo finished without producing oskar-daemon under $here/daemon/target" >&2
    exit 1
  fi
elif ours "$binary"; then
  # The helper OSKar installed is in place, unchanged, and nothing here
  # can build a newer one: keep it. The panel says so if its protocol no
  # longer matches; the two ways to update are named.
  echo "No cargo: keeping the installed helper at $binary." >&2
  echo "To update it: omarchy pkg add rust and rerun, or install the release's prebuilt helper:" >&2
  echo "  bash install.sh --prebuilt oskar-daemon-<version>-$(uname -m).tar.gz" >&2
else
  echo "cargo is required to build the helper. Install it with:" >&2
  echo "  omarchy pkg add rust" >&2
  echo "or install the release's prebuilt helper without cargo:" >&2
  echo "  bash install.sh --prebuilt oskar-daemon-<version>-$(uname -m).tar.gz" >&2
  exit 1
fi

# ---- 2. another oskar.service that this unit would shadow ----
# A user unit takes the place of any oskar.service at a lower-priority
# path (/usr/lib, ~/.local/share) for this user. That is another
# program's unit unless it is the oskar package's own; installing over it
# needs consent, and even then its file and its enablement links are
# left alone.
resolved="$(systemctl --user show -p FragmentPath --value oskar.service 2>/dev/null || true)"
if [[ -n "$resolved" && "$resolved" != "$unit" ]] && ! [[ -e "$unit" && "$resolved" -ef "$unit" ]] \
    && ! { [[ "$resolved" == /usr/lib/systemd/user/oskar.service ]] \
      && command -v pacman >/dev/null 2>&1 \
      && [[ "$(pacman -Qqo "$resolved" 2>/dev/null)" == oskar ]]; }; then
  if [[ -z "$force" ]]; then
    echo "install.sh: a unit named oskar.service from $resolved is already on this system; installing OSKar's unit would take its place for this user." >&2
    echo "Nothing was changed. Rerun with --force to install anyway: that unit's file is not touched (it is shadowed), and its enablement links are left alone." >&2
    exit 3
  fi
  echo "install.sh: --force: OSKar's unit will shadow oskar.service from $resolved for this user; that file and its enablement links are left alone" >&2
fi

# ---- 3. ownership of the three destinations, before any write ----
foreign=()
for path in "$unit" "$binary" "$cli"; do
  if [[ -e "$path" || -L "$path" ]] && ! ours "$path"; then
    foreign+=("$path")
  fi
done
if ((${#foreign[@]})) && [[ -z "$force" ]]; then
  echo "install.sh: refusing to replace files that do not match OSKar's install record (OSKar did not install them, they changed since, or an OSKar version older than the record installed them):" >&2
  printf '  %s\n' "${foreign[@]}" >&2
  echo "Move them aside yourself, or rerun install.sh with --force: it moves each one aside under a dated name and deletes nothing." >&2
  echo "Files installed by an OSKar version older than its install record also need --force, once." >&2
  exit 3
fi
# --force is all or nothing: every move is checked possible first, and a
# move that still fails puts the ones before it back (their names are
# free — nothing has been written yet).
for path in ${foreign[@]+"${foreign[@]}"}; do
  parent="$(dirname "$path")"
  if [[ ! -w "$parent" || ! -x "$parent" ]]; then
    echo "install.sh: --force cannot move $path aside: $parent is not writable; nothing was moved" >&2
    exit 1
  fi
done
moved_from=()
moved_to=()
for path in ${foreign[@]+"${foreign[@]}"}; do
  if aside="$(record aside "$path" replaced)"; then
    moved_from+=("$path")
    moved_to+=("$aside")
    continue
  fi
  echo "install.sh: could not move $path aside" >&2
  for ((i = ${#moved_from[@]} - 1; i >= 0; i--)); do
    if mv -T -n -- "${moved_to[i]}" "${moved_from[i]}" \
        && [[ -e "${moved_from[i]}" || -L "${moved_from[i]}" ]] \
        && ! [[ -e "${moved_to[i]}" || -L "${moved_to[i]}" ]]; then
      echo "install.sh: moved ${moved_from[i]} back" >&2
    else
      echo "install.sh: could NOT move ${moved_to[i]} back to ${moved_from[i]}; it is still at ${moved_to[i]}" >&2
    fi
  done
  echo "install.sh: nothing was installed" >&2
  exit 1
done
for i in "${!moved_from[@]}"; do
  echo "install.sh: --force: ${moved_from[i]} did not match OSKar's install record; moved aside as ${moved_to[i]}" >&2
done

# ---- 4. the writes, each recorded as soon as it is in place ----
# An interruption between two writes then leaves every file already
# written recorded, and a rerun recognises them as OSKar's.
remember() {
  if ! record write "$1"; then
    echo "install.sh: $1 is installed but the install record could not be written; a later install will need --force for it" >&2
    exit 1
  fi
}
# A file goes in through a temp file beside it and a rename, so a write
# that fails part-way (a full disk) never replaces the working file.
put() { # <source> <mode> <destination>
  local tmp
  mkdir -p "$(dirname "$3")"
  tmp="$(mktemp "$(dirname "$3")/.$(basename "$3").XXXXXX")"
  if ! install -m "$2" "$1" "$tmp" || ! mv -f -T -- "$tmp" "$3"; then
    rm -f -- "$tmp"
    echo "install.sh: could not write $3; what was there before is unchanged" >&2
    exit 1
  fi
  remember "$3"
}
helper_outcome=kept
if [[ -n "$staged" ]]; then
  put "$staged" 755 "$binary"
  helper_outcome=installed
fi
# The unit and the lifecycle command come from this checkout either way:
# they are the panel's, and the panel is what lives here.
put "$here/systemd/oskar.service" 644 "$unit"

# The lifecycle command: same script the package installs as
# /usr/bin/oskar, exposed under the user's path. A symlink, so a
# checkout stays its own source of truth while it is the registered
# payload.
mkdir -p "$(dirname "$cli")"
if ! ln -sfn "$here/bin/oskar" "$cli"; then
  echo "install.sh: could not link $cli; the helper and the unit are installed and recorded, so a rerun finishes the install" >&2
  exit 1
fi
remember "$cli"

# ---- 5. systemd ----
systemctl --user daemon-reload
# enable/restart act on whatever file systemd resolves for the name; a
# unit elsewhere on its search path that shadows the one just written is
# not ours to switch on.
fragment="$(systemctl --user show -p FragmentPath --value oskar.service 2>/dev/null || true)"
if [[ -z "$fragment" || "$(realpath -e -- "$fragment" 2>/dev/null)" != "$(realpath -e -- "$unit")" ]]; then
  echo "install.sh: systemd resolves oskar.service to ${fragment:-nothing}, not the unit just installed at $unit; OSKar will not enable or start that one. Remove the other unit yourself, then rerun." >&2
  exit 1
fi
# Enabling acts on the unit just proven ours. If another unit's
# enablement link already holds the same name, systemctl refuses rather
# than replace it, and so does this script.
if ! systemctl --user enable oskar.service; then
  echo "install.sh: systemctl could not enable oskar.service (its message is above); OSKar's unit is installed but not enabled, and no other unit's enablement link was changed" >&2
  exit 1
fi

# Only start it now if there is a session to attach to. Outside one the unit
# would refuse on ConditionEnvironment and look like a failure.
# `oskar upgrade` sets OSKAR_DEFER_RESTART=1: it restarts the helper itself,
# once, after this script has succeeded.
if [[ "${OSKAR_DEFER_RESTART:-}" == 1 ]]; then
  echo "Helper $helper_outcome."
elif systemctl --user --quiet is-active graphical-session.target; then
  # A deliberate restart must not be refused by the crash-loop limiter
  # (five starts in 30 s): install, setup and upgrade back to back within
  # a minute are ordinary during a first install.
  systemctl --user reset-failed oskar.service 2>/dev/null || true
  systemctl --user restart oskar.service
  # "Running" means the new helper answers, not that systemd started it: a
  # check straight after this script would otherwise meet the old socket.
  socket="${XDG_RUNTIME_DIR:-$HOME/.run}/oskar/control.sock"
  version="$(sed -n 's/^PROTOCOL_VERSION="\(.*\)"$/\1/p' "$here/bin/oskar")"
  answered=""
  can_ask=""
  command -v socat >/dev/null && [[ -n "$version" ]] && can_ask=1
  for _ in $(seq 1 20); do
    [[ -n "$can_ask" ]] || break
    if [[ -S "$socket" ]] \
        && printf 'hello %s\n' "$version" \
          | timeout 2 socat -t1 - UNIX-CONNECT:"$socket" 2>/dev/null \
          | head -n1 | grep -q "^hello $version"; then
      answered=1
      break
    fi
    sleep 0.5
  done
  if [[ -n "$answered" ]]; then
    echo "Helper $helper_outcome and running."
  elif [[ -z "$can_ask" ]]; then
    echo "Helper $helper_outcome and started (install socat to have it checked)."
  else
    echo "Helper $helper_outcome, but it did not answer within 10 s; see: systemctl --user status oskar.service" >&2
  fi
else
  echo "Helper $helper_outcome. It will start with your next graphical session."
fi

# A caller (bin/oskar) opens a descriptor and names it here to learn what
# became of the helper: "installed", or "kept" when nothing could supply a
# newer one. Keeping it is a success for this script and not for an upgrade.
# A descriptor, not a path: a path left in the environment would be written.
if [[ "${OSKAR_HELPER_OUTCOME_FD:-}" =~ ^[1-9][0-9]*$ ]] && ((OSKAR_HELPER_OUTCOME_FD > 2)); then
  # Test descriptor existence before redirecting stderr so Bash cannot
  # reuse the same closed fd number as its saved stderr; ignore SIGPIPE so
  # a gone reader never fails an already-finished install.
  if [[ ! -e "/proc/self/fd/$OSKAR_HELPER_OUTCOME_FD" ]] \
      || ! ( trap '' PIPE; printf '%s\n' "$helper_outcome" >&"$OSKAR_HELPER_OUTCOME_FD" ) 2>/dev/null; then
    echo "install.sh: could not report on descriptor $OSKAR_HELPER_OUTCOME_FD (OSKAR_HELPER_OUTCOME_FD); the install itself is done" >&2
  fi
fi
if [[ "${OSKAR_DEFER_RESTART:-}" != 1 ]]; then
  # The shell keeps the panel it loaded until it restarts. Said, never done:
  # when to restart it is the user's choice. `oskar upgrade` does it itself.
  echo "Restart the shell to load the new panel: omarchy restart shell"
fi
