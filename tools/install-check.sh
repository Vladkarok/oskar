#!/usr/bin/env bash
# The install record's rule, in a sandbox: install.sh, uninstall.sh and
# bin/oskar run with a private HOME, XDG_RUNTIME_DIR, XDG_STATE_HOME and
# XDG_CONFIG_HOME, an otherwise empty environment, stubs first on PATH (a
# systemctl that logs every call, omarchy, omarchy-shell and the tools
# setup's preflight probes), a toolbox PATH without cargo, and a fake
# prebuilt tarball whose stand-in helper carries no marker of any kind.
# Nothing on the real machine is touched. Run by tools/run-tests.sh;
# standalone: tools/install-check.sh
set -uo pipefail
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
root="$sandbox/checkout"
mkdir -p "$root/daemon"
command cp -r "$repo_root/bin" "$repo_root/systemd" "$repo_root/install.sh" "$repo_root/uninstall.sh" "$repo_root/manifest.json" "$repo_root/Panel.qml" "$root/"
command cp "$repo_root/daemon/Cargo.toml" "$root/daemon/"
home="$sandbox/home"
unit="$home/.config/systemd/user/oskar.service"
cli="$home/.local/bin/oskar"
helper="$home/.local/libexec/oskar-daemon"
record_file="$home/.local/state/oskar/install-record"
reg="$home/.config/omarchy/plugins/io.github.vladkarok.oskar"
mkdir -p "$sandbox/bin" "$sandbox/run" "$sandbox/tmp" "$sandbox/toolbox" "$sandbox/withcargo" "$sandbox/datestub"

