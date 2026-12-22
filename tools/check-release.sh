#!/usr/bin/env bash
# Release consistency gate.
# Checks, from the working tree:
#   1. PKGBUILD pkgver == manifest.json version
#   2. tag v$pkgver exists locally and on origin, and the local tag is pushed
#   3. the GitHub release notes for that tag carry the REAL tarball sha256
#   4. .SRCINFO is what `makepkg --printsrcinfo` produces today
#   5. the release carries all four assets (the prebuilt helper, its .sha256,
#      PKGBUILD, oskar.install) and the helper's digest is the pinned one
# Network steps warn and skip when offline; every mismatch fails. A run that
# skipped a step says so in its last line and never prints PASS.
# Run: tools/check-release.sh
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
url=https://github.com/Vladkarok/oskar

fail=0
unverified=0
unverified() {
  echo "warn: $1 not verified"
  unverified=$((unverified + 1))
}
pkgver=$(sed -n 's/^pkgver=//p' PKGBUILD | head -1)
manifest=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' manifest.json | head -1)
if [[ "$pkgver" != "$manifest" ]]; then
  echo "FAIL: PKGBUILD pkgver=$pkgver but manifest.json version=$manifest"
  fail=1
fi

if ! git rev-parse -q --verify "refs/tags/v$pkgver" >/dev/null; then
  echo "FAIL: tag v$pkgver does not exist locally"
  fail=1
elif ! git ls-remote --exit-code origin "refs/tags/v$pkgver" >/dev/null 2>&1; then
  echo "FAIL: tag v$pkgver exists locally but is not on origin"
  fail=1
elif [[ "$(git rev-parse "v$pkgver")" != "$(git ls-remote origin "refs/tags/v$pkgver" | cut -f1)" ]]; then
  echo "FAIL: local tag v$pkgver differs from the one on origin"
  fail=1
fi

if command -v makepkg >/dev/null 2>&1; then
  fresh=$(mktemp)
  makepkg --printsrcinfo >"$fresh"
  if ! diff -u .SRCINFO "$fresh"; then
    echo "FAIL: .SRCINFO is stale — regenerate with makepkg --printsrcinfo | tee .SRCINFO"
    fail=1
  fi
  rm -f "$fresh"
else
  unverified "makepkg not installed — .SRCINFO freshness"
fi

archive=$(mktemp)
if curl -sfL --max-time 30 "$url/archive/refs/tags/v$pkgver.tar.gz" -o "$archive"; then
  sum=$(sha256sum "$archive" | cut -d' ' -f1)
  if gh release view "v$pkgver" --repo Vladkarok/oskar --json body -q .body 2>/dev/null \
      | grep -q "$sum"; then
    echo "ok: release notes for v$pkgver carry the tarball sha256 $sum"
  else
    echo "FAIL: release notes for v$pkgver do not carry the real tarball sha256 ($sum)"
    fail=1
  fi
else
  unverified "offline or tarball missing — release-notes hash"
fi
rm -f "$archive"

prebuilt_name="oskar-daemon-$pkgver-$(uname -m).tar.gz"
pinned_sum=""
if [[ ! -f prebuilt.sha256 ]]; then
  echo "FAIL: prebuilt.sha256 is missing"
  fail=1
else
  pinned_sum=$(awk -v f="$prebuilt_name" 'NF == 2 && $2 == f && $1 ~ /^[0-9a-f]{64}$/ { print $1; exit }' prebuilt.sha256)
  if [[ -z "$pinned_sum" ]]; then
    echo "FAIL: prebuilt.sha256 has no pinned sha256 for $prebuilt_name"
    fail=1
  else
    echo "ok: prebuilt.sha256 pins $prebuilt_name ($pinned_sum)"
    if rel_body=$(gh release view "v$pkgver" --repo Vladkarok/oskar --json body -q .body 2>/dev/null); then
      if grep -q "$pinned_sum" <<<"$rel_body"; then
        echo "ok: release notes for v$pkgver carry the pinned prebuilt sha256 $pinned_sum"
      else
        echo "FAIL: release notes for v$pkgver do not carry the pinned prebuilt sha256 ($pinned_sum)"
        fail=1
      fi
    else
      unverified "offline or release v$pkgver missing — release-notes prebuilt hash"
    fi
  fi
fi

# One "<name> <digest>" line per asset. GitHub computes the digest from the
# bytes it serves, so comparing it needs no download.
gh_err=$(mktemp)
if assets=$(gh release view "v$pkgver" --repo Vladkarok/oskar --json assets \
    -q '.assets[] | .name + " " + (.digest // "")' 2>"$gh_err"); then
  for name in "$prebuilt_name" "$prebuilt_name.sha256" PKGBUILD oskar.install; do
    if ! digest=$(awk -v n="$name" '$1 == n { print $2; found = 1; exit } END { exit !found }' <<<"$assets"); then
      echo "FAIL: release v$pkgver has no asset $name"
      fail=1
      continue
    fi
    echo "ok: release v$pkgver has the asset $name"
    [[ "$name" == "$prebuilt_name" && -n "$pinned_sum" ]] || continue
    if [[ "${digest#sha256:}" == "$pinned_sum" ]]; then
      echo "ok: the asset $name is the one prebuilt.sha256 pins"
    else
      echo "FAIL: the asset $name has digest '${digest:-none}', but prebuilt.sha256 pins $pinned_sum"
      fail=1
    fi
  done
elif grep -qi 'release not found' "$gh_err"; then
  echo "FAIL: there is no GitHub release v$pkgver"
  fail=1
else
  unverified "gh could not read release v$pkgver ($(head -1 "$gh_err")) — release assets"
fi
rm -f "$gh_err"

if [[ $fail -ne 0 ]]; then
  echo "release consistency: FAIL (v$pkgver)"
elif [[ $unverified -ne 0 ]]; then
  echo "release consistency: INCOMPLETE (v$pkgver) — no mismatch found, but $unverified step(s) above were not verified"
else
  echo "release consistency: PASS (v$pkgver)"
fi
exit $fail
