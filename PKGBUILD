# AUR PKGBUILD for oskar — the stable, tag-pinned package that is the
# public default: one coherent product, not "AUR helper plus a separately
# managed Git plugin".
#
# CHECKSUMS LIVE OUTSIDE THE TREE. A GitHub tag tarball embeds the tag's
# commit SHA in a pax global header, so the tarball's bytes depend on the
# commit and a checksum recorded inside that same tag can never match it.
# The verifying authority for a release is its GitHub release notes, which
# publish the tag tarball's real sha256; the AUR PKGBUILD carries the same
# value when AUR registration reopens — built mechanically by
# tools/make-aur-recipe.sh, which emits the AUR copy with the real sum.
# In-tree the sum stays SKIP and a source-checkout makepkg builds
# unverified by design.
#
# PUBLISHING IS OWNER-GATED. To release a version:
#   1. bump pkgver AND manifest.json's version together, regenerate
#      .SRCINFO (makepkg --printsrcinfo), revisit README's Status paragraph
#      (it names the current release), commit,
#   2. tools/make-release-assets.sh HEAD, a dry run: pin the helper
#      tarball's sha256 in prebuilt.sha256, commit, tag that commit
#      v$pkgver, push both,
#   3. tools/make-release-assets.sh for the pushed tag: dist/ gets the helper
#      tarball, its .sha256, PKGBUILD with the tag tarball's real sum, and
#      oskar.install (it travels with the PKGBUILD or makepkg fails),
#   4. create the GitHub release with all four; its notes publish the helper
#      tarball's sha256 and the tag tarball's (the AUR copies it later):
#        curl -sL "$url/archive/refs/tags/v$pkgver.tar.gz" | sha256sum
#   5. tools/check-release.sh confirms all of it.
# A -git VCS package may follow later as a separate optional PKGBUILD;
# this one never resolves a moving branch.

pkgname=oskar
pkgver=0.4.4
pkgrel=1
pkgdesc='OSKar — mouse-driven on-screen keyboard for Omarchy (Hyprland + Quickshell)'
arch=(x86_64)
url='https://github.com/Vladkarok/oskar'
license=(MIT)
# The product is Omarchy-only by scope decision: `omarchy` is provided by
# Omarchy's own packages (omarchy/omarchy-dev). The panel host and the
# compositor it reads layouts from are hard requirements, as are the
# clipboard tools the paste chip and every emoji pick's transaction
# execute, and the library the helper links.
depends=(omarchy hyprland quickshell 'qt6-declarative>=6.12.1' jq wl-clipboard util-linux
  libxkbcommon gcc-libs glibc)
makedepends=(cargo)
optdepends=(
  'qt6-multimedia: key-click sound'
  'ffmpeg: key-click sound transcoding'
)
conflicts=(oskar-git)
install=oskar.install
source=("$url/archive/refs/tags/v$pkgver.tar.gz")
# SKIP by design — see the checksum paragraph in the header: the real
# sha256 is published in the tag's GitHub release notes and travels to
# the AUR from there.
sha256sums=('SKIP')

_repo=oskar-$pkgver

build() {
  make -C "$srcdir/$_repo" build
}

check() {
  make -C "$srcdir/$_repo" check
}

package() {
  make -C "$srcdir/$_repo" stage DESTDIR="$pkgdir"
  install -Dm644 "$srcdir/$_repo/README.md" \
    "$pkgdir/usr/share/doc/oskar/README.md"
  install -Dm644 "$srcdir/$_repo/docs/package-notes.md" \
    "$pkgdir/usr/share/doc/oskar/package-notes.md"
}
