#!/usr/bin/env bash
# One measurement of the tree as it stands, for optimisation loops.
#
#   tools/loop-eval.sh [--at <rev>] [--runs N] [--host-only] [--no-legs] [--base <dir>] <out-dir>
#
# Host: the battery (tools/run-tests.sh), clippy, and the host micro-bench
# (three runs). Lab (one tools/lab.sh session, so the shared VM's lock,
# revert to oskar-base, boot and power-off): the tree synced and its helper
# built, N bench_leg runs (default 2), then the desk leg for correctness
# under real input. With --base, the result is compared against that
# earlier out-dir: numbers (tools/bench/compare.py) and the fixed-state
# screenshots (tools/bench/visual-diff.py).
#
# Writes <out-dir>/summary.txt and leaves every log beside it.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# --at <rev> (first): measure that commit from a standing detached worktree
# (.claude/worktrees/eval, its cargo target kept between runs), so the
# working tree stays free to edit while the lab runs.
if [[ "${1:-}" == --at ]]; then
  rev=$(git -C "$root" rev-parse --verify "$2^{commit}") || exit 2
  shift 2
  wt=$root/.claude/worktrees/eval
  if [[ ! -d "$wt" ]]; then
    git -C "$root" worktree add --detach "$wt" "$rev" >/dev/null || exit 2
  else
    git -C "$wt" checkout -f -q --detach "$rev" || exit 2
  fi
  # The measuring tools are the working tree's, whatever the commit: a
  # comparison between commits is only fair with one ruler.
  # desk_leg.py rides along: bench_leg drives the frame through it.
  for f in tools/loop-eval.sh tools/lab.sh tools/integration/bench_leg.py \
      tools/integration/desk_leg.py tools/bench/compare.py tools/bench/visual-diff.py tools/bench/host-bench.sh \
      tools/bench/js-bench.qml; do
    cp "$root/$f" "$wt/$f"
  done
  args=()
  for a in "$@"; do
    if [[ "$a" != -* && ( "$a" == */* || -d "$a" ) && "$a" != /* ]]; then a=$PWD/$a; fi
    args+=("$a")
  done
  exec "$wt/tools/loop-eval.sh" "${args[@]}"
fi
runs=2
host_only=0
legs=1
base=""
while (( $# )); do
  case "$1" in
    --runs) runs=$2; shift 2 ;;
    --host-only) host_only=1; shift ;;
    --no-legs) legs=0; shift ;;
    --base) base=$(cd "$2" && pwd); shift 2 ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) break ;;
  esac
done
[[ $# -eq 1 ]] || { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
mkdir -p "$1"
out=$(cd "$1" && pwd)
summary=$out/summary.txt
: >"$summary"
say() { echo "$*" | tee -a "$summary"; }
t0=$SECONDS

say "commit $(git -C "$root" rev-parse --short HEAD)$(git -C "$root" diff --quiet HEAD || echo ' (dirty)')  $(date -Is)"

if timeout 900 "$root"/tools/run-tests.sh >"$out/host-tests.log" 2>&1 </dev/null; then
  say "host-tests PASS ($(grep -cE 'passed, 0 failed' "$out/host-tests.log") suites)"
else
  say "host-tests FAIL (see $out/host-tests.log)"
fi
if timeout 900 cargo clippy --manifest-path "$root/daemon/Cargo.toml" --all-targets --quiet \
    -- -D warnings >"$out/clippy.log" 2>&1 </dev/null; then
  say "clippy PASS"
else
  say "clippy FAIL (see $out/clippy.log)"
fi
if [[ -x "$root/tools/bench/host-bench.sh" ]]; then
  for i in 1 2 3; do
    timeout 900 "$root/tools/bench/host-bench.sh" >"$out/host-bench-$i.json" 2>>"$out/host-bench.log" </dev/null \
      || say "host-bench run $i FAIL (see $out/host-bench.log)"
  done
fi

if (( ! host_only )); then
  # shellcheck disable=SC2016
  "$root/tools/lab.sh" session -- bash -c '
    set -uo pipefail
    root=$1 out=$2 runs=$3 legs=$4
    "$root/tools/lab.sh" sync || exit 1
    for i in $(seq 1 "$runs"); do
      if OSK_BENCH_OUT="$out/lab-$i" timeout -s INT -k 60 900 \
          python3 "$root/tools/integration/bench_leg.py" >"$out/lab-$i.log" 2>&1 </dev/null; then
        echo "lab-bench run $i PASS"
      else
        echo "lab-bench run $i FAIL (see $out/lab-$i.log)"
        # What the guest knows about it, before the session reverts it.
        timeout 60 ssh -o BatchMode=yes omarchy-vm \
          "coredumpctl list --no-pager 2>&1 | tail -5; echo ---; \
           tail -60 /run/user/1000/osk-desk-shell.log 2>&1; echo ---; \
           tail -30 /run/user/1000/osk-desk-frame.out 2>&1" \
          >"$out/lab-$i.guest.txt" 2>&1 </dev/null || true
      fi
    done
    if (( legs )); then
      if OSK_DESK_LIVE=1 OSK_DESK_SHOTS="$out/desk-shots" timeout -s INT -k 60 900 \
          python3 "$root/tools/integration/desk_leg.py" >"$out/desk_leg.log" 2>&1 </dev/null; then
        echo "desk_leg PASS ($(grep -cE "^ok " "$out/desk_leg.log") assertions)"
      else
        echo "desk_leg FAIL (see $out/desk_leg.log)"
      fi
    fi
  ' _ "$root" "$out" "$runs" "$legs" 2>"$out/lab-session.log" | tee -a "$summary"
  [[ ${PIPESTATUS[0]} -eq 0 ]] || say "lab session FAIL (see $out/lab-session.log)"
fi

if [[ -n "$base" ]]; then
  shopt -s nullglob
  bl=("$base"/lab-*/lab-bench.json) nl=("$out"/lab-*/lab-bench.json)
  bh=("$base"/host-bench-*.json) nh=("$out"/host-bench-*.json)
  if (( ${#bl[@]} && ${#nl[@]} )); then
    say ""
    say "## lab bench vs $(basename "$base")"
    python3 "$root/tools/bench/compare.py" --base "${bl[@]}" --new "${nl[@]}" | tee -a "$summary"
  fi
  if (( ${#bh[@]} && ${#nh[@]} )); then
    say ""
    say "## host bench vs $(basename "$base")"
    python3 "$root/tools/bench/compare.py" --stat min --base "${bh[@]}" --new "${nh[@]}" | tee -a "$summary"
  fi
  if [[ -d "$base/lab-1/shots" && -d "$out/lab-1/shots" ]]; then
    say ""
    say "## visual vs $(basename "$base") (changed pixels %)"
    python3 "$root/tools/bench/visual-diff.py" "$base/lab-1/shots" "$out/lab-1/shots" "$out/visual-diff" \
      | tee -a "$summary"
  fi
fi
say ""
say "elapsed $((SECONDS - t0)) s; logs in $out"
