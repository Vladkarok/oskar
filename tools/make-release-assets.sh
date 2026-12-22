#!/usr/bin/env bash
# Builds a release's assets from a CLEAN checkout of the release tag (never
# the working tree). Upload all four to the tag's GitHub release:
#   * the prebuilt helper, a tarball with the stripped oskar-daemon, the user
#     unit and the oskar lifecycle command, plus its sha256: a user without a
#     Rust toolchain runs `install.sh --prebuilt <tarball>`;
#   * PKGBUILD with the tag tarball's real checksum, and the oskar.install it
#     names: a user builds the package from these two alone.
# The last two exist only for a tag origin has: the checksum is that of the
# tarball GitHub serves for it. Any other ref gets the first two and a note.
#
#   tools/make-release-assets.sh            # ref v<pkgver from PKGBUILD>
#   tools/make-release-assets.sh <git-ref>  # any ref, for a dry run
#
# Output: dist/oskar-daemon-<version>-<arch>.tar.gz and .sha256, where
# <version> is manifest.json's at that ref (install.sh compares it with
# the plugin it installs beside); for the pushed tag v<version> also
# dist/PKGBUILD and dist/oskar.install.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"

ref="${1:-v$(sed -n 's/^pkgver=//p' PKGBUILD | head -1)}"
git rev-parse -q --verify "$ref^{commit}" >/dev/null \
  || { echo "no such ref: $ref" >&2; exit 1; }
command -v cargo >/dev/null || { echo "cargo is required" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git archive --format=tar "$ref" | tar -x -C "$work"

version=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
  "$work/manifest.json" | head -1)
[[ -n "$version" ]] || { echo "manifest.json at $ref has no version" >&2; exit 1; }
arch=$(uname -m)
name="oskar-daemon-$version-$arch"

echo "Building the helper at $ref ($version, $arch)..."
RUSTFLAGS="--remap-path-prefix=$work=/build" \
  cargo build --locked --release --quiet --manifest-path "$work/daemon/Cargo.toml"

stage="$work/stage/$name"
install -Dm755 "$work/daemon/target/release/oskar-daemon" "$stage/oskar-daemon"
install -Dm644 "$work/systemd/oskar.service" "$stage/oskar.service"
install -Dm755 "$work/bin/oskar" "$stage/oskar"
git -C "$root" rev-parse "$ref:daemon" > "$stage/DAEMON_TREE"

mkdir -p dist
tar --sort=name --mtime='UTC 2026-01-01' --owner=0 --group=0 --numeric-owner \
  -cf - -C "$work/stage" "$name" | gzip -n > "dist/$name.tar.gz"
(cd dist && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256")
echo "dist/$name.tar.gz"
/usr/bin/cat "dist/$name.tar.gz.sha256"

# These two names carry no version, so a copy left by another run would be
# uploaded as this one's.
rm -f dist/PKGBUILD dist/oskar.install
tag="v$version"
skip=""
if [[ "${ref#refs/tags/}" != "$tag" ]]; then
  skip="$ref is not the release tag $tag"
elif ! tag_object=$(git rev-parse -q --verify "refs/tags/$tag"); then
  skip="$tag is not a tag here"
elif ! pushed=$(timeout 60 git ls-remote origin "refs/tags/$tag" </dev/null); then
  skip="origin could not be asked whether it has $tag"
elif [[ -z "$pushed" ]]; then
  skip="$tag is not pushed to origin"
elif [[ "${pushed%%[[:space:]]*}" != "$tag_object" ]]; then
  skip="the local tag $tag is not the one on origin"
fi
if [[ -n "$skip" ]]; then
  echo "note: dist/PKGBUILD and dist/oskar.install NOT written: $skip. A release needs both; rerun with $tag once it is pushed." >&2
  exit 0
fi
# The tag's own copy of the script: it reads the PKGBUILD beside it.
"$work/tools/make-aur-recipe.sh" "$root/dist/PKGBUILD"
install -m644 "$work/oskar.install" dist/oskar.install
echo "dist/PKGBUILD"
echo "dist/oskar.install"