# systemctl: every call logged (per case, and for the whole run);
# is-active answers $STUB_ACTIVE (1: no session), for oskar.service itself
# $STUB_UNIT_ACTIVE when set; restart exits $STUB_RESTART. FragmentPath is, like
# systemd's search order: $STUB_FRAGMENT when set (a higher-priority
# override), else the user unit when one exists, else $STUB_SYSTEM_UNIT
# (a lower-priority oskar.service, e.g. /usr/lib's). enable links the
# resolved file into graphical-session.target.wants and, like systemd,
# refuses to replace a link there that points elsewhere; disable removes
# every oskar.service link by name.
cat > "$sandbox/bin/systemctl" <<EOF
#!/bin/sh
echo "systemctl \$*" >> "$sandbox/systemctl.log"
echo "systemctl \$*" >> "$sandbox/systemctl.all.log"
frag() {
  if [ "\$STUB_FRAGMENT" != auto ]; then echo "\$STUB_FRAGMENT"
  elif [ -e "\$HOME/.config/systemd/user/oskar.service" ]; then echo "\$HOME/.config/systemd/user/oskar.service"
  else echo "\$STUB_SYSTEM_UNIT"; fi
}
case "\$*" in
  *"show -p FragmentPath"*) frag; exit 0 ;;
  "--user enable oskar.service")
    f=\$(frag); [ -n "\$f" ] || exit 1
    w="\$HOME/.config/systemd/user/graphical-session.target.wants"; mkdir -p "\$w"
    if [ -L "\$w/oskar.service" ]; then
      [ "\$(readlink "\$w/oskar.service")" = "\$f" ] && exit 0
      echo "Failed to enable unit: File \$w/oskar.service already exists and is a symlink to \$(readlink "\$w/oskar.service")." >&2; exit 1
    fi
    ln -s "\$f" "\$w/oskar.service"; exit 0 ;;
  *disable*oskar.service*)
    # By name, as systemd does: every oskar.service enablement link goes,
    # whatever unit file it points at.
    rm -f "\$HOME"/.config/systemd/user/*.wants/oskar.service "\$HOME"/.config/systemd/user/*.requires/oskar.service
    exit 0 ;;
  *is-enabled*) echo enabled; exit 0 ;;
  *is-active*oskar.service*) st="\${STUB_UNIT_ACTIVE:-\$STUB_ACTIVE}"; [ "\$st" = 0 ] && echo active || echo inactive; exit "\$st" ;;
  *"restart oskar.service"*) exit "\${STUB_RESTART:-0}" ;;
  *is-active*) if [ "\$STUB_ACTIVE" = 0 ]; then echo active; else echo inactive; fi; exit "\$STUB_ACTIVE" ;;
esac
exit 0
EOF
for stub in omarchy omarchy-shell; do
  printf '#!/bin/sh\necho "%s $*" >> "%s/omarchy.log"\nexit 0\n' "$stub" "$sandbox" > "$sandbox/bin/$stub"
done
for stub in hyprctl jq wl-copy wl-paste; do printf '#!/bin/sh\nexit 0\n' > "$sandbox/bin/$stub"; done
printf '#!/bin/sh\nif [ "$1" = "-T" ] && [ "$2" = "qt6-declarative>=6.12.1" ]; then\n  [ -n "$STUB_QT_VER" ] || { echo "$2"; exit 127; }\n  [ "$(vercmp "$STUB_QT_VER" 6.12.1)" -ge 0 ] && exit 0\n  echo "$2"; exit 127\nfi\nif [ "$1" = "-Q" ] && [ "$2" = "qt6-declarative" ]; then\n  [ -n "$STUB_QT_VER" ] || exit 1\n  echo "qt6-declarative $STUB_QT_VER"\n  exit 0\nfi\nexit 1\n' > "$sandbox/bin/pacman"
printf '#!/bin/sh\necho "\tlibxkbcommon.so.0 (libc6,x86-64) => /usr/lib/libxkbcommon.so.0"\n' > "$sandbox/bin/ldconfig"
chmod +x "$sandbox"/bin/*
# Stand-ins for a write that fails part-way: an ln that cannot link,
# and an install that leaves a short file at its destination (a full disk).
mkdir -p "$sandbox/failln" "$sandbox/shortinstall"
printf '#!/bin/sh\necho "ln: Permission denied" >&2; exit 1\n' > "$sandbox/failln/ln"
printf '#!/bin/sh\nfor a; do last="$a"; done\nprintf short > "$last"\necho "install: No space left on device" >&2; exit 1\n' > "$sandbox/shortinstall/install"
chmod +x "$sandbox/failln/ln" "$sandbox/shortinstall/install"
for tool in bash sh tar sed grep find install ln mkdir readlink dirname basename uname head mktemp rm cat cmp printf cut sort seq sleep timeout gzip tr mv date realpath pwd sha256sum chmod vercmp; do
  path=$(command -v "$tool" 2>/dev/null) && ln -s "$path" "$sandbox/toolbox/$tool"
done
printf '#!/bin/sh\necho "cargo must not run" >&2; exit 99\n' > "$sandbox/withcargo/cargo"
printf '#!/bin/sh\necho "rustc 1.85.0"\necho "host: x86_64-unknown-linux-gnu"\n' > "$sandbox/withcargo/rustc"
chmod +x "$sandbox/withcargo/cargo" "$sandbox/withcargo/rustc"
printf '#!/bin/sh\necho 20260101-000000\n' > "$sandbox/datestub/date"; chmod +x "$sandbox/datestub/date"
mkdir -p "$sandbox/nosha" "$sandbox/nopacman"
for t in "$sandbox"/toolbox/*; do
  [[ "$(basename "$t")" == sha256sum ]] || ln -s "$(readlink "$t")" "$sandbox/nosha/$(basename "$t")"
done
for t in "$sandbox"/bin/*; do
  [[ "$(basename "$t")" == pacman ]] || ln -s "$t" "$sandbox/nopacman/$(basename "$t")"
done

# A prebuilt tarball with the release's layout; its helper is a plain
# script that says nothing about what it is.
stage="$sandbox/oskar-daemon-0.0.0-$(uname -m)"
mkdir -p "$stage"
printf '#!/bin/sh\nexit 0\n' > "$stage/oskar-daemon"; chmod +x "$stage/oskar-daemon"
command cp "$root/systemd/oskar.service" "$stage/oskar.service"; command cp "$root/bin/oskar" "$stage/oskar"
tarball="$sandbox/oskar-daemon-0.0.0-$(uname -m).tar.gz"
tar -czf "$tarball" -C "$sandbox" "$(basename "$stage")"
version=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$root/manifest.json" | head -1)
matching="$sandbox/oskar-daemon-$version-$(uname -m).tar.gz"; command cp "$tarball" "$matching"
printf '%s  %s\n' "$(sha256sum < "$matching" | cut -c1-64)" "$(basename "$matching")" > "$root/prebuilt.sha256"
mkdir -p "$sandbox/notar"
printf '#!/bin/sh\necho "tar must not run" >&2; exit 98\n' > "$sandbox/notar/tar"; chmod +x "$sandbox/notar/tar"

tpath="$sandbox/bin:$sandbox/toolbox"
sbx() {
  env -i HOME="$home" TMPDIR="$sandbox/tmp" XDG_RUNTIME_DIR="$sandbox/run" XDG_STATE_HOME="$home/.local/state" \
    XDG_CONFIG_HOME="$home/.config" PATH="$tpath" STUB_ACTIVE="${STUB_ACTIVE:-1}" \
    ${state_home_override:+XDG_STATE_HOME="$state_home_override"} \
    ${config_home_override:+XDG_CONFIG_HOME="$config_home_override"} \
    STUB_UNIT_ACTIVE="${STUB_UNIT_ACTIVE:-}" STUB_RESTART="${STUB_RESTART:-0}" \
    STUB_FRAGMENT="${STUB_FRAGMENT:-auto}" STUB_SYSTEM_UNIT="${STUB_SYSTEM_UNIT:-}" \
    STUB_QT_VER="${STUB_QT_VER-6.12.1-1}" "$@"
}
run() { sbx bash "${installer:-$root/install.sh}" "$@" >"$sandbox/out" 2>&1; echo $?; }
unrun() { sbx bash "$root/uninstall.sh" >"$sandbox/out" 2>&1; echo $?; }
oskar() { sbx bash "$root/bin/oskar" "$@" >"$sandbox/out" 2>&1; echo $?; }
rec() { sbx bash "$root/bin/oskar" record "$@" >/dev/null 2>&1; echo $?; }
sum() { sha256sum < "$1" | cut -c1-64; }
wants="$home/.config/systemd/user/graphical-session.target.wants/oskar.service"
theirs_link="$home/.config/systemd/user/default.target.wants/oskar.service"
# Another program's oskar.service, enabled before OSKar came.
foreign_enabled() { mkdir -p "$(dirname "$theirs_link")"; ln -sfn "$home/.local/share/systemd/user/oskar.service" "$theirs_link"; }
link_is() { if [[ -L "$1" ]]; then readlink "$1"; else echo none; fi; }
# What a path is, without following a link: "link:<text>" or "file:<sha256>".
what() { if [[ -L "$1" ]]; then echo "link:$(readlink "$1")"; else echo "file:$(sum "$1")"; fi; }
anyaside() { find "$home" "$sandbox/run" \( -name '*.replaced-*' -o -name '*.migrated-*' \) 2>/dev/null | wc -l; }
asides() { command ls -d "$1".replaced-* 2>/dev/null | wc -l; }
calls() { grep -c -E "$1" "$sandbox/systemctl.log"; }
written() { [[ -e "$unit" || -e "$helper" || -L "$cli" || -e "$record_file" ]] && echo written || echo untouched; }
reset() { rm -rf "$home" "$sandbox/run"; mkdir -p "$home" "$sandbox/run"; : > "$sandbox/systemctl.log"; : > "$sandbox/omarchy.log"; }
passed=0; failed=0
check() {
  if [[ "$2" == "$3" ]]; then echo "ok    $1"; passed=$((passed + 1))
  else echo "FAIL  $1: expected '$3', got '$2'"; echo "      output: $(tr '\n' '|' < "$sandbox/out" | cut -c1-300)"; failed=$((failed + 1)); fi
}

# Root ignores directory modes, so a read-only directory stops nothing
# there and the cases that depend on one would report a false failure.
dir_modes_bind() {
  local probe="$sandbox/modeprobe"
  mkdir -p "$probe"; chmod 555 "$probe"
  if : 2>/dev/null > "$probe/x"; then chmod 755 "$probe"; rm -rf "$probe"; return 1; fi
  chmod 755 "$probe"; rm -rf "$probe"
}
skipped=0
skip() { echo "skip  $1"; skipped=$((skipped + 1)); }

# ---- the record's primitive: matches ----
reset; mkdir -p "$sandbox/r"; printf 'one\n' > "$sandbox/r/f"; ln -sfn /x/one "$sandbox/r/l"
check "record write: a file and a link" "$(rec write "$sandbox/r/f" "$sandbox/r/l")" 0
check "matches: a recorded, unmodified file" "$(rec matches "$sandbox/r/f")" 0
check "  the same path spelled with a doubled slash" "$(rec matches "$sandbox//r/f")" 0
check "  the record is private (0600)" "$(stat -c %a "$record_file")" 600
check "matches: a recorded, unmodified link" "$(rec matches "$sandbox/r/l")" 0
printf 'onE\n' > "$sandbox/r/f"
check "matches: the same file with one byte changed" "$(rec matches "$sandbox/r/f")" 1
printf 'x\n' > "$sandbox/r/other"
check "matches: an unrecorded file" "$(rec matches "$sandbox/r/other")" 1
ln -sfn /x/two "$sandbox/r/l"
check "matches: a recorded link whose text changed" "$(rec matches "$sandbox/r/l")" 1
rm -f "$sandbox/r/f"; mkdir "$sandbox/r/f"
check "matches: a recorded path that is now a directory" "$(rec matches "$sandbox/r/f")" 1
check "write: a directory cannot be recorded" "$(rec write "$sandbox/r/f")" 1
printf 'rel\n' > "$sandbox/r/rel"; rec write "$sandbox/r/rel" >/dev/null
check "matches: a recorded file, by its absolute path" "$(rec matches "$sandbox/r/rel")" 0
check "matches: the same recorded file by a relative spelling" "$(cd "$sandbox" && rec matches r/rel)" 1
check "write: a path containing a tab is refused" "$(printf 'x\n' > "$sandbox/r/a$(printf '\t')b"; rec write "$sandbox/r/a$(printf '\t')b")" 1
check "  and not recorded" "$(grep -c 'a.b$' "$record_file")" 0
check "aside: an invalid word is refused" "$(rec aside "$sandbox/r/other" 'Bad-word')" 1
check "  and the file did not move" "$(cat "$sandbox/r/other")" x
check "usable: a normal home" "$(rec usable)" 0
check "matches: no path at all" "$(rec matches)" 1
check "forget: one path" "$(rec forget "$sandbox/r/f" "$sandbox/r/rel")" 0
check "  the other line stays" "$(grep -c "$sandbox/r/l" "$record_file")" 1
check "forget: the last path removes the record" "$(rec forget "$sandbox/r/l" >/dev/null; [[ -e "$record_file" ]] && echo kept || echo gone)" gone

# ---- install.sh: fresh, rerun, the no-toolchain branches ----
reset; check "fresh home: prebuilt install succeeds" "$(run --prebuilt "$matching")" 0
check "  the helper is the tarball's" "$(cmp -s "$stage/oskar-daemon" "$helper" && echo same)" same
check "  the unit is the checkout's" "$(cmp -s "$root/systemd/oskar.service" "$unit" && echo same)" same
check "  the command points at this checkout" "$(readlink -f "$cli")" "$(readlink -f "$root/bin/oskar")"
check "  the record lists the three paths" "$(wc -l < "$record_file")" 3
check "  each matches it" "$(rec matches "$unit")$(rec matches "$helper")$(rec matches "$cli")" 000
check "  the unit was reloaded and enabled" "$(calls 'daemon-reload|enable oskar.service')" 2
check "  and systemd was asked which unit it resolves (before writing, and after)" "$(calls 'show -p FragmentPath --value oskar.service')" 2
restart_line="Restart the shell to load the new panel: omarchy restart shell"
check "  its last line says how to load the new panel" "$(tail -n 1 "$sandbox/out")" "$restart_line"
check "  and it never restarts the shell itself" "$(wc -l < "$sandbox/omarchy.log")" 0
check "rerun over our own unmodified files succeeds, no --force" "$(run --prebuilt "$matching")" 0
check "  and moved nothing aside" "$(( $(asides "$unit") + $(asides "$helper") + $(asides "$cli") ))" 0
check "no cargo, no tarball, our helper: kept, exit 0" "$(run)" 0
check "  and it said so" "$(grep -c 'keeping the installed helper' "$sandbox/out")" 1
check "  the panel is new all the same: the last line says how to load it" "$(tail -n 1 "$sandbox/out")" "$restart_line"
check "a tarball beside install.sh is picked up" "$( command cp "$matching" "$root/" && r=$(run); rm -f "$root/$(basename "$matching")"; echo "$r")" 0
check "  via the prebuilt path" "$(grep -c 'Installing the prebuilt helper' "$sandbox/out")" 1
reset
tampered="$sandbox/tampered.tar.gz"; command cp "$matching" "$tampered"; printf 'x' >> "$tampered"
check "tampered prebuilt tarball: refused before tar runs, exit 1" "$(tpath="$sandbox/bin:$sandbox/notar:$sandbox/toolbox" run --prebuilt "$tampered")" 1
check "  reports sha256 mismatch and tar never ran" "$(grep -c 'sha256 mismatch' "$sandbox/out")$(grep -c 'tar must not run' "$sandbox/out")" 10
check "  nothing written" "$(written)" untouched
check "tampered prebuilt tarball with --force: still refused, exit 1" "$(tpath="$sandbox/bin:$sandbox/notar:$sandbox/toolbox" run --prebuilt "$tampered" --force)" 1
check "  nothing written" "$(written)" untouched
check "missing prebuilt.sha256: refused before tar runs, exit 1" "$(mv "$root/prebuilt.sha256" "$sandbox/saved.sha256"; r=$(tpath="$sandbox/bin:$sandbox/notar:$sandbox/toolbox" run --prebuilt "$matching"); mv "$sandbox/saved.sha256" "$root/prebuilt.sha256"; echo "$r")" 1
check "  reports missing digest and nothing written" "$(grep -c 'missing pinned prebuilt digest' "$sandbox/out")$(written)" 1untouched
check "no sha256sum on PATH with --prebuilt: refused before tar runs, exit 1" "$(tpath="$sandbox/bin:$sandbox/notar:$sandbox/nosha" run --prebuilt "$matching")" 1
check "  tar never ran and nothing written" "$(grep -c 'tar must not run' "$sandbox/out")$(written)" 0untouched
reset; check "no cargo, no tarball, no helper: exit 1 with the hint" "$(run)" 1
check "  the hint names both ways" "$(grep -c 'omarchy pkg add rust\|--prebuilt' "$sandbox/out")" 2
check "  and nothing says to restart the shell" "$(grep -c 'Restart the shell' "$sandbox/out")" 0
check "  nothing written" "$(written)" untouched
reset; echo x > "$sandbox/x"; tar -czf "$sandbox/empty.tar.gz" -C "$sandbox" x
check "a tarball without a matching pinned digest: exit 1" "$(run --prebuilt "$sandbox/empty.tar.gz")" 1
check "  nothing written" "$(written)" untouched
reset
empty_co="$sandbox/empty-co"; mkdir -p "$empty_co"
command cp -r "$root/bin" "$root/systemd" "$root/install.sh" "$root/manifest.json" "$empty_co/"
printf '%s  %s\n' "$(sha256sum < "$sandbox/empty.tar.gz" | cut -c1-64)" "$(basename "$matching")" > "$empty_co/prebuilt.sha256"
check "a pinned tarball without the helper: exit 1" "$(installer="$empty_co/install.sh" run --prebuilt "$sandbox/empty.tar.gz")" 1
check "  nothing written" "$(written)" untouched
check "a missing tarball: exit 2" "$(run --prebuilt "$sandbox/nope.tar.gz")" 2
check "an unknown flag: exit 2" "$(run --bogus)" 2
reset; check "with cargo and no tarball the build runs (here: the stub refuses, 99)" "$(tpath="$sandbox/bin:$sandbox/withcargo:$sandbox/toolbox" run)" 99
check "  a failed build writes nothing" "$(written)" untouched
reset; check "with cargo, a tarball still wins over the build" "$(tpath="$sandbox/bin:$sandbox/withcargo:$sandbox/toolbox" run --prebuilt "$matching")" 0
check "  and cargo never ran" "$(grep -c 'cargo must not run' "$sandbox/out")" 0

# ---- each destination foreign: refused, untouched; --force moves it aside ----
foreign_case() { # <name> <path> <maker>
  local name="$1" path="$2" maker="$3" before
  reset; mkdir -p "$(dirname "$path")"; eval "$maker"; before="$(what "$path")"
  check "foreign $name: refused, exit 3" "$(run --prebuilt "$matching")" 3
  check "  the message names it" "$(grep -c "^  $path\$" "$sandbox/out")" 1
  check "  and says --force deletes nothing" "$(grep -c 'deletes nothing' "$sandbox/out")" 1
  check "  it is identical (a link keeps its text)" "$(what "$path")" "$before"
  check "  nothing else was written" "$(for p in "$unit" "$helper" "$cli" "$record_file"; do [[ "$p" == "$path" ]] && continue; [[ -e "$p" || -L "$p" ]] && echo "$p"; done | wc -l)" 0
  check "  and systemd was only asked, never told anything" "$(grep -v -c 'show -p FragmentPath' "$sandbox/systemctl.log")" 0
  check "foreign $name with --force: installs" "$(run --prebuilt "$matching" --force)" 0
  check "  it was moved aside as it was (a link stays a link, same text)" "$(for a in "$path".replaced-*; do what "$a"; done)" "$before"
  check "  and the destination is recorded as ours" "$(rec matches "$path")" 0
}
foreign_case unit "$unit" 'printf "[Service]\nExecStart=/usr/bin/something-else\n" > "$unit"'
foreign_case helper "$helper" 'printf "someone elses program\n" > "$helper"'
foreign_case command "$cli" 'printf "#!/bin/sh\n" > "$cli"'
foreign_case "command link elsewhere" "$cli" 'ln -s /usr/bin/env "$cli"'
foreign_case "dangling command link" "$cli" 'ln -s "$sandbox/gone/bin/oskar" "$cli"'

# ---- content proves nothing: the old predicates' false positives ----
reset; mkdir -p "$(dirname "$helper")"; printf 'not a helper\noskar-daemon: looks like one\n' > "$helper"
check "a helper-named file carrying 'oskar-daemon: ': refused" "$(run --prebuilt "$matching")" 3
reset; mkdir -p "$(dirname "$unit")"; printf '[Service]\nExecStart=%%h/.local/libexec/oskar-daemon --theirs\n' > "$unit"
check "a unit whose ExecStart runs an oskar-daemon: refused" "$(run --prebuilt "$matching")" 3
reset; mkdir -p "$(dirname "$unit")"; printf '[Service]\nExecStart=/opt/foskar-daemon\n' > "$unit"
check "a foskar-daemon unit: refused" "$(run --prebuilt "$matching")" 3
reset; mkdir -p "$(dirname "$unit")"; command cp "$root/systemd/oskar.service" "$unit"
check "a byte-exact copy of our unit with no record line: refused" "$(run --prebuilt "$matching")" 3
check "  the refusal names the older-version case" "$(grep -c 'older than its install record' "$sandbox/out")" 1

# ---- a unit the user edited after install ----
reset; run --prebuilt "$matching" >/dev/null; printf '# my tweak\n' >> "$unit"
check "an edited unit: refused without --force" "$(run --prebuilt "$matching")" 3
check "  the edit survives" "$(grep -c '# my tweak' "$unit")" 1
check "an edited unit with --force: installs" "$(run --prebuilt "$matching" --force)" 0
check "  the edited copy is kept aside" "$(grep -l '# my tweak' "$unit".replaced-* 2>/dev/null | wc -l)" 1
check "  the unit is the checkout's again" "$(cmp -s "$root/systemd/oskar.service" "$unit" && echo same)" same

# ---- --force never moves anything before a helper is in hand ----
reset; mkdir -p "$(dirname "$helper")" "$(dirname "$unit")"; printf 'someone elses program\n' > "$helper"; printf 'theirs\n' > "$unit"
check "--force, no cargo, no tarball, foreign helper: exit 1" "$(run --force)" 1
check "  the foreign helper is untouched" "$(cat "$helper")" "someone elses program"
check "  the foreign unit is untouched" "$(cat "$unit")" "theirs"
check "  nothing moved aside" "$(( $(asides "$unit") + $(asides "$helper") ))" 0
check "  no command, no record" "$([[ -L "$cli" || -e "$record_file" ]] && echo written || echo untouched)" untouched

# ---- move-aside never lands on an existing name ----
reset; mkdir -p "$(dirname "$unit")"; printf 'theirs\n' > "$unit"
printf 'an older aside\n' > "$unit.replaced-20260101-000000"; mkdir "$unit.replaced-20260101-000000.1"
check "aside collision: --force installs" "$(tpath="$sandbox/datestub:$sandbox/bin:$sandbox/toolbox" run --prebuilt "$matching" --force)" 0
check "  the earlier aside of the same second survives" "$(cat "$unit.replaced-20260101-000000")" "an older aside"
check "  so does the directory after it" "$([[ -d "$unit.replaced-20260101-000000.1" ]] && echo kept)" kept
check "  the new aside has a name of its own" "$(cat "$unit.replaced-20260101-000000.2")" theirs

# ---- links: foreign unless recorded ----
reset; mkdir -p "$home/.local/bin"; ln -s "$sandbox/gone/bin/oskar" "$cli"; rec write "$cli" >/dev/null
check "a recorded dangling command link (its checkout is gone) is replaced" "$(run --prebuilt "$matching")" 0
check "  and now points here" "$(readlink -f "$cli")" "$(readlink -f "$root/bin/oskar")"

# ---- another checkout's install is taken over through the shared record ----
reset; other="$sandbox/other"; rm -rf "$other"; mkdir -p "$other"
command cp -r "$root/bin" "$root/systemd" "$root/install.sh" "$root/manifest.json" "$root/prebuilt.sha256" "$other/"
check "another checkout installs" "$(installer="$other/install.sh" run --prebuilt "$matching")" 0
check "  its command points there" "$(readlink -f "$cli")" "$(readlink -f "$other/bin/oskar")"
check "this checkout takes it over without --force" "$(run --prebuilt "$matching")" 0
check "  the command points here" "$(readlink -f "$cli")" "$(readlink -f "$root/bin/oskar")"
check "  nothing was moved aside" "$(( $(asides "$unit") + $(asides "$helper") + $(asides "$cli") ))" 0
check "  the record follows" "$(rec matches "$cli")" 0

# ---- uninstall.sh removes exactly what the record proves ----
reset; run --prebuilt "$matching" >/dev/null
check "uninstall after an install succeeds" "$(unrun)" 0
check "  the three are gone" "$([[ -e "$unit" || -e "$helper" || -L "$cli" ]] && echo left || echo gone)" gone
check "  and the record with them" "$([[ -e "$record_file" ]] && echo left || echo gone)" gone
check "  its enablement link is removed (the unit file is gone)" "$(link_is "$wants")" none
reset; run --prebuilt "$matching" >/dev/null; printf '# my tweak\n' >> "$unit"; printf 'someone elses program\n' > "$helper"
check "uninstall with an edited unit and a replaced helper" "$(unrun)" 0
check "  the edited unit stays" "$(grep -c '# my tweak' "$unit")" 1
check "  the replaced helper stays" "$(cat "$helper")" "someone elses program"
check "  the command, ours, is gone" "$([[ -L "$cli" ]] && echo left || echo gone)" gone
check "  the record forgot only the command" "$(grep -c -F "$cli" "$record_file"; wc -l < "$record_file")" "$(printf '0\n2')"
check "  it lists what stays, as not matching, never as not OSKar's" "$(grep -c -F -e "  $unit (does not match what OSKar installed)" -e "  $helper (does not match what OSKar installed)" "$sandbox/out")$(grep -c 'did not install' "$sandbox/out")" 20
check "  and says what oskar.service is now" "$(grep -c 'oskar.service is now enabled and inactive' "$sandbox/out")" 1
check "  the unit that stays is not disabled" "$(calls 'disable')" 0

# An edited unit that still runs the helper keeps the helper: no enabled
# unit is left pointing at a missing binary.
reset; run --prebuilt "$matching" >/dev/null; printf '# my tweak\n' >> "$unit"; hsum="$(sum "$helper")"; : > "$sandbox/systemctl.log"
check "uninstall with an edited unit that runs the helper" "$(unrun)" 0
check "  the unit stays" "$(grep -c '# my tweak' "$unit")" 1
check "  the helper stays with it, unchanged" "$(sum "$helper")" "$hsum"
check "  the command stays too, so uninstall.sh can finish" "$([[ -L "$cli" ]] && echo left || echo gone)" left
check "  it says why and how to finish" "$(grep -c -F "  $helper (OSKar's, kept because $unit was changed since OSKar installed it and still runs it)" "$sandbox/out")$(grep -c 'uninstall.sh --force' "$sandbox/out")" 11
check "  nothing disabled" "$(calls 'disable')" 0
check "  the helper stays recorded" "$(rec matches "$helper")" 0
check "then uninstall.sh --force" "$(sbx bash "$root/uninstall.sh" --force >"$sandbox/out" 2>&1; echo $?)" 0
check "  moves the edited unit aside, content kept" "$(grep -l '# my tweak' "$unit".uninstalled-* 2>/dev/null | wc -l)$([[ -e "$unit" ]] && echo left || echo gone)" 1gone
check "  removes the helper and the command" "$([[ -e "$helper" || -L "$cli" ]] && echo left || echo gone)" gone
check "  removes its own enablement link (the unit file is gone)" "$(link_is "$wants")" none
check "  and the record is gone" "$([[ -e "$record_file" ]] && echo left || echo gone)" gone
check "  it says where the unit went" "$(grep -c "moved aside as $unit.uninstalled-" "$sandbox/out")" 1

# A unit under our name that does not run our helper holds nothing back.
reset; run --prebuilt "$matching" >/dev/null; printf '[Service]\nExecStart=/usr/bin/something-else\n' > "$unit"; : > "$sandbox/systemctl.log"
check "uninstall with someone else's unit under the name" "$(unrun)" 0
check "  their unit stays" "$(grep -c something-else "$unit")" 1
check "  our helper goes" "$([[ -e "$helper" ]] && echo left || echo gone)" gone
check "  nothing disabled" "$(calls 'disable')" 0

# --force never disables a unit file that stays: here systemd runs /etc's.
reset; run --prebuilt "$matching" >/dev/null; printf '# my tweak\n' >> "$unit"; : > "$sandbox/systemctl.log"
check "uninstall --force while systemd resolves an /etc unit" "$(STUB_FRAGMENT=/etc/systemd/user/oskar.service sbx bash "$root/uninstall.sh" --force >"$sandbox/out" 2>&1; echo $?)" 0
check "  no disable of any kind" "$(calls 'disable')" 0

# Another program's enablement of an oskar.service survives every way
# OSKar switches itself off; OSKar's own link goes.
for how in uninstall force teardown; do
  reset; run --prebuilt "$matching" >/dev/null; foreign_enabled
  [[ "$how" == force ]] && printf '# my tweak\n' >> "$unit"
  case "$how" in
    uninstall) r="$(unrun)" ;;
    force) r="$(sbx bash "$root/uninstall.sh" --force >"$sandbox/out" 2>&1; echo $?)" ;;
    teardown) r="$(oskar teardown)" ;;
  esac
  check "foreign enablement link with $how: exit 0" "$r" 0
  check "  their link survives, same text" "$(link_is "$theirs_link")" "$home/.local/share/systemd/user/oskar.service"
  check "  ours is removed" "$(link_is "$wants")" none
  check "  and the output says which was left and why" "$(grep -c -F "enablement link left: $theirs_link" "$sandbox/out")" 1
done

# --force is all or nothing.
if dir_modes_bind; then
reset; run --prebuilt "$matching" >/dev/null; printf '# my tweak\n' >> "$unit"; printf 'someone elses\n' > "$helper"
chmod 555 "$(dirname "$helper")"
check "uninstall --force with the helper's directory read-only: exit 1" "$(sbx bash "$root/uninstall.sh" --force >"$sandbox/out" 2>&1; echo $?)" 1
chmod 755 "$(dirname "$helper")"
check "  the unit is at its own name, edit kept" "$(grep -c '# my tweak' "$unit")" 1
check "  the helper too" "$(cat "$helper")" "someone elses"
check "  the command too" "$([[ -L "$cli" ]] && echo kept)" kept
check "  no aside anywhere" "$(find "$home" -name '*.uninstalled-*' | wc -l)" 0
else skip "uninstall --force with the helper's directory read-only (directory modes do not bind this user)"; fi

# ---- oskar start: the panel's Retry ----
reset; run --prebuilt "$matching" >/dev/null; : > "$sandbox/systemctl.log"
check "start with our recorded unit" "$(oskar start)" 0
check "  starts it" "$(calls '^systemctl --user start oskar.service$')" 1
reset; mkdir -p "$(dirname "$unit")"; printf '[Service]\nExecStart=/usr/bin/something-else\n' > "$unit"
check "start with a foreign unit: exit 1" "$(oskar start)" 1
check "  starts nothing" "$(calls '(start|restart|reset-failed).*oskar.service')" 0
check "  and says why" "$(grep -c "not proven OSKar's" "$sandbox/out")" 1
reset
check "start with no unit at all: exit 1" "$(oskar start)" 1
check "  starts nothing" "$(calls '(start|restart|reset-failed).*oskar.service')" 0

# ---- uninstall.sh over an install older than the record ----
reset; run --prebuilt "$matching" >/dev/null; rm -f "$record_file"; ln -s "$root" "$reg" 2>/dev/null || { mkdir -p "$(dirname "$reg")"; ln -s "$root" "$reg"; }
before="$(what "$unit") $(what "$helper") $(what "$cli")"; : > "$sandbox/systemctl.log"; : > "$sandbox/omarchy.log"
check "uninstall with no file matching the record: exit 3" "$(unrun)" 3
check "  the three are untouched" "$(what "$unit") $(what "$helper") $(what "$cli")" "$before"
check "  no teardown: registration kept, plugin not disabled, unit not disabled" "$([[ -L "$reg" ]] && echo kept)$(wc -l < "$sandbox/omarchy.log")$(calls 'disable')" kept00
check "  it says the truth and both ways out" "$(grep -c 'older than its install record' "$sandbox/out")$(grep -c 'install.sh --force once' "$sandbox/out")$(grep -c 'or run uninstall.sh --force' "$sandbox/out")" 111
reset; run --prebuilt "$matching" >/dev/null
for how in missing unreadable; do
  other="$sandbox/other"; rm -rf "$other"; mkdir -p "$other"
  command cp -r "$root/bin" "$root/systemd" "$root/install.sh" "$root/uninstall.sh" "$root/manifest.json" "$root/prebuilt.sha256" "$other/"
  reset; installer="$other/install.sh" run --prebuilt "$matching" >/dev/null; mkdir -p "$(dirname "$reg")"; ln -s "$other" "$reg"
  rsum="$(sum "$record_file")"; : > "$sandbox/systemctl.log"
  if [[ "$how" == missing ]]; then rm -f "$other/bin/oskar"; else chmod 000 "$other/bin/oskar"; fi
  check "uninstall with bin/oskar $how: refuses" "$(sbx bash "$other/uninstall.sh" >"$sandbox/out" 2>&1; echo $?)" 1
  check "  removes nothing" "$([[ -e "$unit" && -e "$helper" && -L "$cli" && -L "$reg" ]] && echo kept)$(sum "$record_file")$(wc -l < "$sandbox/systemctl.log")" "kept${rsum}0"
  chmod 644 "$other/bin/oskar" 2>/dev/null
done

# ---- the record file itself ----
record_refusal() { # <name> <maker>
  reset; mkdir -p "$(dirname "$unit")"; printf 'theirs\n' > "$unit"; eval "$2"
  check "record $1: install refuses, exit 1" "$(run --prebuilt "$matching" --force)" 1
  check "  the foreign unit did not move" "$(cat "$unit")$(anyaside)" theirs0
  check "  nothing was written" "$([[ -e "$helper" || -L "$cli" ]] && echo written || echo untouched)" untouched
}
record_refusal "path is a directory" 'mkdir -p "$record_file"'
check "  the directory is still empty" "$(command ls -A "$record_file" | wc -l)" 0
record_refusal "path is a symlink" 'mkdir -p "$(dirname "$record_file")"; printf "mine\n" > "$sandbox/target"; ln -s "$sandbox/target" "$record_file"'
check "  the symlink and its target are unchanged" "$(readlink "$record_file") $(cat "$sandbox/target")" "$sandbox/target mine"
record_refusal "state dir is a file" 'mkdir -p "$home/.local/state"; printf "a file\n" > "$home/.local/state/oskar"'
check "  the file is unchanged" "$(cat "$home/.local/state/oskar")" "a file"
record_refusal "without sha256sum" 'tpath="$sandbox/bin:$sandbox/nosha"'
tpath="$sandbox/bin:$sandbox/toolbox"
check "usable: a directory at the record path is refused" "$(mkdir -p "$record_file"; rec usable)" 1
check "write: a directory at the record path is refused, never moved into" "$(printf 'y\n' > "$sandbox/r/y"; rec write "$sandbox/r/y"; command ls -A "$record_file" | wc -l)" "$(printf '1\n0')"
reset; mkdir -p "$sandbox/cwd/oskar"; printf 'the user file\n' > "$sandbox/cwd/oskar/install-record"
check "a relative XDG_STATE_HOME is ignored: install succeeds" "$(cd "$sandbox/cwd" && state_home_override=. run --prebuilt "$matching")" 0
check "  the user's ./oskar/install-record is untouched" "$(cat "$sandbox/cwd/oskar/install-record"; command ls -A "$sandbox/cwd/oskar" | wc -l)" "$(printf 'the user file\n1')"
check "  the record went to the default place" "$(wc -l < "$record_file")" 3

# ---- --force is all or nothing ----
if dir_modes_bind; then
reset; mkdir -p "$(dirname "$unit")" "$(dirname "$helper")"; printf 'their unit\n' > "$unit"; printf 'their helper\n' > "$helper"
chmod 555 "$(dirname "$helper")"
check "--force with the helper's directory read-only: exit 1" "$(run --prebuilt "$matching" --force)" 1
chmod 755 "$(dirname "$helper")"
check "  the unit is at its own name, same bytes" "$(cat "$unit")" "their unit"
check "  the helper too" "$(cat "$helper")" "their helper"
check "  no aside anywhere" "$(anyaside)" 0
check "  nothing written" "$([[ -L "$cli" || -e "$record_file" ]] && echo written || echo untouched)" untouched
else skip "--force with the helper's directory read-only (directory modes do not bind this user)"; fi

# ---- bin/oskar switches on or off only the unit that is OSKar's ----
reset; mkdir -p "$(dirname "$unit")"; printf '[Service]\nExecStart=/usr/bin/something-else\n' > "$unit"
check "teardown (source mode) with a foreign oskar.service" "$(oskar teardown)" 0
check "  systemd was never told to disable or stop it" "$(calls '(disable|stop|restart|enable).*oskar.service')" 0
check "  and teardown says why" "$(grep -c "not proven OSKar's" "$sandbox/out")" 1
check "  the foreign unit is byte-identical" "$(grep -c something-else "$unit")" 1
reset; run --prebuilt "$matching" >/dev/null; : > "$sandbox/systemctl.log"
check "teardown with our recorded unit" "$(oskar teardown)" 0
check "  stops it" "$(calls '^systemctl --user stop oskar.service$')" 1
check "  and removes its enablement link" "$(link_is "$wants")" none
reset; run --prebuilt "$matching" >/dev/null; : > "$sandbox/systemctl.log"
check "teardown when systemd resolves another file" "$(STUB_FRAGMENT=/etc/systemd/user/oskar.service oskar teardown)" 0
check "  leaves it alone" "$(calls '(disable|stop).*oskar.service')" 0

# The packaged unit's path proves nothing from a checkout: another
# package may ship oskar.service. Source mode never switches it.
pk=/usr/lib/systemd/user/oskar.service
reset; run --prebuilt "$matching" >/dev/null; : > "$sandbox/systemctl.log"
check "source mode, systemd resolves $pk: teardown" "$(STUB_FRAGMENT=$pk oskar teardown)" 0
check "  no disable or stop" "$(calls '(disable|stop).*oskar.service')" 0
reset; check "  setup dies" "$(STUB_ACTIVE=0 STUB_FRAGMENT=$pk oskar setup --prebuilt "$matching")" 1
check "  no enable or restart" "$(calls '(enable|start|restart).*oskar.service')" 0
reset; STUB_ACTIVE=0 oskar setup --prebuilt "$matching" >/dev/null; : > "$sandbox/systemctl.log"
check "  upgrade does not finish" "$(STUB_ACTIVE=0 STUB_FRAGMENT=$pk oskar upgrade --prebuilt "$matching")" 1
check "  no enable, restart or disable" "$(calls '(enable|start|restart|disable|stop).*oskar.service')" 0
mkdir -p "$sandbox/pacman"; printf '#!/bin/sh\n[ "$1 $2" = "-Qqo %s" ] && echo oskar\n' "$pk" > "$sandbox/pacman/pacman"; chmod +x "$sandbox/pacman/pacman"
reset; mkdir -p "$(dirname "$wants")"; ln -s "$pk" "$wants"; : > "$sandbox/systemctl.log"
check "source mode, pacman says the oskar package owns $pk: teardown" "$(tpath="$sandbox/pacman:$sandbox/bin:$sandbox/toolbox" STUB_FRAGMENT=$pk oskar teardown)" 0
check "  stops it" "$(calls '^systemctl --user stop oskar.service$')" 1
check "  and removes the link to it" "$(link_is "$wants")" none

# ---- install.sh does not shadow another oskar.service unasked ----
for other_unit in /usr/lib/systemd/user/oskar.service "$home/.local/share/systemd/user/oskar.service"; do
  reset
  check "another oskar.service at $other_unit: refused, exit 3" "$(STUB_SYSTEM_UNIT="$other_unit" run --prebuilt "$matching")" 3
  check "  it says so" "$(grep -c "a unit named oskar.service from $other_unit is already on this system" "$sandbox/out")" 1
  check "  nothing written" "$(written)" untouched
  foreign_enabled
  check "  with --force: installs" "$(STUB_SYSTEM_UNIT="$other_unit" run --prebuilt "$matching" --force)" 0
  check "  their enablement link is untouched" "$(link_is "$theirs_link")" "$home/.local/share/systemd/user/oskar.service"
done
reset; mkdir -p "$(dirname "$wants")"; ln -s /usr/lib/systemd/user/oskar.service "$wants"
check "--force when their link holds the very name OSKar would enable: exit 1" "$(STUB_SYSTEM_UNIT=/usr/lib/systemd/user/oskar.service run --prebuilt "$matching" --force)" 1
check "  their link is untouched" "$(link_is "$wants")" /usr/lib/systemd/user/oskar.service
check "  and it says OSKar's unit is installed but not enabled" "$(grep -c 'installed but not enabled' "$sandbox/out")" 1

reset; mkdir -p "$(dirname "$unit")"; printf '[Service]\nExecStart=/usr/bin/something-else\n' > "$unit"
check "setup with a foreign unit present: dies" "$(oskar setup --prebuilt "$matching")" 1
check "  naming the unit and the way out" "$(grep -c -F "  $unit" "$sandbox/out")$(grep -c 'nothing was activated' "$sandbox/out")" 11
check "  no enable, start or restart of oskar.service" "$(calls '(enable|start|restart).*oskar.service')" 0
check "  nothing registered" "$([[ -e "$reg" || -L "$reg" ]] && echo registered || echo none)" none
reset
check "setup when systemd resolves an /etc unit over ours: dies" "$(STUB_FRAGMENT=/etc/systemd/user/oskar.service oskar setup --prebuilt "$matching")" 1
check "  no enable, start or restart of oskar.service" "$(calls '(enable|start|restart).*oskar.service')" 0
reset
check "setup in a live session with our unit" "$(STUB_ACTIVE=0 oskar setup --prebuilt "$matching")" 0
check "  enables and restarts it" "$(calls '^systemctl --user (enable|restart) oskar.service')" 3
check "  restarting it exactly once" "$(calls '^systemctl --user restart oskar.service$')" 1
check "  after the last enable, so nothing replaces that instance" "$(grep -E '(enable|restart) oskar.service$' "$sandbox/systemctl.log" | tail -n 1)" "systemctl --user restart oskar.service"
check "  and says how to load the new panel, without restarting the shell" "$(grep -c -x -F "$restart_line" "$sandbox/out")$(grep -c 'restart shell' "$sandbox/omarchy.log")" 10
reset
check "setup with no live session: exit 0, enabled, nothing restarted" "$(oskar setup --prebuilt "$matching")$(calls 'restart oskar.service')$(link_is "$wants")" "00$unit"
check "  it says when the helper starts and how to load the panel" "$(grep -c 'starts with your next graphical session' "$sandbox/out")$(grep -c -x -F "$restart_line" "$sandbox/out")" 11
reset
check "setup whose helper cannot be restarted: exit 1, and it says so" "$(STUB_ACTIVE=0 STUB_RESTART=1 oskar setup --prebuilt "$matching")$(grep -c 'could not restart oskar.service' "$sandbox/out")" 11
check "  without claiming that nothing was activated, or that setup is complete" "$(grep -c 'nothing was activated\|setup complete' "$sandbox/out")" 0
check "  the panel is registered and the unit enabled, as it says" "$(link_is "$reg") $(link_is "$wants")" "$root $unit"

# ---- nothing named omarchy-osk is ever touched ----
reset
theirs=("$home/.config/omarchy-osk/settings" "$home/.local/state/omarchy-osk/db" "$sandbox/run/omarchy-osk/their-file"
  "$home/.config/systemd/user/omarchy-osk.service" "$home/.local/libexec/omarchy-osk-daemon")
for f in "${theirs[@]}"; do mkdir -p "$(dirname "$f")"; printf 'theirs: %s\n' "$f" > "$f"; done
printf '[Service]\nExecStart=%%h/.local/libexec/omarchy-osk-daemon\n' > "$home/.config/systemd/user/omarchy-osk.service"
before="$(for f in "${theirs[@]}"; do sum "$f"; done)"
check "omarchy-osk world: setup" "$(STUB_ACTIVE=0 oskar setup --prebuilt "$matching")" 0
check "omarchy-osk world: upgrade" "$(STUB_ACTIVE=0 oskar upgrade --prebuilt "$matching")" 0
check "omarchy-osk world: teardown" "$(oskar teardown)" 0
check "  every omarchy-osk file is byte-identical" "$(for f in "${theirs[@]}"; do sum "$f"; done)" "$before"
check "  and nothing was moved aside beside them" "$(command ls -d "$home"/.config/omarchy-osk* "$home"/.local/state/omarchy-osk* "$sandbox"/run/omarchy-osk* "$home"/.config/systemd/user/omarchy-osk* "$home"/.local/libexec/omarchy-osk* | wc -l)" 5
check "  systemctl never named it" "$(calls 'omarchy-osk')" 0
check "  the shell calls were logged (the check below is not vacuous)" "$(grep -c 'omarchy plugin enable io.github.vladkarok.oskar' "$sandbox/omarchy.log")" 1
check "  nor did the shell calls" "$(grep -c -E 'omarchy-osk|vladkarok\.osk( |$)' "$sandbox/omarchy.log")" 0

# ---- setup refuses a real-directory registration before it changes anything ----
reset; mkdir -p "$reg"; printf 'their checkout\n' > "$reg/README"
check "setup with a real-directory registration that is not this checkout: dies" "$(oskar setup --prebuilt "$matching")" 1
check "  it names the directory and says nothing was changed" "$(grep -c 'is a real directory' "$sandbox/out")$(grep -c 'nothing was changed' "$sandbox/out")" 11
check "  install.sh never ran: nothing written" "$(written)" untouched
check "  systemd was never called" "$(wc -l < "$sandbox/systemctl.log")" 0
reset; run --prebuilt "$matching" >/dev/null; mkdir -p "$reg"; printf 'their checkout\n' > "$reg/README"
before="$(what "$unit") $(what "$helper") $(what "$cli") $(sum "$record_file")"; : > "$sandbox/systemctl.log"
check "setup over an install with a real-directory registration: dies" "$(oskar setup --prebuilt "$matching")" 1
check "  the installed files and the record are unchanged" "$(what "$unit") $(what "$helper") $(what "$cli") $(sum "$record_file")" "$before"
check "  systemd was never called" "$(wc -l < "$sandbox/systemctl.log")" 0

# ---- nothing runs as root: it would build and install into root's home ----
unshare_bin="$(command -v unshare 2>/dev/null || true)"
if [[ -n "$unshare_bin" ]] && "$unshare_bin" -r true 2>/dev/null; then
  asroot() { sbx "$unshare_bin" -r bash "$@" >"$sandbox/out" 2>&1; echo $?; }
  reset
  check "install.sh as root: refused, exit 1" "$(asroot "$root/install.sh" --prebuilt "$matching")" 1
  check "  it names sudo" "$(grep -c 'not with sudo or as root' "$sandbox/out")" 1
  check "  nothing written" "$(written)" untouched
  check "  systemd was never called" "$(wc -l < "$sandbox/systemctl.log")" 0
  reset; run --prebuilt "$matching" >/dev/null; mkdir -p "$(dirname "$reg")"; ln -s "$root" "$reg"
  before="$(what "$unit") $(what "$helper") $(what "$cli") $(sum "$record_file") $(what "$reg")"
  : > "$sandbox/systemctl.log"; : > "$sandbox/omarchy.log"
  check "uninstall.sh as root: refused, exit 1, naming sudo" "$(asroot "$root/uninstall.sh")$(grep -c 'not with sudo or as root' "$sandbox/out")" 11
  for verb in setup upgrade teardown start unlink-enablement "record write $unit" "record forget $unit" "record aside $unit replaced"; do
    # shellcheck disable=SC2086
    check "oskar ${verb% /*} as root: refused, exit 1, naming sudo" "$(asroot "$root/bin/oskar" $verb)$(grep -c 'not with sudo or as root' "$sandbox/out")" 11
  done
  check "  every file, the record and the registration are unchanged" "$(what "$unit") $(what "$helper") $(what "$cli") $(sum "$record_file") $(what "$reg")" "$before"
  check "  neither systemd nor the shell was called" "$(wc -l < "$sandbox/systemctl.log")$(wc -l < "$sandbox/omarchy.log")" 00
  check "oskar status as root still reports" "$(asroot "$root/bin/oskar" status)" 0
else skip "the root refusals (no unprivileged user namespace for unshare -r)"; fi

# ---- the destinations are checked before anything is written ----
reset; mkdir -p "$home/.local"; ln -s "$sandbox/gone" "$home/.local/bin"
check "~/.local/bin a dangling symlink: refused, exit 1" "$(run --prebuilt "$matching")" 1
check "  it names it and says nothing was changed" "$(grep -c "$home/.local/bin" "$sandbox/out")$(grep -c 'nothing was changed' "$sandbox/out")" 11
check "  nothing written" "$(written)" untouched
if dir_modes_bind; then
reset; mkdir -p "$home/.local/bin"; chmod 555 "$home/.local/bin"
check "~/.local/bin read-only: refused, exit 1" "$(run --prebuilt "$matching")" 1
chmod 755 "$home/.local/bin"
check "  nothing written" "$(written)" untouched
else skip "~/.local/bin read-only (directory modes do not bind this user)"; fi

# ---- each file is recorded as it is written ----
reset
check "the command link fails after the helper and unit are written: exit non-zero" "$(tpath="$sandbox/bin:$sandbox/failln:$sandbox/toolbox" run --prebuilt "$matching" | grep -cv '^0$')" 1
check "  the helper and the unit already written are recorded" "$(rec matches "$helper")$(rec matches "$unit")" 00
check "  a rerun finishes without --force" "$(run --prebuilt "$matching")" 0
check "  and moves nothing aside" "$(anyaside)" 0

# ---- a helper write that fails never replaces the working helper ----
reset; run --prebuilt "$matching" >/dev/null; hsum="$(sum "$helper")"
check "the helper's write fails part-way (disk full): exit non-zero" "$(tpath="$sandbox/bin:$sandbox/shortinstall:$sandbox/toolbox" run --prebuilt "$matching" | grep -cv '^0$')" 1
check "  the installed helper is unchanged and still recorded" "$(sum "$helper") $(rec matches "$helper")" "$hsum 0"
check "  the unit is unchanged and still recorded" "$(cmp -s "$root/systemd/oskar.service" "$unit" && echo same) $(rec matches "$unit")" "same 0"
check "  no temporary file is left beside them" "$(command ls -A "$(dirname "$helper")" | wc -l)$(command ls -A "$(dirname "$unit")" | grep -vc -e '^oskar.service$' -e '\.wants$')" 10

# ---- a build is installed from where cargo wrote it, never a stale one ----
# This cargo picks its target directory as the real one does: --target-dir,
# else CARGO_TARGET_DIR, else target/ beside the manifest.
mkdir -p "$sandbox/targetcargo"
cat > "$sandbox/targetcargo/cargo" <<'STUB'
#!/bin/sh
manifest="" dir="" target=""
while [ $# -gt 0 ]; do
  case "$1" in
    --manifest-path) manifest="$2"; shift ;;
    --manifest-path=*) manifest="${1#*=}" ;;
    --target-dir) dir="$2"; shift ;;
    --target-dir=*) dir="${1#*=}" ;;
    --target) target="$2"; shift ;;
    --target=*) target="${1#*=}" ;;
  esac
  shift
done
if [ -z "$target" ] && [ -n "${CARGO_BUILD_TARGET:-}" ]; then
  target="$CARGO_BUILD_TARGET"
fi
if [ -z "$target" ] && [ -f "$HOME/.cargo/config.toml" ]; then
  target="$(sed -n 's/^target[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$HOME/.cargo/config.toml" | head -n1)"
fi
dir="${dir:-${CARGO_TARGET_DIR:-$(dirname "$manifest")/target}}"
sub="${target:+$target/}"
mkdir -p "$dir/${sub}release" && printf fresh > "$dir/${sub}release/oskar-daemon"
STUB
cat > "$sandbox/targetcargo/rustc" <<'STUB'
#!/bin/sh
echo "rustc 1.85.0"
echo "host: x86_64-unknown-linux-gnu"
STUB
chmod +x "$sandbox/targetcargo/cargo" "$sandbox/targetcargo/rustc"
for ambient in "" "$sandbox/elsewhere"; do
  reset; mkdir -p "$root/daemon/target/release"; printf stale > "$root/daemon/target/release/oskar-daemon"
  check "a build with CARGO_TARGET_DIR='${ambient:+elsewhere}' over a stale binary: exit 0" "$(tpath="$sandbox/bin:$sandbox/targetcargo:$sandbox/toolbox" sbx ${ambient:+CARGO_TARGET_DIR="$ambient"} bash "$root/install.sh" >"$sandbox/out" 2>&1; echo $?)" 0
  check "  the fresh build is installed, not the stale one" "$(cat "$helper")" fresh
  rm -rf "$root/daemon/target" "$sandbox/elsewhere"
done
reset; mkdir -p "$root/daemon/target/release"; printf stale > "$root/daemon/target/release/oskar-daemon"
check "a build with CARGO_BUILD_TARGET set over a stale binary: exit 0" "$(tpath="$sandbox/bin:$sandbox/targetcargo:$sandbox/toolbox" sbx CARGO_BUILD_TARGET=x86_64-unknown-linux-gnu bash "$root/install.sh" >"$sandbox/out" 2>&1; echo $?)" 0
check "  the fresh build is installed, not the stale one" "$(cat "$helper")" fresh
rm -rf "$root/daemon/target"
reset; mkdir -p "$root/daemon/target/release" "$home/.cargo"
printf '[build]\ntarget = "x86_64-unknown-linux-gnu"\n' > "$home/.cargo/config.toml"
printf stale > "$root/daemon/target/release/oskar-daemon"
check "a build with ~/.cargo/config.toml [build].target over a stale binary: exit 0" "$(tpath="$sandbox/bin:$sandbox/targetcargo:$sandbox/toolbox" sbx bash "$root/install.sh" >"$sandbox/out" 2>&1; echo $?)" 0
check "  the fresh build is installed, not the stale one" "$(cat "$helper")" fresh
rm -rf "$root/daemon/target" "$home/.cargo"
reset; mkdir -p "$sandbox/exttarget/release"; printf untouched > "$sandbox/exttarget/release/oskar-daemon"
ln -s "$sandbox/exttarget" "$root/daemon/target"
check "a failing build with daemon/target as a directory symlink: exit 99" "$(tpath="$sandbox/bin:$sandbox/withcargo:$sandbox/toolbox" run)" 99
check "  an unrecorded binary behind the symlink survives untouched" "$(cat "$sandbox/exttarget/release/oskar-daemon")" untouched
rm -rf "$root/daemon/target" "$sandbox/exttarget"
mkdir -p "$sandbox/norustc"; cp "$sandbox/targetcargo/cargo" "$sandbox/norustc/cargo"
reset; mkdir -p "$root/daemon/target/release"; printf stale > "$root/daemon/target/release/oskar-daemon"
check "cargo without rustc on PATH fails closed instead of staging a stale binary: exit 1" "$(tpath="$sandbox/bin:$sandbox/norustc:$sandbox/toolbox" run)" 1
check "  nothing was installed" "$(written)" untouched
rm -rf "$root/daemon/target"

# ---- what became of the helper travels over a descriptor, never a path ----
for verb in install upgrade; do
  printf 'precious\n' > "$sandbox/precious"; ln -sfn "$sandbox/precious" "$sandbox/precious-link"
  reset; mkdir -p "$(dirname "$reg")"; ln -s "$root" "$reg"
  cmd=("$root/install.sh" --prebuilt "$matching"); [[ "$verb" == upgrade ]] && cmd=("$root/bin/oskar" upgrade --prebuilt "$matching")
  check "$verb with OSKAR_HELPER_OUTCOME_FILE naming a symlink: exit 0" "$(sbx OSKAR_HELPER_OUTCOME_FILE="$sandbox/precious-link" bash "${cmd[@]}" >"$sandbox/out" 2>&1; echo $?)" 0
  check "  the link and the file behind it are untouched" "$(readlink "$sandbox/precious-link") $(cat "$sandbox/precious")" "$sandbox/precious precious"
done
reset
check "install.sh reports a new helper on OSKAR_HELPER_OUTCOME_FD" "$(sbx OSKAR_HELPER_OUTCOME_FD=7 bash "$root/install.sh" --prebuilt "$matching" 7>"$sandbox/fd" >"$sandbox/out" 2>&1; echo $?)$(cat "$sandbox/fd")" 0installed
check "  and a kept one" "$(sbx OSKAR_HELPER_OUTCOME_FD=7 bash "$root/install.sh" 7>"$sandbox/fd" >"$sandbox/out" 2>&1; echo $?)$(cat "$sandbox/fd")" 0kept
reset
check "  closed FD 10 exits 0 without leaking 'installed' onto stderr" "$(sbx OSKAR_HELPER_OUTCOME_FD=10 bash "$root/install.sh" --prebuilt "$matching" 10>&- >"$sandbox/out" 2>"$sandbox/err"; echo $?)$(grep -cx 'installed' "$sandbox/err")$(grep -c 'could not report on descriptor 10' "$sandbox/err")" 001
reset
check "  broken pipe on outcome FD exits 0 (SIGPIPE isolated)" "$(python3 -I -c 'import os, subprocess, sys
r, w = os.pipe(); os.close(r)
env = {"HOME": sys.argv[3], "TMPDIR": sys.argv[4], "XDG_RUNTIME_DIR": sys.argv[5], "XDG_STATE_HOME": sys.argv[3] + "/.local/state", "XDG_CONFIG_HOME": sys.argv[3] + "/.config", "PATH": sys.argv[6], "STUB_QT_VER": "6.12.1-1", "STUB_ACTIVE": "0", "STUB_RESTART": "0", "STUB_FRAGMENT": "auto", "OSKAR_HELPER_OUTCOME_FD": str(w)}
p = subprocess.run(["bash", sys.argv[1], "--prebuilt", sys.argv[2]], env=env, pass_fds=(w,), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
os.close(w)
print(p.returncode, int("could not report on descriptor" in p.stderr))
' "$root/install.sh" "$matching" "$home" "$sandbox/tmp" "$sandbox/run" "$sandbox/bin:$sandbox/toolbox")" "0 1"
for bad in 0 1 2 08 x '7;id' 9; do
  check "OSKAR_HELPER_OUTCOME_FD='$bad' (no channel): the install still succeeds, the bare word is not printed" "$(sbx OSKAR_HELPER_OUTCOME_FD="$bad" bash "$root/install.sh" --prebuilt "$matching" 9>&- >"$sandbox/out" 2>&1; echo $?)$(grep -c '^installed$' "$sandbox/out")" 00
done
# Interrupted mid-build, by a signal to the whole process group as Ctrl-C
# sends it: nothing is left in the temporary directory.
if command -v setsid >/dev/null 2>&1; then
  mkdir -p "$sandbox/killcargo"
  cp "$sandbox/withcargo/rustc" "$sandbox/killcargo/rustc"
  for sig in INT TERM; do
    printf '#!/bin/sh\necho building > "%s/reached"\nkill -%s 0\nsleep 5\n' "$sandbox" "$sig" > "$sandbox/killcargo/cargo"; chmod +x "$sandbox/killcargo/cargo"
    reset; mkdir -p "$(dirname "$reg")"; ln -s "$root" "$reg"; rm -f "$sandbox/reached"; rm -rf "$sandbox/tmp"; mkdir "$sandbox/tmp"
    tpath="$sandbox/bin:$sandbox/killcargo:$sandbox/toolbox" sbx "$(command -v setsid)" -w bash "$root/bin/oskar" upgrade >"$sandbox/out" 2>&1
    check "upgrade interrupted by SIG$sig during the build leaves no temporary file" "$(cat "$sandbox/reached") $(command ls -A "$sandbox/tmp" | wc -l)" "building 0"
  done
else skip "upgrade interrupted during the build (no setsid)"; fi

# ---- an upgrade restarts the helper once, and is the only one to ----
restarts() { calls '^systemctl --user restart oskar.service$'; }
for state in "0 0 1" "0 3 1" "3 0 1" "3 3 0"; do
  read -r session service want <<<"$state"
  reset; mkdir -p "$(dirname "$reg")"; ln -s "$root" "$reg"
  check "upgrade, session is-active=$session, service is-active=$service: exit 0" "$(STUB_ACTIVE=$session STUB_UNIT_ACTIVE=$service oskar upgrade --prebuilt "$matching")" 0
  check "  restarts oskar.service $want time(s)" "$(restarts)" "$want"
  check "  the unit is enabled" "$(link_is "$wants")" "$unit"
done
reset; mkdir -p "$(dirname "$reg")"; ln -s "$root" "$reg"
check "upgrade whose install.sh fails: exit 1, 'nothing was restarted'" "$(tpath="$sandbox/bin:$sandbox/withcargo:$sandbox/toolbox" STUB_ACTIVE=0 oskar upgrade)$(grep -c 'nothing was restarted' "$sandbox/out")" 11
check "  and nothing was" "$(restarts)$(grep -c 'restart shell' "$sandbox/omarchy.log")" 00
check "upgrade whose helper cannot be restarted: exit 1, and it says so" "$(STUB_ACTIVE=0 STUB_RESTART=1 oskar upgrade --prebuilt "$matching")$(grep -c 'could not restart oskar.service' "$sandbox/out")$(grep -c 'nothing was restarted\|upgrade complete' "$sandbox/out")" 110
reset
check "install.sh on its own in a live session still restarts it, once" "$(STUB_ACTIVE=0 run --prebuilt "$matching")$(restarts)" 01
check "  and still says how to load the new panel" "$(tail -n 1 "$sandbox/out")" "$restart_line"
reset
check "install.sh told to leave the restart (OSKAR_DEFER_RESTART=1): enables, restarts nothing" "$(STUB_ACTIVE=0 sbx OSKAR_DEFER_RESTART=1 bash "$root/install.sh" --prebuilt "$matching" >"$sandbox/out" 2>&1; echo $?)$(restarts)$(link_is "$wants")" "00$unit"

# ---- oskar upgrade never calls a kept helper an upgrade ----
reset; run --prebuilt "$matching" >/dev/null; mkdir -p "$(dirname "$reg")"; ln -s "$root" "$reg"
hsum="$(sum "$helper")"; : > "$sandbox/systemctl.log"; : > "$sandbox/omarchy.log"
check "upgrade with no cargo, no tarball and our helper: exit 1" "$(STUB_ACTIVE=0 oskar upgrade)" 1
check "  it says what was updated and what was not" "$(grep -c 'panel updated, helper NOT updated' "$sandbox/out")" 1
check "  naming both ways to update the helper" "$(grep -c 'omarchy pkg add rust.*oskar upgrade --prebuilt <tarball>' "$sandbox/out")" 1
check "  and never calls the upgrade complete" "$(grep -c 'upgrade complete' "$sandbox/out")" 0
check "  the helper is the one that was there" "$(sum "$helper")" "$hsum"
check "  it does not ask for the shell restart it does itself" "$(grep -c 'Restart the shell' "$sandbox/out")" 0
check "  the unit and the shell are restarted all the same" "$(grep -c 'helper restarted' "$sandbox/out")$(grep -c '^omarchy restart shell$' "$sandbox/omarchy.log")" 11
check "upgrade with a tarball: exit 0, complete" "$(STUB_ACTIVE=0 oskar upgrade --prebuilt "$matching")$(grep -c 'upgrade complete' "$sandbox/out")$(grep -c 'NOT updated' "$sandbox/out")" 010
# cargo on PATH proves nothing about what install.sh did: a build that
# succeeds is an updated helper, a build that fails is no upgrade at all.
mkdir -p "$sandbox/buildcargo" "$root/daemon/target/x86_64-unknown-linux-gnu/release"
printf '#!/bin/sh\nmkdir -p "%s"\nprintf built > "%s/oskar-daemon"\n' "$root/daemon/target/x86_64-unknown-linux-gnu/release" "$root/daemon/target/x86_64-unknown-linux-gnu/release" > "$sandbox/buildcargo/cargo"
printf '#!/bin/sh\necho "rustc 1.85.0"\necho "host: x86_64-unknown-linux-gnu"\n' > "$sandbox/buildcargo/rustc"
chmod +x "$sandbox/buildcargo/cargo" "$sandbox/buildcargo/rustc"
check "upgrade with a cargo that builds: exit 0, complete" "$(tpath="$sandbox/bin:$sandbox/buildcargo:$sandbox/toolbox" STUB_ACTIVE=0 oskar upgrade)$(grep -c 'upgrade complete' "$sandbox/out")" 01
check "  the built helper is installed" "$(cat "$helper")" built
rm -rf "$root/daemon/target"
check "upgrade with a cargo that fails: exit 1, nothing restarted" "$(tpath="$sandbox/bin:$sandbox/withcargo:$sandbox/toolbox" STUB_ACTIVE=0 oskar upgrade)$(grep -c 'nothing was restarted' "$sandbox/out")" 11
check "no temporary file is left by any of them" "$(command ls -A "$sandbox/tmp" | wc -l)" 0
# doctor's advice for a stale helper holds without cargo too.
printf '#!/bin/sh\necho "hello %s"\n' "$(sed -n 's/^PROTOCOL_VERSION="\(.*\)"$/\1/p' "$root/bin/oskar")" > "$sandbox/bin/socat"; chmod +x "$sandbox/bin/socat"
mkdir -p "$root/daemon/src"; touch -d '+1 hour' "$root/daemon/src/newer.rs"
python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$sandbox/run/d.sock"
sbx OSKAR_DOCTOR_SOCKET="$sandbox/run/d.sock" bash "$root/bin/oskar" doctor >"$sandbox/out" 2>&1
check "doctor on a helper older than its source names the way without cargo" "$(grep 'predates daemon/src' "$sandbox/out" | grep -c 'cargo.*oskar upgrade --prebuilt <tarball>')" 1
rm -rf "$root/daemon/src" "$sandbox/bin/socat"

# ---- nor does setup call a kept helper a complete setup ----
# First install: with nothing to install as the helper, setup does nothing.
reset
check "first setup with no cargo and no tarball: exit 1, nothing activated" "$(STUB_ACTIVE=0 oskar setup)$(grep -c 'nothing was activated' "$sandbox/out")" 11
check "  nothing written, nothing registered" "$(written) $(link_is "$reg")" "untouched none"
# Over an install: everything setup owns succeeds (matching the README
# `install.sh --prebuilt ...` followed by `oskar setup` flow), and warns
# loudly that the existing helper was kept with both ways to update it.
reset; run --prebuilt "$matching" >/dev/null; hsum="$(sum "$helper")"; : > "$sandbox/systemctl.log"
check "setup over an install, no cargo and no tarball: exit 0 with warning" "$(STUB_ACTIVE=0 oskar setup)" 0
check "  it warns the existing helper was kept" "$(grep -c 'existing helper was kept' "$sandbox/out")" 1
check "  naming both ways to update the helper" "$(grep -c 'omarchy pkg add rust.*oskar upgrade --prebuilt <tarball>' "$sandbox/out")" 1
check "  the panel is registered, the plugin and the unit enabled" "$(link_is "$reg") $(grep -c '^omarchy plugin enable' "$sandbox/omarchy.log") $(link_is "$wants")" "$root 1 $unit"
check "  the helper is the one that was there" "$(sum "$helper")" "$hsum"
check "setup with a tarball: exit 0, complete without kept warning" "$(STUB_ACTIVE=0 oskar setup --prebuilt "$matching")$(grep -c 'setup complete' "$sandbox/out")$(grep -c 'existing helper was kept' "$sandbox/out")" 010
check "  it still says how to load the new panel" "$(grep -c -F "$restart_line" "$sandbox/out")" 1
check "setup with a cargo that builds: exit 0, complete" "$(tpath="$sandbox/bin:$sandbox/targetcargo:$sandbox/toolbox" STUB_ACTIVE=0 oskar setup)$(grep -c 'setup complete' "$sandbox/out")$(cat "$helper")" 01fresh
rm -rf "$root/daemon/target"

# ---- the shell's XDG directories may differ from the session's ----
reset; state_home_override="$home/.xdg/state" run --prebuilt "$matching" >/dev/null; : > "$sandbox/systemctl.log"
check "install from a shell with its own XDG_STATE_HOME; Retry from the session without it" "$(oskar start)" 0
check "  starts the unit" "$(calls '^systemctl --user start oskar.service$')" 1
check "  the record is at ~/.local/state/oskar/install-record, not under the shell's XDG_STATE_HOME" "$(wc -l < "$record_file")$([[ -e "$home/.xdg/state/oskar/install-record" ]] && echo there || echo absent)" 3absent
reset; run --prebuilt "$matching" >/dev/null; mkdir -p "$home/.xdg/state/oskar"; mv "$record_file" "$home/.xdg/state/oskar/install-record"
check "a record an earlier version kept under XDG_STATE_HOME still proves the files" "$(state_home_override="$home/.xdg/state" oskar start)" 0
check "  and the next install moves it to ~/.local/state without --force" "$(state_home_override="$home/.xdg/state" run --prebuilt "$matching")" 0
check "  the old record is gone and nothing was moved aside" "$([[ -e "$home/.xdg/state/oskar/install-record" ]] && echo there || echo gone)$(wc -l < "$record_file")$(anyaside)" gone30
reset; mkdir -p "$home/.xdg/state/oskar"; printf 'personal notes\n' > "$home/.xdg/state/oskar/install-record"
check "an unrelated file at XDG_STATE_HOME/oskar/install-record is preserved" "$(state_home_override="$home/.xdg/state" run --prebuilt "$matching")" 0
check "  its contents survive untouched" "$(cat "$home/.xdg/state/oskar/install-record")" "personal notes"
reset; mkdir -p "$home/.xdg/state/oskar"; printf 'file\tnot-a-sha256\t/abs/path\n' > "$home/.xdg/state/oskar/install-record"
check "a malformed file row in XDG_STATE_HOME/oskar/install-record is preserved" "$(state_home_override="$home/.xdg/state" run --prebuilt "$matching")" 0
check "  malformed row survives untouched" "$(cat "$home/.xdg/state/oskar/install-record")" $'file\tnot-a-sha256\t/abs/path'
reset; mkdir -p "$home/.xdg/state/oskar"; printf 'file\t%064d\t/abs/path\textra\n' 0 > "$home/.xdg/state/oskar/install-record"
check "a 4-field row in XDG_STATE_HOME/oskar/install-record is preserved" "$(state_home_override="$home/.xdg/state" run --prebuilt "$matching")" 0
check "  4-field row survives untouched" "$(grep -c 'extra$' "$home/.xdg/state/oskar/install-record")" 1
reset; mkdir -p "$home/.xdg/state/oskar"; printf 'link\t\tdest\t/abs/path\n' > "$home/.xdg/state/oskar/install-record"
check "a double-tab row in XDG_STATE_HOME/oskar/install-record is preserved" "$(state_home_override="$home/.xdg/state" run --prebuilt "$matching")" 0
check "  double-tab row survives untouched" "$(cat "$home/.xdg/state/oskar/install-record")" $'link\t\tdest\t/abs/path'
reset; mkdir -p "$home/.xdg/state/oskar"; printf 'link\tdest\t/abs/path\t\n' > "$home/.xdg/state/oskar/install-record"
check "a trailing-tab row in XDG_STATE_HOME/oskar/install-record is preserved" "$(state_home_override="$home/.xdg/state" run --prebuilt "$matching")" 0
check "  trailing-tab row survives untouched" "$(cat "$home/.xdg/state/oskar/install-record")" $'link\tdest\t/abs/path\t'
reset; mkdir -p "$home/.xdg/state/oskar" "$(dirname "$cli")"; printf 'link\tde\0st\t%s\n' "$cli" > "$home/.xdg/state/oskar/install-record"
ln -sfn dest "$cli"
check "a NUL-containing legacy record never matches ownership" "$(state_home_override="$home/.xdg/state" rec matches "$cli")" 1
rm -f "$cli"
check "a NUL-containing legacy record is preserved untouched on install" "$(state_home_override="$home/.xdg/state" run --prebuilt "$matching")$(tr -d '\0' < "$home/.xdg/state/oskar/install-record" | cmp -s - "$home/.xdg/state/oskar/install-record"; echo $?)" 01
reset; mkdir -p "$home/.xdg/state/oskar"; printf 'secret\n' > "$home/.xdg/state/oskar/install-record"; chmod 000 "$home/.xdg/state/oskar/install-record"
check "an unreadable file at XDG_STATE_HOME/oskar/install-record does not break install" "$(state_home_override="$home/.xdg/state" run --prebuilt "$matching")" 0
chmod 600 "$home/.xdg/state/oskar/install-record"
check "  unreadable file survives untouched" "$(cat "$home/.xdg/state/oskar/install-record")" secret
reset; run --prebuilt "$matching" >/dev/null; foreign_enabled
check "teardown from a shell with its own XDG_CONFIG_HOME" "$(config_home_override="$home/.xdg/config" oskar teardown)" 0
check "  removes the enablement link systemd made under ~/.config" "$(link_is "$wants")" none
check "  and says so" "$(grep -c -F "enablement link removed: $wants" "$sandbox/out")" 1
check "  another program's link there survives" "$(link_is "$theirs_link")" "$home/.local/share/systemd/user/oskar.service"
reset; run --prebuilt "$matching" >/dev/null; xwants="$home/.xdg/config/systemd/user/graphical-session.target.wants/oskar.service"
mkdir -p "$(dirname "$xwants")"; ln -s "$unit" "$xwants"
check "teardown also searches the caller's XDG_CONFIG_HOME" "$(config_home_override="$home/.xdg/config" oskar teardown)" 0
check "  removing OSKar's links in both" "$(link_is "$wants") $(link_is "$xwants")" "none none"

# ---- qt6-declarative >= 6.12.1 gate (QTBUG-149610, decisions §120) ----
reset
check "install.sh (source) with qt6-declarative 6.12.0-1: refused, exit 1" "$(tpath="$sandbox/bin:$sandbox/withcargo:$sandbox/toolbox" STUB_QT_VER=6.12.0-1 run)" 1
check "  names 6.12.1 and says nothing was changed" "$(grep -c '6\.12\.1' "$sandbox/out")$(grep -c 'nothing was changed' "$sandbox/out")" 11
check "  nothing written and cargo/systemd never ran" "$(written)$(calls '.')" untouched0
reset
check "install.sh --prebuilt with qt6-declarative 6.12.0-1: refused, exit 1" "$(STUB_QT_VER=6.12.0-1 run --prebuilt "$matching")" 1
check "  names 6.12.1 and says nothing was changed" "$(grep -c '6\.12\.1' "$sandbox/out")$(grep -c 'nothing was changed' "$sandbox/out")" 11
check "  nothing written and systemd never called" "$(written)$(calls '.')" untouched0
reset
check "install.sh --prebuilt without qt6-declarative installed: refused, exit 1" "$(STUB_QT_VER="" run --prebuilt "$matching")" 1
check "  says nothing was changed and nothing written" "$(grep -c 'nothing was changed' "$sandbox/out")$(written)" 1untouched
reset
check "install.sh --prebuilt without pacman on PATH: refused, exit 1" "$(tpath="$sandbox/nopacman:$sandbox/toolbox" run --prebuilt "$matching")" 1
check "  says nothing was changed and nothing written" "$(grep -c 'nothing was changed' "$sandbox/out")$(written)" 1untouched
reset
check "oskar setup with qt6-declarative 6.12.0-1: refused, exit 1" "$(STUB_QT_VER=6.12.0-1 oskar setup --prebuilt "$matching")" 1
check "  nothing written and nothing registered" "$(written)$(link_is "$reg")" untouchednone

# ---- the fixed record path: only a record is ever rewritten ----
# An unrelated or damaged file there stops the install; it is not dropped.
bad_record() { # <name> <maker>
  record_refusal "$1" "mkdir -p \"\$(dirname \"\$record_file\")\"; $2; command cp \"\$record_file\" \"\$sandbox/record.before\""
  check "  it says which file is no install record" "$(grep -c -F "$record_file is not an OSKar install record" "$sandbox/out")" 1
  check "  write and forget refuse too" "$(rec write "$unit")$(rec forget "$unit")" 11
  check "  the file is byte-identical, and nothing is left beside it" "$(cmp -s "$sandbox/record.before" "$record_file" && echo same)$(command ls -A "$(dirname "$record_file")" | wc -l)" same1
}
good_row="link"$'\t'"dest"$'\t'"/abs/path"
bad_record "path holds personal notes" 'printf "personal notes\n" > "$record_file"'
bad_record "with one foreign line after a good one" 'printf "%s\nmy note\n" "$good_row" > "$record_file"'
bad_record "with a malformed digest" 'printf "file\tnot-a-sha256\t/abs/path\n" > "$record_file"'
bad_record "with a fourth field" 'printf "%s\textra\n" "$good_row" > "$record_file"'
bad_record "with a NUL byte" 'printf "link\tde\0st\t/abs/path\n" > "$record_file"'
if dir_modes_bind; then
record_refusal "that cannot be read" 'mkdir -p "$(dirname "$record_file")"; printf "secret\n" > "$record_file"; chmod 000 "$record_file"'
chmod 600 "$record_file"
check "  the file is unchanged" "$(cat "$record_file")" secret
else skip "a record that cannot be read (file modes do not bind this user)"; fi
reset; run --prebuilt "$matching" >/dev/null; printf 'my note\n' >> "$record_file"
check "a damaged record proves nothing" "$(rec matches "$unit")$(rec lookup "$unit")" 11
check "  uninstall removes nothing and names the record" "$(unrun)$([[ -e "$unit" && -e "$helper" && -L "$cli" ]] && echo kept)$(grep -c -F "$record_file is not an OSKar install record" "$sandbox/out")" 3kept1
reset; mkdir -p "$(dirname "$record_file")"; : > "$record_file"
check "an empty record file: install succeeds and records" "$(run --prebuilt "$matching")$(wc -l < "$record_file")" 03
reset; mkdir -p "$(dirname "$record_file")"; printf '%s' "$good_row" > "$record_file"
check "a valid record without a final newline keeps its line" "$(run --prebuilt "$matching")$(grep -c -x -F "$good_row" "$record_file")$(wc -l < "$record_file")" 014

# ---- oskar help, status and doctor with a tool missing ----
reset
helpfor() { sbx bash "$root/bin/oskar" help | sed -n "/^  $1 /,/^  $2 /p" | sed '$d' | tr -s ' \n' ' '; }
check "help: setup warns and exits 0 over a kept helper" "$(helpfor setup upgrade | grep -c 'Warns and exits 0 when')$(helpfor setup upgrade | grep -c 'xits 1')" 10
check "help: upgrade exits 1 over one" "$(helpfor upgrade status | grep -c 'Exits 1 when a source install')" 1
python3 -I -c 'import os, socket, sys; os.makedirs(os.path.dirname(sys.argv[1])); socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$sandbox/run/oskar/control.sock"
check "status without socat: exit 0, socat named, no mismatch" "$(oskar status)$(grep -c 'protocol:.*socat is not installed' "$sandbox/out")$(grep -c 'MISMATCH' "$sandbox/out")" 010
mkdir -p "$sandbox/nohyprctl"
for t in "$sandbox"/bin/*; do
  [[ "$(basename "$t")" == hyprctl ]] || ln -s "$t" "$sandbox/nohyprctl/$(basename "$t")"
done
check "doctor without hyprctl: runs to its verdict, exit 1" "$(tpath="$sandbox/nohyprctl:$sandbox/toolbox" oskar doctor)$(grep -c 'oskar: doctor: .*uncheckable' "$sandbox/out")" 11
check "  the share is unknown because hyprctl is missing, nothing unbound" "$(grep -c '^unknown keymap share.*hyprctl is not available' "$sandbox/out")$(grep -c 'unbound variable' "$sandbox/out")" 10

# ---- uninstall.sh reads ExecStart as systemd does ----
for assign in 'ExecStart = ' 'ExecStart	=	' '  ExecStart ='; do
  reset; run --prebuilt "$matching" >/dev/null; printf '[Service]\n%s%%h/.local/libexec/oskar-daemon --mine\n' "$assign" > "$unit"
  check "uninstall, an edited unit with '${assign//$'\t'/<tab>}' our helper: exit 0" "$(unrun)" 0
  check "  the unit and the helper it runs stay" "$(grep -c -- --mine "$unit")$([[ -e "$helper" ]] && echo left || echo gone)" 1left
done
# Systemd backslash line continuations (with or without a comment line between).
reset; run --prebuilt "$matching" >/dev/null
printf '[Service]\nExecStart = \\\n# comment inside continuation\n  %%h/.local/libexec/oskar-daemon --cont\n' > "$unit"
check "uninstall, ExecStart split across lines with backslash: exit 0" "$(unrun)" 0
check "  the continued unit and the helper it runs stay" "$(grep -c -- --cont "$unit")$([[ -e "$helper" ]] && echo left || echo gone)" 1left
# One that runs another program: neither it nor its program is touched, and
# it holds our helper back no more than 'ExecStart=/other/helper' does.
reset; run --prebuilt "$matching" >/dev/null; mkdir -p "$home/other"; printf 'theirs\n' > "$home/other/helper"
printf '[Service]\nExecStart = \\\n  %s\n' "$home/other/helper" > "$unit"; before="$(what "$unit") $(what "$home/other/helper")"
check "uninstall, an edited unit with continued 'ExecStart = /other/helper': exit 0" "$(unrun)" 0
check "  the unit and its helper are untouched" "$(what "$unit") $(what "$home/other/helper")" "$before"
check "  ours, which nothing runs, goes" "$([[ -e "$helper" ]] && echo left || echo gone)" gone

# ---- clipboard READ_SCRIPT / COUNT_SCRIPT fail-closed under real bash ----
cb_out=$(python3 - "$repo_root/ClipboardPaste.js" <<'PY'
import pathlib, re, subprocess, tempfile, sys

src = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
# Evaluate the two script constants with node/qml-free parsing via python:
# extract READ_SECRET_EXIT, READ_UNLISTED_EXIT, READ_NUL_EXIT, SNAPSHOT_CAP,
# TYPES_CHECK, READ_SCRIPT, COUNT_SCRIPT by running qt6 qml!
qml = f"""import QtQml
import "{pathlib.Path(sys.argv[1]).resolve()}" as CP
QtObject {{
    Component.onCompleted: {{
        console.log("READ_SCRIPT=" + JSON.stringify(CP.READ_SCRIPT))
        console.log("COUNT_SCRIPT=" + JSON.stringify(CP.COUNT_SCRIPT))
        Qt.quit()
    }}
}}
"""
with tempfile.TemporaryDirectory() as td:
    tdp = pathlib.Path(td)
    (tdp / "dump.qml").write_text(qml)
    r = subprocess.run(["/usr/lib/qt6/bin/qml", str(tdp / "dump.qml")],
                       env={"QT_QPA_PLATFORM": "offscreen",
                            "QT_ASSUME_STDERR_HAS_CONSOLE": "1",
                            "PATH": "/usr/bin:/bin"},
                       text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=15)
    import json
    vals = {}
    for line in r.stdout.splitlines():
        for k in ("READ_SCRIPT", "COUNT_SCRIPT"):
            if f"{k}=" in line:
                vals[k] = json.loads(line.split(f"{k}=", 1)[1])
    if len(vals) != 2:
        sys.exit(f"failed to dump scripts: {r.stdout}")
    fake = tdp / "wl-paste"
    fake.write_text("""#!/usr/bin/env bash
if [[ "$1" == "--list-types" ]]; then
  case "${FAKE_LIST:-ok}" in
    fail) exit 1 ;;
    secret-big)
      printf 'x-kde-passwordManagerHint\\n'
      for i in $(seq 1 8000); do printf 'application/x-pad-%05d\\n' "$i"; done
      exit 0 ;;
    ok) printf 'text/plain;charset=utf-8\\n'; exit 0 ;;
  esac
fi
case "${FAKE_BODY:-plain}" in
  secret) printf 'TOP-SECRET' ;;
  nul-short) printf 'a\\0b' ;;
  nul-at-cap)
    python3 -c 'import sys; sys.stdout.buffer.write(b"a"*65536 + b"\\x00" + b"tail")' ;;
  exact-cap)
    python3 -c 'import sys; sys.stdout.buffer.write(b"a"*65536)' ;;
  over-cap)
    python3 -c 'import sys; sys.stdout.buffer.write(b"a"*65537)' ;;
esac
""")
    fake.chmod(0o755)
    env_base = {"PATH": f"{td}:/usr/bin:/bin"}

    def run_s(script, extra, pipefail=False):
        cmd = ["bash", "-c", ("set -o pipefail; " if pipefail else "") + script]
        return subprocess.run(cmd, env={**env_base, **extra},
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)

    res = []
    # 1. Large MIME list + secret under pipefail -> MUST exit 3 with empty stdout!
    for name in ("READ_SCRIPT", "COUNT_SCRIPT"):
        p = run_s(vals[name], {"FAKE_LIST": "secret-big", "FAKE_BODY": "secret"}, pipefail=True)
        res.append(f"{name}:pipefail-secret={p.returncode}:{len(p.stdout)}")
        p2 = run_s(vals[name], {"FAKE_LIST": "fail", "FAKE_BODY": "secret"}, pipefail=True)
        res.append(f"{name}:fail-list={p2.returncode}:{len(p2.stdout)}")
        p_nul = run_s(vals[name], {"FAKE_LIST": "ok", "FAKE_BODY": "nul-short"})
        res.append(f"{name}:nul-short={p_nul.returncode}:{len(p_nul.stdout)}")
        p_nul2 = run_s(vals[name], {"FAKE_LIST": "ok", "FAKE_BODY": "nul-at-cap"})
        res.append(f"{name}:nul-at-cap={p_nul2.returncode}:{len(p_nul2.stdout)}")
    # 2. Exact 65536 bytes -> exit 0, 65536 bytes; 65537 -> exit 0, 65537 bytes.
    p4 = run_s(vals["READ_SCRIPT"], {"FAKE_LIST": "ok", "FAKE_BODY": "exact-cap"})
    res.append(f"READ_SCRIPT:exact-cap={p4.returncode}:{len(p4.stdout)}")
    p5 = run_s(vals["READ_SCRIPT"], {"FAKE_LIST": "ok", "FAKE_BODY": "over-cap"})
    res.append(f"READ_SCRIPT:over-cap={p5.returncode}:{len(p5.stdout)}")
    print(" ".join(res))
PY
)
check "clipboard scripts fail closed under pipefail, bad listing, and NUL" "$cb_out" \
  "READ_SCRIPT:pipefail-secret=3:0 READ_SCRIPT:fail-list=4:0 READ_SCRIPT:nul-short=5:0 READ_SCRIPT:nul-at-cap=5:0 COUNT_SCRIPT:pipefail-secret=3:0 COUNT_SCRIPT:fail-list=4:0 COUNT_SCRIPT:nul-short=5:0 COUNT_SCRIPT:nul-at-cap=5:0 READ_SCRIPT:exact-cap=0:65536 READ_SCRIPT:over-cap=0:65537"

# ---- a deleted ~/.local/bin/oskar does not block uninstall.sh ----
left() { local p; for p in "$unit" "$helper" "$record_file"; do if [[ -e "$p" ]]; then printf 1; else printf 0; fi; done; }
force_unrun() { sbx bash "${1:-$root}/uninstall.sh" --force >"$sandbox/out" 2>&1; echo $?; }
for how in unrun force_unrun; do
  reset; run --prebuilt "$matching" >/dev/null; rm -f "$cli"
  check "$how with the command deleted: exit 0" "$($how)" 0
  check "  unit, helper and record are gone" "$(left)" 000
  check "  so is the enablement link, and nothing was moved aside" "$(link_is "$wants")$(find "$home" -name '*.uninstalled-*' | wc -l)" none0
  check "  a second run has nothing to do" "$($how)$(grep -c 'already absent' "$sandbox/out")" 01
done
reset; run --prebuilt "$matching" >/dev/null; rm -f "$cli"; printf '# my tweak\n' >> "$unit"
check "command deleted, edited unit that runs the helper: both stay" "$(unrun)$(left)" 0111
check "  the record still names this checkout" "$(sbx bash "$root/bin/oskar" record lookup "$cli")" "$(printf 'link\t%s' "$root/bin/oskar")"
check "  --force then finishes, the unit moved aside" "$(force_unrun)$(left)$(grep -l '# my tweak' "$unit".uninstalled-* | wc -l)" 00001
reset; run --prebuilt "$matching" >/dev/null; rm -f "$cli" "$record_file"
check "command deleted, no record: nothing proven, exit 3" "$(unrun)$(left)" 3110
check "  --force moves both aside" "$(force_unrun)$(left)$(find "$home" -name '*.uninstalled-*' | wc -l)" 00002
# Another checkout installed last: its install stays, --force or not, while
# that checkout exists.
other="$sandbox/other2"; mkdir -p "$other"
command cp -r "$root/bin" "$root/systemd" "$root/install.sh" "$root/uninstall.sh" "$root/manifest.json" "$root/prebuilt.sha256" "$other/"
reset; installer="$other/install.sh" run --prebuilt "$matching" >/dev/null; rm -f "$cli"
check "command deleted, the record names another checkout: left alone" "$(unrun)$(left)$(force_unrun)$(left)" 01110111
check "  it names that checkout" "$(grep -c -F "belong to another install ($other/bin/oskar)" "$sandbox/out")" 1
check "  which can uninstall it" "$(force_unrun "$other")$(left)" 0000
reset; installer="$other/install.sh" run --prebuilt "$matching" >/dev/null; rm -f "$cli"; rec forget "$cli" >/dev/null
mkdir -p "$(dirname "$reg")"; ln -s "$other" "$reg"
check "command deleted and unrecorded, another checkout registered: left alone" "$(unrun)$(left)" 0111
reset; installer="$other/install.sh" run --prebuilt "$matching" >/dev/null; rm -f "$cli"; mv "$other" "$other.gone"
check "command deleted, the checkout it named gone: removed" "$(unrun)$(left)" 0000

# ---- make build and make stage: the host's helper, from where it was built ----
if command -v make >/dev/null 2>&1; then
  ln -s "$(command -v make)" "$sandbox/toolbox/make"
  # A stale helper waits where cargo puts one when it is given no target.
  mk="$sandbox/mk"; mkdir -p "$mk/daemon/target/release" "$mk/third_party"
  command cp "$repo_root"/*.qml "$repo_root"/*.js "$repo_root/Makefile" "$repo_root/LICENSE" "$repo_root/manifest.json" "$mk/"
  command cp -r "$repo_root/assets" "$repo_root/systemd" "$repo_root/bin" "$mk/"
  command cp -r "$repo_root/third_party/emoji" "$mk/third_party/"
  built="$mk/daemon/target/x86_64-unknown-linux-gnu/release/oskar-daemon"
  mkrun() { # <cargo directory> <make argument or VAR=value>...
    local cargo="$1"; shift
    tpath="$sandbox/bin:$cargo:$sandbox/toolbox" sbx "$@" >"$sandbox/out" 2>&1; echo $?
  }
  n=0
  for ambient in plain CARGO_TARGET_DIR CARGO_BUILD_TARGET config; do
    reset; n=$((n + 1)); dest="$sandbox/dest$n"; vars=()
    case "$ambient" in
      CARGO_TARGET_DIR) vars=("CARGO_TARGET_DIR=$sandbox/redirected") ;;
      CARGO_BUILD_TARGET) vars=(CARGO_BUILD_TARGET=aarch64-unknown-linux-gnu) ;;
      config) mkdir -p "$home/.cargo"; printf '[build]\ntarget = "aarch64-unknown-linux-gnu"\n' > "$home/.cargo/config.toml" ;;
    esac
    rm -f "$built"; printf stale > "$mk/daemon/target/release/oskar-daemon"
    check "make build, cargo redirected by $ambient: exit 0, built for the host in daemon/target" "$(mkrun "$sandbox/targetcargo" ${vars[@]+"${vars[@]}"} make -C "$mk" build)$(cat "$built" 2>/dev/null)" 0fresh
    rm -f "$built"
    check "  make stage stages that one, not a stale one" "$(mkrun "$sandbox/targetcargo" ${vars[@]+"${vars[@]}"} make -C "$mk" stage DESTDIR="$dest")$(cat "$dest/usr/lib/oskar/oskar-daemon" 2>/dev/null)" 0fresh
    check "  with the packaged unit and the panel" "$(grep -c -x 'ExecStart=/usr/lib/oskar/oskar-daemon' "$dest/usr/lib/systemd/user/oskar.service" 2>/dev/null)$([[ -f "$dest/usr/share/oskar/plugin/Panel.qml" ]] && echo there)" 1there
  done
  check "  and nothing was built in the redirected directory" "$([[ -e "$sandbox/redirected" ]] && echo there || echo none)" none
  reset
  check "make stage without rustc: fails" "$(mkrun "$sandbox/norustc" make -C "$mk" stage DESTDIR="$sandbox/destno")" 2
  check "  names rustc, and stages nothing" "$(grep -c 'rustc did not report the host target' "$sandbox/out")$([[ -e "$sandbox/destno" ]] && echo staged || echo none)" 1none
else skip "make build and make stage (no make)"; fi

# ---- tools/check-release.sh: all four assets by digest, three exit codes ----
# A release of its own: a repository with a pushed tag, a makepkg, a curl
# and a gh that serve files from the sandbox. Nothing is asked of GitHub.
if command -v git >/dev/null 2>&1; then
  rel="$sandbox/rel"; relbin="$sandbox/relbin"; mkdir -p "$rel/tools" "$relbin"
  command cp "$repo_root/tools/check-release.sh" "$repo_root/tools/make-aur-recipe.sh" "$rel/tools/"
  relname="oskar-daemon-9.9.9-$(uname -m).tar.gz"; relsum=$(printf 'helper' | sha256sum | cut -c1-64)
  printf "pkgname=oskar\npkgver=9.9.9\nsha256sums=('SKIP')\n" > "$rel/PKGBUILD"
  printf '{ "version": "9.9.9" }\n' > "$rel/manifest.json"; printf 'srcinfo\n' > "$rel/.SRCINFO"
  printf 'post_install() { :; }\n' > "$rel/oskar.install"; printf '%s  %s\n' "$relsum" "$relname" > "$rel/prebuilt.sha256"
  printf 'the tag tarball' > "$sandbox/rel.archive"; archsum=$(sum "$sandbox/rel.archive")
  printf '#!/bin/sh\ncat .SRCINFO\n' > "$relbin/makepkg"
  printf '#!/bin/sh\n[ "$REL_CURL" = ok ] || exit 6\nfor a; do last="$a"; done\ncat "%s" > "$last"\n' "$sandbox/rel.archive" > "$relbin/curl"
  cat > "$relbin/gh" <<STUB
#!/bin/sh
case "\$REL_GH" in
  ok) ;;
  none) echo "release not found" >&2; exit 1 ;;
  noassets)
    case "\$*" in
      *"--json body"*) cat "$sandbox/rel.body"; exit 0 ;;
      *) echo "error connecting to api.github.com" >&2; exit 1 ;;
    esac ;;
  *) echo "error connecting to api.github.com" >&2; exit 1 ;;
esac
case "\$*" in *"--json body"*) cat "$sandbox/rel.body" ;; *) cat "$sandbox/rel.assets" ;; esac
STUB
  chmod +x "$relbin"/*
  relenv() { env -i HOME="$sandbox" TMPDIR="$sandbox/tmp" PATH="$relbin:$PATH" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null REL_GH="${REL_GH:-ok}" REL_CURL="${REL_CURL:-ok}" "$@"; }
  relgit() { relenv git -C "$rel" -c user.name=t -c user.email=t@example.invalid "$@" >/dev/null 2>&1; }
  relgit init -q; relgit add -A; relgit commit -q -m r; relgit tag v9.9.9
  relgit init -q --bare "$sandbox/rel.git"; relgit remote add origin "$sandbox/rel.git"; relgit push -q origin v9.9.9
  relenv bash "$rel/tools/make-aur-recipe.sh" "$sandbox/rel.PKGBUILD"
  release() { # a good release's notes and assets
    printf 'tarball %s\nhelper %s\n' "$archsum" "$relsum" > "$sandbox/rel.body"
    printf '%s sha256:%s\n' "$relname" "$relsum" "$relname.sha256" "$(sum "$rel/prebuilt.sha256")" \
      PKGBUILD "$(sum "$sandbox/rel.PKGBUILD")" oskar.install "$(sum "$rel/oskar.install")" > "$sandbox/rel.assets"
  }
  relcheck() { relenv bash "$rel/tools/check-release.sh" >"$sandbox/out" 2>&1; echo "$? $(tail -n 1 "$sandbox/out" | grep -o -w 'PASS\|FAIL\|INCOMPLETE')"; }
  release; check "check-release on a good release" "$(relcheck)" "0 PASS"
  check "  each of the four assets was compared" "$(grep -c '^ok: the asset ' "$sandbox/out")" 4
  zeros=$(printf '0%.0s' $(seq 64))
  for name in "$relname" "$relname.sha256" PKGBUILD oskar.install; do
    for bad in "sha256:$zeros" "" "sha256:abc"; do
      release; awk -v n="$name" -v d="$bad" '$1 == n { $2 = d } { print }' "$sandbox/rel.assets" > "$sandbox/rel.new"; mv "$sandbox/rel.new" "$sandbox/rel.assets"
      check "  ${name#oskar-daemon-9.9.9-} with the digest '${bad:0:12}'" "$(relcheck)" "1 FAIL"
    done
    release; awk -v n="$name" '$1 != n' "$sandbox/rel.assets" > "$sandbox/rel.new"; mv "$sandbox/rel.new" "$sandbox/rel.assets"
    check "  ${name#oskar-daemon-9.9.9-} missing" "$(relcheck)" "1 FAIL"
  done
  # The asset is the recipe with the real checksum, not the tag's SKIP.
  release; awk -v d="sha256:$(sum "$rel/PKGBUILD")" '$1 == "PKGBUILD" { $2 = d } { print }' "$sandbox/rel.assets" > "$sandbox/rel.new"; mv "$sandbox/rel.new" "$sandbox/rel.assets"
  check "  the in-tree PKGBUILD (SKIP) uploaded as the asset" "$(relcheck)" "1 FAIL"
  release
  check "  no such release" "$(REL_GH=none relcheck)" "1 FAIL"
  # A bad working-tree prebuilt.sha256 cannot fool the gate against the tag.
  fake_sum=$(printf 'f%.0s' $(seq 64))
  printf '%s  %s\n' "$fake_sum" "$relname" > "$rel/prebuilt.sha256"
  printf 'tarball %s\nhelper %s\n' "$archsum" "$fake_sum" > "$sandbox/rel.body"
  printf '%s sha256:%s\n' "$relname" "$fake_sum" "$relname.sha256" "$(sum "$rel/prebuilt.sha256")" \
    PKGBUILD "$(sum "$sandbox/rel.PKGBUILD")" oskar.install "$(sum "$rel/oskar.install")" > "$sandbox/rel.assets"
  check "  working-tree prebuilt.sha256 drifting from the tag fails" "$(relcheck)" "1 FAIL"
  printf '%s  %s\n' "$relsum" "$relname" > "$rel/prebuilt.sha256"
  # Bad release notes still fail even if the assets endpoint is unreachable.
  release; printf 'tarball wrong\nhelper %s\n' "$relsum" > "$sandbox/rel.body"
  check "  bad release notes with assets endpoint offline still fails" "$(REL_GH=noassets relcheck)" "1 FAIL"
  release
  check "check-release with gh offline" "$(REL_GH=offline relcheck)" "2 INCOMPLETE"
  check "  with the tarball out of reach" "$(REL_CURL=offline relcheck)" "2 INCOMPLETE"
  relgit remote set-url origin "$sandbox/gone.git"
  check "  with origin out of reach" "$(relcheck)" "2 INCOMPLETE"
  check "  with everything offline" "$(REL_GH=offline REL_CURL=offline relcheck)" "2 INCOMPLETE"
  printf '{ "version": "9.9.8" }\n' > "$rel/manifest.json"
  check "  a mismatch outranks what was not verified" "$(REL_GH=offline REL_CURL=offline relcheck)" "1 FAIL"
  printf '{ "version": "9.9.9" }\n' > "$rel/manifest.json"
  relgit remote set-url origin "$sandbox/rel.git"; relgit push -q origin :refs/tags/v9.9.9
  check "  a tag that was never pushed" "$(relcheck)" "1 FAIL"
  check "  no temporary file is left" "$(command ls -A "$sandbox/tmp" | wc -l)" 0
else skip "tools/check-release.sh (no git)"; fi

check "the whole run never asked systemctl to disable anything (it acts by name)" "$(grep -c 'disable' "$sandbox/systemctl.all.log")" 0

echo "install-check: $passed passed, $failed failed$( ((skipped)) && echo ", $skipped skipped")"
((failed == 0))
