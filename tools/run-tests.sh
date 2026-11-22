#!/usr/bin/env bash
# Host-runnable suites: the panel's pure JavaScript modules and the helper's
# Rust unit tests. Neither needs a compositor. Everything that does need one
# lives in tools/smoke-daemon.sh and runs under tools/nested-session.sh.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# Qt 6's runtime, not Qt 5's: /usr/bin/qml on Arch is still the Qt 5 one, and
# it cannot load a QtQml-only document.
qml=""
for candidate in /usr/lib/qt6/bin/qml "$(command -v qml6 || true)" "$(command -v qml || true)"; do
  [[ -n "$candidate" && -x "$candidate" ]] || continue
  if "$candidate" --help 2>&1 | grep -q "Qt 6" || [[ "$candidate" == *qt6* || "$candidate" == *qml6 ]]; then
    qml="$candidate"
    break
  fi
done
if [[ -z "$qml" ]]; then
  echo "no Qt 6 qml runtime found; install qt6-declarative" >&2
  exit 1
fi

# The suites render nothing, so refuse a display rather than opening one.
export QT_QPA_PLATFORM=offscreen
# Qt routes qml logging to journald when stderr is not a terminal, which
# silently swallows every assertion message under CI or a pipe.
export QT_ASSUME_STDERR_HAS_CONSOLE=1
# tests/ui-strings.qml reads the runtime QML sources to resolve every
# tr() call site against the table — Qt disables XHR on local files by
# default, and the suite is the only consumer of the escape hatch.
export QML_XHR_ALLOW_FILE_READ=1

status=0
for suite in "$root"/tests/*.qml; do
  echo "== $(basename "$suite")"
  "$qml" "$suite" || status=1
done

# The colour fields' typing on real Qt text items (decisions §120): the
# suites drive a mock, this drives TextInput and TextField under Qt Quick
# Test, offscreen. qmltestrunner ships with qt6-declarative.
qmltestrunner=""
for candidate in /usr/lib/qt6/bin/qmltestrunner "$(command -v qmltestrunner || true)"; do
  [[ -n "$candidate" && -x "$candidate" ]] || continue
  qmltestrunner="$candidate"
  break
done
if [[ -n "$qmltestrunner" ]]; then
  echo "== colour-field typing (Qt Quick Test)"
  "$qmltestrunner" -input "$root/tests/quick/colour-field-typing.qml" || status=1
  # The header glyph chips on a real MouseArea: one activation per
  # gesture, the hit growth, the tooltip's hover gate and hold arm. The
  # stubs stand in for the shell's PanelToolTip, which needs Quickshell.
  echo "== header chrome chip (Qt Quick Test)"
  "$qmltestrunner" -import "$root/tests/quick/stubs" \
    -input "$root/tests/quick/chrome-chip.qml" || status=1
else
  echo "qmltestrunner not found; skipping the Qt Quick tests (install qt6-declarative)" >&2
  status=1
fi

echo "== qml static check"
"$root/tools/qml-check.sh" || status=1

# The packaging gate runs on its own: it must never ride
# behind the QML check's type-availability skip.
echo "== packaging file-set check"
"$root/tools/package-check.sh" || status=1

# The install script's branches, in a sandbox (a private HOME, a stubbed
# systemctl, a fake prebuilt tarball): the install record, the prebuilt
# path, the no-toolchain reruns. Nothing on the machine is touched.
# The README's disclosure is mapped to code, line by line; a map whose
# citations no longer exist has rotted.
echo "== disclosure map check"
"$root/tools/disclosure-map-check.sh" || status=1

# Every `decisions §N` citation must still name an entry in docs/decisions.md.
echo "== decisions citation check"
"$root/tools/decisions-check.sh" || status=1

echo "== install script check"
"$root/tools/install-check.sh" || status=1

if [[ "${1:-}" != "--js-only" ]]; then
  echo "== helper unit tests"
  cargo test --manifest-path "$root/daemon/Cargo.toml" --quiet || status=1
fi

exit "$status"
