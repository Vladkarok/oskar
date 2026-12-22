#!/usr/bin/env bash
# Static check for the QML the suites cannot see.
#
# Every offscreen pure suite drives the JavaScript modules, and the Quick
# suites load components only against stubs; nothing on the host loads
# `Panel.qml` in real composition, so a handler outliving the property it
# watches (QML refuses a handler for a property that does not exist,
# and the panel would not load at all) can ship with every offscreen
# check green.
#
# `qmllint` resolves Quickshell's own types (it ships .qmltypes) and says
# exactly that:
#
#   no matching signal found for handler "onPairPositionsChanged"
#
# Verified against the real defect, reintroduced in place: caught at the line.
#
# ONE message, not a category. `qmllint`'s categories are not usable as gates
# here yet:
#
#   * `unqualified` — 851 hits across the tree, almost all of them the
#     ordinary QML idiom of reaching an outer id. Gating it is a refactor,
#     not a check.
#   * `missing-property` — Quickshell types `Socket` as a bare QObject in its
#     qmltypes, so `.write`, `.flush` and `.connected` all "do not exist".
#   * `inheritance-cycle` / `unresolved-type` — `BarWidget.qml` has a root
#     named after its own file and qmllint reads that as self-inheritance.
#   * `uncreatable-type` — `PanelWindow` is creatable in a Quickshell process
#     and nowhere else, which is where it is created.
#
# Widening this is worth doing when one of those is cleaned up. Adding a
# message to FATAL is cheap; making a noisy category fatal would only teach
# everyone to ignore the output.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# Every Qt text item must keep the §119 bounded-paste guards
# (StandardKey.Paste routed to the paste chip, middle-click swallowed, no
# QtQuick.Controls TextField with an enabled right-click ContextMenu Paste)
# and the §120 fail-closed runtime Qt >= 6.12.1 readOnly guard.
for f in SettingsColorRow.qml SettingsColorEditor.qml EmojiPage.qml; do
  declared=$(grep -cE '^\s*(TextInput|TextField) \{' "$root/$f" || true)
  paste_guard=$(grep -cF 'StandardKey.Paste' "$root/$f" || true)
  middle_guard=$(grep -cF 'Qt.MiddleButton' "$root/$f" || true)
  readonly_guard=$(grep -cE '^\s*readOnly:\s*!\(surfaces && surfaces\.qtClipboardSafe\)\s*$' "$root/$f" || true)
  textfields=$(grep -cE '^\s*TextField \{' "$root/$f" || true)
  menu_null=$(grep -cE '^\s*ContextMenu\.menu:\s*null\s*$' "$root/$f" || true)
  if (( declared == 0 || declared != paste_guard || declared != middle_guard )); then
    echo "qml check failed — $f declares $declared Qt text item(s) but has $paste_guard paste and $middle_guard middle-click guards (decisions §119)" >&2
    exit 1
  fi
  if (( declared != readonly_guard )); then
    echo "qml check failed — $f declares $declared Qt text item(s) but has $readonly_guard runtime readOnly guards (decisions §120)" >&2
    exit 1
  fi
  if (( textfields > menu_null )); then
    echo "qml check failed — $f declares $textfields TextField(s) without 'ContextMenu.menu: null' (decisions §119)" >&2
    exit 1
  fi
done

# The emoji page is built while the panel loads asynchronously, before the
# §120 probe resolves: every TextInput/TextField in it must be nested, by
# brace structure (strings and comments skipped), inside a `Loader { ... }`'s
# `sourceComponent: Component { ... }` whose own complete `active:` binding
# gates on `qtClipboardSafe`, so affected Qt never constructs one
# (QTBUG-149610 subscribes it to the clipboard before the readOnly binding
# lands). Verified: deleting the gate, moving it to an unrelated Loader,
# appending `|| true` on a continuation line, and placing an eager TextInput
# directly inside the Loader outside `sourceComponent` all fail here.
python3 - "$root/EmojiPage.qml" <<'EMOJI_GATE'
import re, sys
path = sys.argv[1]
src = open(path, encoding="utf-8").read()
# Complete `active:` expression must be a plain conjunction ending in
# `.qtClipboardSafe`, optionally wrapped in `!!( ... )`: no negation, no `||`,
# nothing after it (including continuation lines).
GATE = re.compile(r"^(?:!!\(\s*)?(?:[A-Za-z_][\w.]*\s*&&\s*)*[A-Za-z_][\w.]*\.qtClipboardSafe\s*\)?$")
IDENT = re.compile(r"[A-Za-z_][\w.]*")
CONT_PREFIX = ("||", "&&", "??", "|", "&", "^", "?", ":", "+", "-", "*", "/", "%", "==", "!=", "<", ">", ".", ")", "]")
CONT_SUFFIX = ("||", "&&", "??", "|", "&", "^", "?", ":", "+", "-", "*", "/", "%", "==", "!=", "<", ">", ".", "(", "[", ",", "!")

