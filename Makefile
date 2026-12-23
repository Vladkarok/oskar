# Packaging seams for oskar.
#
#   make build   — release helper binary (cargo, locked)
#   make check   — the host-runnable suites (offscreen JS + helper unit)
#   make stage DESTDIR=/staging/root
#                — lay the package's file set out under DESTDIR:
#                  /usr/bin/oskar            (lifecycle command)
#                  /usr/lib/oskar/oskar-daemon
#                  /usr/lib/systemd/user/oskar.service
#                  /usr/share/oskar/plugin/  (runtime QML/JS/assets)
#   make install DESTDIR=  — stage into / (for Make-driven installs)
#
# User activation (plugin registration, unit enable) is deliberately NOT
# here: package() writes only files; activation is the explicit, idempotent
# user action `oskar setup`.

DESTDIR ?=

# The helper is built for the host triple into daemon/target, and staged from
# exactly there, whatever CARGO_TARGET_DIR, CARGO_BUILD_TARGET or a cargo
# config names: the same rule as install.sh. A shell fragment that sets
# $$host, asked from daemon/ as cargo is, or fails the recipe.
RESOLVE_HOST = host=$$(cd daemon && rustc -vV | sed -n 's/^host: //p'); \
	[ -n "$$host" ] || { echo "make: rustc did not report the host target; nothing was built or staged" >&2; exit 1; }

PLUGIN_RUNTIME := Panel.qml BarWidget.qml Keyboard.qml HelperLink.qml HelperPresence.qml PasteChords.qml PrivateSaves.qml PrivateSaves.js ClipboardHost.qml HoldMenu.qml KeyboardLayout.js \
	KeyboardSession.js ModifierReducer.js Config.js Theme.qml \
	CursorPolicy.js CursorPolicy.qml DockedRelayout.qml LayoutDevices.js SettleGuard.js SeatMotion.js SeatFollow.js \
	EmojiPage.qml EmojiPage.js EmojiCatalog.js EmojiCatalogData1.js EmojiCatalogData2.js EmojiCatalogData3.js TextGlyphs.js \
	LanguageControl.js HoldColumn.js SocketWatch.js Dwell.js DwellTrigger.qml \
	InputProfile.js HintLine.js CapPress.js ReadLane.js BoundedRead.qml \
	UiStrings.js \
	ClipboardPaste.js Dictation.js DictationHost.qml HoverTooltip.qml ChromeChip.qml KeyClickSound.qml \
	ChordAcks.js HelperReplies.js ShareQueue.js PasteChords.js GapsNudge.js \
	SettingsPopover.qml SettingsColorRow.qml SettingsColorEditor.qml \
	SettingsConfirmChip.qml SettingsResetChip.qml DragLine.qml \
	SettingsLayer.qml SettingsFacade.qml SettingsSurfaces.qml OverlayState.js SettingsPlacement.js Placement.js manifest.json

.PHONY: build check stage install

build:
	@$(RESOLVE_HOST); set -ex; cd daemon; unset CARGO_BUILD_TARGET; \
	cargo build --locked --release \
		--manifest-path "$(CURDIR)/daemon/Cargo.toml" \
		--target-dir "$(CURDIR)/daemon/target" --target "$$host"

# The suites' own `cargo test` takes its target from the environment, which
# outranks a cargo config.
check: build
	@$(RESOLVE_HOST); set -x; \
	CARGO_BUILD_TARGET="$$host" CARGO_TARGET_DIR="$(CURDIR)/daemon/target" \
		./tools/run-tests.sh

# The packaged unit differs from the source-install unit in exactly one
# line: ExecStart points at the packaged helper instead of %h/.local.
# The transform lives here so systemd/oskar.service stays the one
# reviewed source.
stage: build
	install -Dm755 bin/oskar "$(DESTDIR)/usr/bin/oskar"
	@$(RESOLVE_HOST); set -x; \
	install -Dm755 "daemon/target/$$host/release/oskar-daemon" \
		"$(DESTDIR)/usr/lib/oskar/oskar-daemon"
	install -Dm644 systemd/oskar.service \
		"$(DESTDIR)/usr/lib/systemd/user/oskar.service.tmp"
	sed 's|^ExecStart=.*|ExecStart=/usr/lib/oskar/oskar-daemon|' \
		"$(DESTDIR)/usr/lib/systemd/user/oskar.service.tmp" \
		> "$(DESTDIR)/usr/lib/systemd/user/oskar.service"
	rm "$(DESTDIR)/usr/lib/systemd/user/oskar.service.tmp"
	@# Runtime plugin payload: symlink-free, dev files excluded — the same
	@# set a published checkout validates against.
	set -e; for f in $(PLUGIN_RUNTIME); do \
		install -Dm644 "$$f" "$(DESTDIR)/usr/share/oskar/plugin/$$f"; done
	install -Dm644 LICENSE "$(DESTDIR)/usr/share/licenses/oskar/LICENSE"
	install -Dm644 third_party/emoji/LICENSE \
		"$(DESTDIR)/usr/share/licenses/oskar/emoji-data-LICENSE"
	install -Dm644 -t "$(DESTDIR)/usr/share/oskar/plugin/assets" assets/*.svg

install: stage
	@echo "staged into DESTDIR='$(DESTDIR)' (no system paths touched)"
