#!/usr/bin/env bash
# docs/disclosure-map.md cites the lines that make each disclosure true: in
# the Evidence column, a file's path in backticks, one space, then text from
# the line in backticks. The text is the anchor, so a citation holds only if
# exactly one line of the file contains it; line numbers go stale with every
# edit above them and are refused. A map whose citations no longer resolve
# proves nothing, and fails here.
#
# Only the Evidence column is read. Backticks there that are not a path
# followed directly by a snippet are prose, but a path that stands where a
# citation would, with no snippet, is an error. A pipe in a snippet is
# written \| as in any Markdown table.
#
#   tools/disclosure-map-check.sh               check, exit 1 on a bad citation
#   tools/disclosure-map-check.sh --lines       also print where each one is now
#   tools/disclosure-map-check.sh --map <path>  check another map against this tree
# tools/package-check.sh tests this script.
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
map="$root/docs/disclosure-map.md"
lines=0
while (( $# )); do
  case "$1" in
    --lines) lines=1; shift ;;
    --map) [[ $# -ge 2 ]] || { echo "--map needs a path" >&2; exit 2; }
      map="$2"; shift 2 ;;
    *) echo "usage: ${0##*/} [--lines] [--map <path>]" >&2; exit 2 ;;
  esac
done
[[ -f "$map" ]] || { echo "disclosure map missing: $map" >&2; exit 1; }

python3 -I - "$root" "$map" "$lines" <<'PY'
import os, re, signal, sys

signal.signal(signal.SIGPIPE, signal.SIG_DFL)  # --lines | head
root, map_path, show_lines = sys.argv[1], sys.argv[2], sys.argv[3] == "1"

SPAN = re.compile(r"`([^`]+)`")
NUMBERED = re.compile(r"(.+?)(?::L?\d+(?:[-:,]L?\d+)*|#L\d+(?:-L?\d+)?)")
LINE_AFTER = re.compile(r"\s*\(?lines?\s+\d+")
HEADER = ["#", "README sentence", "Evidence"]

bad, resolved, sources = [], [], {}


def names_file(text):
    return bool(re.fullmatch(r"[\w./-]+", text)) and (
        "/" in text or "." in text or os.path.isfile(f"{root}/{text}"))


def check(row, path, snippet):
    if path not in sources:
        try:
            with open(f"{root}/{path}", encoding="utf-8", errors="replace") as f:
                sources[path] = f.read().split("\n")
        except OSError:
            sources[path] = None
    if sources[path] is None:
        bad.append(f"row {row}: {path} — no such file")
        return
    at = [n for n, line in enumerate(sources[path], 1) if snippet in line]
    if not at:
        bad.append(f"row {row}: {path} — `{snippet}` not found")
    elif len(at) > 1:
        bad.append(f"row {row}: {path} — `{snippet}` ambiguous — matches lines "
                   + ", ".join(map(str, at)))
    else:
        resolved.append((row, path, at[0], snippet))


def read_evidence(row, cell):
    """Checks the cell's citations; returns how many it holds."""
    if cell.count("`") % 2:
        bad.append(f"row {row}: unbalanced backticks")
        return 0
    spans = list(SPAN.finditer(cell))

    def touches_next(i):
        return i + 1 < len(spans) and \
            cell[spans[i].end():spans[i + 1].start()].isspace()

    count = i = 0
    while i < len(spans):
        first = spans[i][1]
        paired = touches_next(i)
        numbered = NUMBERED.fullmatch(first)
        if numbered and (paired or names_file(numbered[1])):
            bad.append(f"row {row}: {first} — line numbers are not citations; "
                       "cite the path and a unique snippet")
            count += 1
        elif paired:
            check(row, first, spans[i + 1][1])
            count += 1
        elif names_file(first):
            after = cell[spans[i].end():]
            if LINE_AFTER.match(after):
                bad.append(f"row {row}: {first} — line numbers are not "
                           "citations; cite the path and a unique snippet")
            elif not re.match(r" [A-Za-z(]", after):
                # In prose a file name is followed by more of the sentence.
                bad.append(f"row {row}: {first} — cited without a snippet")
        i += 2 if paired else 1
        if paired and touches_next(i - 1):
            bad.append(f"row {row}: `{spans[i][1]}` follows a citation with "
                       "nothing between them")
    return count


cited = 0
with open(map_path, encoding="utf-8") as f:
    text = f.read()
for number, line in enumerate(text.split("\n"), 1):
    if not line.startswith("|"):
        if re.search(r"`[^`]+`\s+`[^`]+`", line):
            bad.append(f"line {number} of the map: a citation outside the table")
        continue
    # As Markdown does it: a bare pipe ends the cell even inside backticks.
    # Require unescaped outer pipes so an escaped trailing \| cannot hide an
    # extra cell behind the split.
    parts = re.split(r"(?<!\\)\|", line.rstrip())
    if len(parts) != 5 or parts[0] != "" or parts[-1] != "":
        bad.append(f"line {number} of the map: not a row of three cells "
                   "(write a pipe in a snippet as \\|)")
        continue
    cells = [cell.strip().replace("\\|", "|") for cell in parts[1:4]]
    if cells == HEADER or all(re.fullmatch(r":?-+:?", c) for c in cells):
        continue
    found = read_evidence(cells[0], cells[2])
    if not found:
        bad.append(f"row {cells[0]}: cites nothing")
    cited += found

if not cited and not bad:
    bad.append("cites nothing; is it the map at all?")
if show_lines:
    for row, path, at, snippet in resolved:
        print(f"row {row}  {path}:{at}  {snippet}")
sys.stdout.flush()
for problem in bad:
    print("disclosure map: " + problem, file=sys.stderr)
if bad:
    sys.exit(1)
print(f"disclosure map: {len(resolved)} unique citations hold")
PY
