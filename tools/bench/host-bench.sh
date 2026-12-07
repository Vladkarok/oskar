#!/usr/bin/env bash
# Host-only micro-benchmark for optimisation loops: prints ONE JSON object on
# stdout, lower is better for every metric. Progress and noise go to stderr.
#
#   {"schema":1,"commit":"abc1234","dirty":false,
#    "metrics":{"<name>":{"unit":"us","n":N,"min":..,"p50":..,"p95":..,"mad":..}}}
#
# Two parts: the helper's hot paths (daemon/src/bench.rs, ignored tests run in
# release) and the panel's pure JavaScript (tools/bench/js-bench.qml under Qt
# 6's offscreen qml runtime, found the way tools/run-tests.sh finds it).
# Nothing here touches the compositor, the seat, or any running OSKar.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

# A tree from before the helper bench (an old baseline) has no bench
# module: its helper metrics are simply absent, the panel part still runs.
: >"$out/rust.txt"
if [[ -f "$root/daemon/src/bench.rs" ]]; then
  echo "host-bench: helper part (cargo test --release)" >&2
  timeout 900 cargo test --release --manifest-path "$root/daemon/Cargo.toml" -- \
    --ignored --test-threads=1 --nocapture bench_ </dev/null >"$out/rust.txt" 2>"$out/rust.err" \
    || { cat "$out/rust.err" >&2; echo "host-bench: helper bench failed" >&2; exit 1; }
  grep '^bench:' "$out/rust.err" >&2 || true
else
  echo "host-bench: no helper bench in this tree; skipping the helper part" >&2
fi

qml=""
for candidate in /usr/lib/qt6/bin/qml "$(command -v qml6 || true)" "$(command -v qml || true)"; do
  [[ -n "$candidate" && -x "$candidate" ]] || continue
  if timeout 20 "$candidate" --help </dev/null 2>&1 | grep -q "Qt 6" || [[ "$candidate" == *qt6* || "$candidate" == *qml6 ]]; then
    qml="$candidate"
    break
  fi
done
if [[ -z "$qml" ]]; then
  echo "host-bench: no Qt 6 qml runtime found; install qt6-declarative" >&2
  exit 1
fi

echo "host-bench: panel part (qml offscreen)" >&2
QT_QPA_PLATFORM=offscreen QT_ASSUME_STDERR_HAS_CONSOLE=1 \
  timeout 600 "$qml" "$root/tools/bench/js-bench.qml" </dev/null >"$out/qml.txt" 2>&1 \
  || { cat "$out/qml.txt" >&2; echo "host-bench: panel bench failed" >&2; exit 1; }

commit=$(git -C "$root" rev-parse --short HEAD)
dirty=false
if [[ -n "$(git -C "$root" status --porcelain --untracked-files=no </dev/null)" ]]; then
  dirty=true
fi

# A line is `BENCH <name> <n> <min> <p50> <p95> <mad>`, possibly behind a
# `test ... ` or `qml: ` prefix.
cat "$out/rust.txt" "$out/qml.txt" | sed -n 's/.*\bBENCH \([a-z0-9_]*\) \([0-9]*\) \([0-9.]*\) \([0-9.]*\) \([0-9.]*\) \([0-9.]*\)$/\1 \2 \3 \4 \5 \6/p' \
  | awk -v commit="$commit" -v dirty="$dirty" '
    BEGIN { printf "{\"schema\":1,\"commit\":\"%s\",\"dirty\":%s,\"metrics\":{", commit, dirty }
    { printf "%s\"%s\":{\"unit\":\"us\",\"n\":%d,\"min\":%s,\"p50\":%s,\"p95\":%s,\"mad\":%s}", (NR > 1 ? "," : ""), $1, $2, $3, $4, $5, $6 }
    END { print "}}"; if (NR == 0) exit 1 }' \
  || { echo "host-bench: no BENCH lines parsed" >&2; exit 1; }
