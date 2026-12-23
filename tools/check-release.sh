#!/usr/bin/env bash
# Release consistency gate.
# Checks, from the working tree:
#   1. PKGBUILD pkgver == manifest.json version
#   2. tag v$pkgver exists locally and on origin, and the local tag is pushed
#   3. the GitHub release notes for that tag carry the REAL tarball sha256
#   4. .SRCINFO is what `makepkg --printsrcinfo` produces today
#   5. the release carries all four assets (the prebuilt helper, its .sha256,
#      PKGBUILD, oskar.install), each with the sha256 it must have: the helper
#      is the pinned one, its .sha256 names that pin, oskar.install is the
#      tag's, and PKGBUILD is what the tag's tools/make-aur-recipe.sh writes
# Network steps warn and skip when offline; every mismatch fails.
# Exit status, and the word in the last line:
#   0  PASS        everything above was checked and holds
#   1  FAIL        something does not hold
#   2  INCOMPLETE  no mismatch found, but a step could not be checked
# Run: tools/check-release.sh
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
url=https://github.com/Vladkarok/oskar

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail=0
unverified=0
unverified() {
  echo "warn: $1 not verified"
  unverified=$((unverified + 1))
}
if [[ ! -f PKGBUILD || ! -f manifest.json ]]; then
  echo "FAIL: PKGBUILD or manifest.json is missing"
  exit 1
fi
pkgver=$(sed -n 's/^pkgver=//p' PKGBUILD | head -1)
manifest=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' manifest.json | head -1)
if [[ "$pkgver" != "$manifest" ]]; then
  echo "FAIL: PKGBUILD pkgver=$pkgver but manifest.json version=$manifest"
  fail=1
fi

have_tag=""
if ! tag_object=$(git rev-parse -q --verify "refs/tags/v$pkgver"); then
  echo "FAIL: tag v$pkgver does not exist locally"
  fail=1
else
  have_tag=1
  # ls-remote exits 2 when origin answered and has no such tag; any other
  # failure is origin not answering.
  asked=0
  pushed=$(timeout 60 git ls-remote --exit-code origin "refs/tags/v$pkgver" 2>/dev/null </dev/null) || asked=$?
  if [[ $asked -eq 2 ]]; then
    echo "FAIL: tag v$pkgver exists locally but is not on origin"
    fail=1
  elif [[ $asked -ne 0 ]]; then
    unverified "origin did not answer — tag v$pkgver on origin"
  elif [[ "$tag_object" != "${pushed%%[[:space:]]*}" ]]; then
    echo "FAIL: local tag v$pkgver differs from the one on origin"
    fail=1
  fi
fi

if command -v makepkg >/dev/null 2>&1; then
  makepkg --printsrcinfo >"$work/srcinfo"
  if ! diff -u .SRCINFO "$work/srcinfo"; then
    echo "FAIL: .SRCINFO is stale — regenerate with makepkg --printsrcinfo | tee .SRCINFO"
    fail=1
  fi
else
  unverified "makepkg not installed — .SRCINFO freshness"
fi

# The release's notes and its assets, fetched independently so a failure on
# one endpoint never masks a known mismatch already proven by the other.
have_body=""
have_assets=""
release_missing=""
if gh release view "v$pkgver" --repo Vladkarok/oskar --json body -q .body \
      >"$work/body" 2>"$work/gh_body_err" </dev/null; then
  have_body=1
elif grep -qi 'release not found' "$work/gh_body_err"; then
  release_missing=1
  echo "FAIL: there is no GitHub release v$pkgver"
  fail=1
else
  unverified "gh could not read release v$pkgver notes ($(head -1 "$work/gh_body_err"))"
fi

if [[ -z "$release_missing" ]]; then
  if gh release view "v$pkgver" --repo Vladkarok/oskar --json assets \
        -q '.assets[] | .name + " " + (.digest // "")' >"$work/assets" 2>"$work/gh_assets_err" </dev/null; then
    have_assets=1
  elif grep -qi 'release not found' "$work/gh_assets_err"; then
    release_missing=1
    echo "FAIL: there is no GitHub release v$pkgver"
    fail=1
  else
    unverified "gh could not read release v$pkgver assets ($(head -1 "$work/gh_assets_err"))"
  fi
fi

if curl -sfL --max-time 30 "$url/archive/refs/tags/v$pkgver.tar.gz" -o "$work/archive"; then
  sum=$(sha256sum "$work/archive" | cut -d' ' -f1)
  if [[ -z "$have_body" ]]; then
    : # said above
  elif grep -q "$sum" "$work/body"; then
    echo "ok: release notes for v$pkgver carry the tarball sha256 $sum"
  else
    echo "FAIL: release notes for v$pkgver do not carry the real tarball sha256 ($sum)"
    fail=1
  fi
else
  unverified "offline or tarball missing — release-notes hash"
fi