def skip_ws_and_comments(s, pos, stop_nl=False):
    n = len(s)
    while pos < n:
        c = s[pos]
        if c == "\n":
            if stop_nl:
                break
            pos += 1
        elif c in " \t\r":
            pos += 1
        elif s.startswith("//", pos):
            j = s.find("\n", pos)
            pos = n if j < 0 else j
        elif s.startswith("/*", pos):
            j = s.find("*/", pos + 2)
            if j < 0:
                sys.exit(f"qml check failed — {path}: unterminated comment")
            pos = j + 2
        else:
            break
    return pos

def read_binding_expr(s, pos):
    """Read a complete QML binding expression starting after `:` (spanning continuation lines)."""
    n = len(s)
    parts = []
    paren = 0
    bracket = 0
    while pos < n:
        c = s[pos]
        if c == "\n":
            joined = "".join(parts).strip()
            nxt = skip_ws_and_comments(s, pos + 1, stop_nl=False)
            rest = s[nxt:]
            continues = (
                paren > 0 or bracket > 0
                or any(joined.endswith(op) for op in CONT_SUFFIX)
                or any(rest.startswith(op) for op in CONT_PREFIX)
            )
            if not continues:
                break
            parts.append(" ")
            pos += 1
            continue
        if s.startswith("//", pos):
            j = s.find("\n", pos)
            pos = n if j < 0 else j
            continue
        if s.startswith("/*", pos):
            j = s.find("*/", pos + 2)
            if j < 0:
                sys.exit(f"qml check failed — {path}: unterminated comment")
            pos = j + 2
            continue
        if c in "\"'`":
            j = pos + 1
            while j < n and s[j] != c:
                j += 2 if s[j] == "\\" else 1
            if j >= n:
                sys.exit(f"qml check failed — {path}: unterminated string")
            parts.append(s[pos:j + 1])
            pos = j + 1
            continue
        if paren == 0 and bracket == 0 and c in ";{}":
            break
        if c == "(":
            paren += 1
        elif c == ")":
            paren = max(0, paren - 1)
        elif c == "[":
            bracket += 1
        elif c == "]":
            bracket = max(0, bracket - 1)
        parts.append(c)
        pos += 1
    expr = re.sub(r"\s+", " ", "".join(parts)).strip()
    return expr, pos

stack, inputs = [], []
last_ident, last_ident_end = None, -1
pending_prop = None
i, n, line = 0, len(src), 1
while i < n:
    c = src[i]
    if c == "\n":
        line += 1
        i += 1
        continue
    if src.startswith("//", i):
        j = src.find("\n", i)
        i = n if j < 0 else j
        continue
    if src.startswith("/*", i):
        j = src.find("*/", i + 2)
        if j < 0:
            sys.exit(f"qml check failed — {path}: unterminated comment")
        line += src.count("\n", i, j)
        i = j + 2
        continue
    if c in "\"'`":
        j = i + 1
        while j < n and src[j] != c:
            j += 2 if src[j] == "\\" else 1
        if j >= n:
            sys.exit(f"qml check failed — {path}:{line}: unterminated string")
        line += src.count("\n", i, j)
        i = j + 1
        last_ident = None
        pending_prop = None
        continue
    if c.isalpha() or c == "_":
        m = IDENT.match(src, i)
        word, i = m.group(0), m.end()
        k = i
        while k < n and src[k] in " \t":
            k += 1
        top = stack[-1] if stack else None
        if k < n and src[k] == ":":
            pending_prop = word
            # Only the Loader's own `active:` binding counts, not one in a nested object.
            if word == "active" and top and top["type"] == "Loader":
                expr, end_pos = read_binding_expr(src, k + 1)
                top["gated"] = bool(GATE.match(expr))
                line += src.count("\n", i, end_pos)
                i = end_pos
                last_ident = None
                pending_prop = None
                continue
        last_ident, last_ident_end = word, i
        continue
    if c == "{":
        kind = last_ident
        top = stack[-1] if stack else None
        owner_loader = top if (kind == "Component" and top and top["type"] == "Loader" and pending_prop == "sourceComponent") else None
        if kind in ("TextInput", "TextField"):
            inputs.append((line, [f["owner_loader"] for f in stack if f["owner_loader"] is not None]))
        stack.append({"type": kind, "gated": False, "owner_loader": owner_loader})
        pending_prop = None
    elif c == "}":
        if not stack:
            sys.exit(f"qml check failed — {path}:{line}: unbalanced '}}'")
        stack.pop()
        pending_prop = None
    elif c == ";":
        pending_prop = None
    if not c.isspace():
        last_ident = None
    i += 1
