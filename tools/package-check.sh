#!/usr/bin/env bash
# The packaging file-set gate, INDEPENDENT of the QML type check: living
# behind the type check's early exit-0 for missing Quickshell types would
# let a CI container without Quickshell skip both gates. This script
# needs only find, awk, grep, python3 and the Makefile, and always runs.
#
# Every runtime module the tree ships must be on the package's list. A
# module missing from PLUGIN_RUNTIME means a make-installed panel cannot
# LOAD at all — the suites stay green because they import the tree, not
# the package, so only a real package build catches it. Here the file
# set is the gate: a new root module fails the check until it is
# declared shippable.
#
# The enumeration is the FILESYSTEM, not `git ls-files`: a release archive
# carries no .git, so a git enumeration would come back empty and the gate
# would bless whatever it was handed. An empty enumeration is a
# failure, never a pass.
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

mapfile -t files < <(find "$root" -maxdepth 1 -type f \( -name '*.qml' -o -name '*.js' \) | sort)
if (( ${#files[@]} == 0 )); then
  echo "Packaging check failed — no QML/JS files found at the tree root; is this a tree at all?" >&2
  exit 1
fi

# The list itself, not the Makefile's text: the PLUGIN_RUNTIME assignment
# and its backslash continuations, comments stripped, one name per line.
# A name that only appears in a comment or another rule is not shipped.
mapfile -t runtime < <(awk '
  !listing && /^PLUGIN_RUNTIME[[:space:]]*:?=/ { listing = 1; sub(/^[^=]*=/, "") }
  listing {
    more = /\\[[:space:]]*$/
    sub(/#.*/, "")
    sub(/\\[[:space:]]*$/, "")
    n = split($0, words, /[[:space:]]+/)
    for (i = 1; i <= n; i++) if (words[i] != "") print words[i]
    if (!more) exit
  }' "$root/Makefile")
if (( ${#runtime[@]} == 0 )); then
  echo "Packaging check failed — no PLUGIN_RUNTIME list found in the Makefile" >&2
  exit 1
fi

missing=""
for path in "${files[@]}"; do
  file="${path#"$root"/}"
  # Test/tool-only files are not runtime; qml-check.sh guards itself.
  case "$file" in
    tests/*|tools/*) continue ;;
  esac
  if ! printf '%s\n' "${runtime[@]}" | grep -qxF -- "$(basename "$file")"; then
    missing+="$file"$'\n'
  fi
done

if [[ -n "$missing" ]]; then
  echo "Packaging check failed — runtime files absent from the Makefile's PLUGIN_RUNTIME:" >&2
  printf '%s' "$missing" >&2
  exit 1
fi

echo "qml check: every runtime module is on the package list"

# The VM canary sweeps the logs for warnings that name these same files. Its
# matcher reads the list from the Makefile too; here, without a lab, it must
# agree with the list above, catch a warning from every module on it, and
# leave other programs' files alone.
mapfile -t modules < <(printf '%s\n' "${runtime[@]}" | grep -E '\.(qml|js)$')
python3 -I -B - "$root/tools/integration" "${modules[@]}" <<'PY' || exit 1
import sys

sys.path.insert(0, sys.argv[1])
modules = sys.argv[2:]
import panel_canary as canary  # noqa: E402

bad = []


def caught(line):
    """Whether the canary takes the line as ours; its two filters agree."""
    swept = bool(canary.sweep([line])["ours"])
    if swept != any(canary.our_warnings([line])):
        bad.append(f"sweep and our_warnings disagree on: {line}")
    return swept


# The leg's tree, the packaged payload, and the registration's link.
OURS = "file:///home/u/oskar"
TREES = (OURS, "file:///usr/share/oskar/plugin",
         "file:///home/u/.config/omarchy/plugins/io.github.vladkarok.oskar")
for name in modules:
    for tree in TREES:
        for line in (f"  WARN scene: {tree}/{name}[12:3]: TypeError: x",
                     f"  WARN: {tree}/{name}:12:3: ReferenceError: x"):
            if not caught(line):
                bad.append(f"a warning from {name} is missed: {line}")

for line in (
        # Another program's file, even one that shares a payload name.
        "  WARN scene: file:///usr/share/omarchy/shell/Commons/Theme.qml[1:1]: x",
        "  WARN scene: file:///usr/share/omarchy/shell/Ui/Panel.qml[1:1]: x",
        "  WARN scene: file:///usr/lib/qt6/qml/QtQuick/Controls/Button.qml[1:1]: x",
        # Our tree, but no payload module: a name that only contains one.
        f"  WARN scene: {OURS}/tests/VirtualKeyboard.qml[1:1]: x",
        f"  WARN scene: {OURS}/shell.qml[1:1]: x",
        f"  WARN: {OURS}/Config.json: x",
        f"  WARN: {OURS}/PanelXqml: x"):
    if caught(line):
        bad.append(f"an unrelated line is taken for ours: {line}")

# The list's own syntax: continuations, comments, neighbours, and a file
# that is not QML or JS.
listed = canary.payload_modules(
    "OTHER := No.qml\n"
    "PLUGIN_RUNTIME := A.qml B.js \\\n"
    "\tC.qml \\  \n"
    "\tD.js manifest.json # Never.qml\n"
    "AFTER := Nor.qml\n")
if listed != ["A.qml", "B.js", "C.qml", "D.js"]:
    bad.append(f"a continued list parses as {listed}")
try:
    canary.payload_modules("OTHER := No.qml\n")
    bad.append("a Makefile without the list is accepted")
except canary.Failure:
    pass
if canary.PAYLOAD != modules:
    bad.append("the canary's list differs from PLUGIN_RUNTIME: "
               f"{sorted(set(canary.PAYLOAD) ^ set(modules))}")

if bad:
    print("Packaging check failed — the canary's warning matcher:",
          file=sys.stderr)
    for problem in bad:
        print("  " + problem, file=sys.stderr)
    sys.exit(1)
print(f"canary matcher: all {len(modules)} payload modules matched, "
      "unrelated files ignored")
PY