prebuilt_name="oskar-daemon-$pkgver-$(uname -m).tar.gz"
pinned_sum=""
pin_source="prebuilt.sha256"
if [[ -n "$have_tag" ]]; then
  if ! git show "v$pkgver:prebuilt.sha256" >"$work/tag-prebuilt.sha256" 2>/dev/null; then
    echo "FAIL: tag v$pkgver has no prebuilt.sha256"
    fail=1
  else
    pin_source="v$pkgver:prebuilt.sha256"
    pinned_sum=$(awk -v f="$prebuilt_name" 'NF == 2 && $2 == f && $1 ~ /^[0-9a-f]{64}$/ { print $1; exit }' "$work/tag-prebuilt.sha256")
    if [[ ! -f prebuilt.sha256 ]]; then
      echo "FAIL: prebuilt.sha256 is missing from the working tree"
      fail=1
    elif ! cmp -s "$work/tag-prebuilt.sha256" prebuilt.sha256; then
      echo "FAIL: working-tree prebuilt.sha256 differs from tag v$pkgver:prebuilt.sha256"
      fail=1
    fi
  fi
elif [[ ! -f prebuilt.sha256 ]]; then
  echo "FAIL: prebuilt.sha256 is missing"
  fail=1
else
  pinned_sum=$(awk -v f="$prebuilt_name" 'NF == 2 && $2 == f && $1 ~ /^[0-9a-f]{64}$/ { print $1; exit }' prebuilt.sha256)
fi

if [[ -z "$pinned_sum" ]]; then
  if [[ -f "$work/tag-prebuilt.sha256" || -f prebuilt.sha256 ]]; then
    echo "FAIL: $pin_source has no pinned sha256 for $prebuilt_name"
    fail=1
  fi
else
  echo "ok: $pin_source pins $prebuilt_name ($pinned_sum)"
  if [[ -z "$have_body" ]]; then
    : # said above
  elif grep -q "$pinned_sum" "$work/body"; then
    echo "ok: release notes for v$pkgver carry the pinned prebuilt sha256 $pinned_sum"
  else
    echo "FAIL: release notes for v$pkgver do not carry the pinned prebuilt sha256 ($pinned_sum)"
    fail=1
  fi
fi

# What each asset's sha256 must be. A name with no entry could not be worked
# out, and the reason is already printed.
declare -A expected=()
if [[ -n "$pinned_sum" ]]; then
  expected[$prebuilt_name]=$pinned_sum
  # The bytes `sha256sum` writes for it in tools/make-release-assets.sh.
  expected[$prebuilt_name.sha256]=$(printf '%s  %s\n' "$pinned_sum" "$prebuilt_name" | sha256sum | cut -d' ' -f1)
fi
if [[ -n "$have_tag" ]]; then
  if git show "v$pkgver:oskar.install" >"$work/oskar.install"; then
    expected[oskar.install]=$(sha256sum "$work/oskar.install" | cut -d' ' -f1)
  else
    echo "FAIL: tag v$pkgver has no oskar.install"
    fail=1
  fi
  # The tag's own recipe script on the tag's own PKGBUILD, as
  # tools/make-release-assets.sh runs it. It fetches the tag tarball itself.
  mkdir -p "$work/tag/tools"
  if ! git show "v$pkgver:PKGBUILD" >"$work/tag/PKGBUILD" \
      || ! git show "v$pkgver:tools/make-aur-recipe.sh" >"$work/tag/tools/make-aur-recipe.sh"; then
    echo "FAIL: tag v$pkgver has no PKGBUILD or no tools/make-aur-recipe.sh"
    fail=1
  elif bash "$work/tag/tools/make-aur-recipe.sh" "$work/PKGBUILD" 2>"$work/recipe_err" </dev/null; then
    expected[PKGBUILD]=$(sha256sum "$work/PKGBUILD" | cut -d' ' -f1)
  elif grep -q 'could not download' "$work/recipe_err"; then
    unverified "offline or tarball missing — the PKGBUILD asset"
  else
    echo "FAIL: the tag's tools/make-aur-recipe.sh failed: $(head -1 "$work/recipe_err")"
    fail=1
  fi
fi

if [[ -n "$have_assets" ]]; then
  for name in "$prebuilt_name" "$prebuilt_name.sha256" PKGBUILD oskar.install; do
    if ! digest=$(awk -v n="$name" '$1 == n { print $2; found = 1; exit } END { exit !found }' "$work/assets"); then
      echo "FAIL: release v$pkgver has no asset $name"
      fail=1
    elif [[ ! "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
      echo "FAIL: the asset $name has no valid sha256 digest on GitHub ('${digest:-none}')"
      fail=1
    elif [[ -z "${expected[$name]:-}" ]]; then
      echo "warn: the asset $name is there, but its digest was not compared (reason above)"
    elif [[ "${digest#sha256:}" == "${expected[$name]}" ]]; then
      echo "ok: the asset $name is the expected one (${expected[$name]})"
    else
      echo "FAIL: the asset $name has digest '$digest', expected sha256:${expected[$name]}"
      fail=1
    fi
  done
fi

if [[ $fail -ne 0 ]]; then
  echo "release consistency: FAIL (v$pkgver)"
  exit 1
elif [[ $unverified -ne 0 ]]; then
  echo "release consistency: INCOMPLETE (v$pkgver) — no mismatch found, but $unverified step(s) above were not verified"
  exit 2
fi
echo "release consistency: PASS (v$pkgver)"