if stack:
    sys.exit(f"qml check failed — {path}: {len(stack)} unclosed '{{'")
if not inputs:
    sys.exit(f"qml check failed — {path} declares no TextInput; update this check (decisions §120)")
bad = [ln for ln, loaders in inputs if not any(f["gated"] for f in loaders)]
if bad:
    sys.exit("qml check failed — EmojiPage.qml TextInput at line(s) "
             + ", ".join(map(str, bad))
             + " not nested in a gated Loader's sourceComponent: Component { ... } (decisions §120)")
EMOJI_GATE
echo "qml check: every Qt text item keeps its §119 paste and §120 runtime guards"

qmllint=""
for candidate in /usr/lib/qt6/bin/qmllint "$(command -v qmllint || true)"; do
  [[ -n "$candidate" && -x "$candidate" ]] || continue
  qmllint="$candidate"
  break
done
if [[ -z "$qmllint" ]]; then
  echo "qmllint not found; skipping the QML check (install qt6-declarative)" >&2
  exit 0
fi

# Quickshell's type information is what makes this able to tell a real handler
# from a typo. Without it every handler is unknown and the check would fail on
# everything, so skip rather than cry wolf.
if [[ ! -d /usr/lib/qt6/qml/Quickshell ]]; then
  echo "qml check: SKIPPED — Quickshell QML types not found (install quickshell)" >&2
  echo "the handler-name contract is only enforced where the types exist" >&2
  exit 0
fi

# The panel imports `qs.Commons` from the installed Omarchy shell.
imports=(-I /usr/lib/qt6/qml)
[[ -d /usr/share/omarchy/shell ]] && imports+=(-I /usr/share/omarchy/shell)

# Messages that are worth failing a build over: each one means the file cannot
# do what it says, and each one is at zero across the tree today.
FATAL='no matching signal found for handler'

status=0
found=""
# Enumerate the FILESYSTEM, not `git ls-files`: a release archive carries
# no .git, so a git enumeration would come back empty and the check would
# bless whatever it was handed. Tests, tools, the daemon's
# vendored tree and every hidden directory (a .scratch experiment must
# not gate the build) stay out; an empty enumeration is a failure, never
# a pass.
mapfile -t qml_files < <(find "$root" -type f -name '*.qml' \
  -not -path "$root/.*" -not -path "$root/tests/*" -not -path "$root/tools/*" \
  -not -path "$root/daemon/*" -not -path "$root/third_party/*" | sort)
if (( ${#qml_files[@]} == 0 )); then
  echo "QML check failed — no QML files found under $root; is this a tree at all?" >&2
  exit 1
fi
for path in "${qml_files[@]}"; do
  file="${path#"$root"/}"
  # A syntax error makes qmllint exit nonzero and print NOTHING (verified:
  # rc=255, empty output) - the 8993aad class shipped an unparseable
  # Panel.qml through this check because only the FATAL text was gated.
  # The exit code is the gate for that class; the text gate stays for the
  # handler-contract class.
  if ! output=$("$qmllint" "${imports[@]}" "$path" 2>&1); then
    found+="syntax/parse failure: $file"$'\n'
    status=1
  fi
  hits=$(printf '%s\n' "$output" | grep -E "$FATAL" || true)
  if [[ -n "$hits" ]]; then
    found+="$hits"$'\n'
    status=1
  fi
done

if (( status != 0 )); then
  echo "QML check failed — a handler names something that does not exist:" >&2
  printf '%s' "$found" >&2
  exit 1
fi

echo "qml check: no handler names a property that does not exist"

# The packaging file-set gate lives in tools/package-check.sh: it must
# run wherever git and a Makefile exist, never behind
# this script's type-availability skip.
