# Changelog

User-facing changes. The reasons behind them are in
[docs/decisions.md](docs/decisions.md).

## 0.4.6

### Fixed

- **Fail-closed clipboard MIME checks & NUL rejection**: `READ_SCRIPT` and `COUNT_SCRIPT` in `ClipboardPaste.js` now fail closed (exit 4, printing nothing) whenever `wl-paste --list-types` fails, match `x-kde-passwordManagerHint` in pure bash (no `grep`/pipe, immune to `pipefail` + SIGPIPE on large MIME listings), buffer the capped stream in memory via `base64` and reject any embedded NUL byte (exit 5), and accept snapshots up to exactly 64 KiB inclusive (`head -c 65537` + `> 65536`).
- **Clipboard watcher binding**: `ClipboardHost.qml` restarts `clipboardWatch` via a reactive `watchRestarting` gate instead of imperatively writing `running`, preserving the `root.opened` binding so the watcher always stops when the panel closes after recovering from a missing `wl-paste` (covered by `tests/quick/clipboard-host.qml`).
- **Makefile, CLI & uninstall lifecycle**: `Makefile` (`build`, `stage`, `check`) now pins Cargo's `--target-dir` and host triple via `rustc -vV` just like `install.sh`; `bin/oskar` strictly validates the fixed install record before trusting or rewriting it, adds `oskar record lookup`, fixes `setup` help text (warns and exits 0), reports missing `socat` in `oskar status` cleanly, and avoids unbound variables in `oskar doctor` without `hyprctl`; `uninstall.sh` handles valid systemd `ExecStart =` whitespace and backslash line continuations and resolves ownership via the install record when `~/.local/bin/oskar` was already deleted.
- **Disclosures & security documentation**: tightened `README.md`, `SECURITY.md`, and `docs/disclosure-map.md` (159 unique text-anchored citations) to document `wl-paste --watch` transfer semantics, exit 3 vs exit 4/5 fail-closed behavior, bounded `PrivateSaves` temp sweeping, read-only `/sys/class/input` + `/run/udev/data` metadata reads, and exceptional stuck-key journal logging.

## 0.4.5

### Fixed

- **Prevented save-echo lost updates on `config.json` and `state.json`**: `PrivateSaves.js` now coordinates `FileView` reloads with pending saves so rapid edits (and programmatic state saves) are never overwritten in memory or on disk by a delayed echo of an earlier save, while preserving malformed-file stand-off (§114), gating pre-load saves until the initial read settles, accepting genuine external edits/reverts (and clearing the failure notice once live and disk agree), and re-attaching `FileView`'s watcher immediately after creating a previously missing file.
- **Bounded save process execution**: wrapped `PrivateSaves.qml`'s writer and both `0700` directory makers in a single `BoundedProcess` runner (`timeout -k 2 10` plus 15 s SIGTERM / 500 ms SIGKILL backstop and sync/async spawn-failure settling), covered by 30 pure-JS tests and 27 new Qt Quick Tests (`tests/quick/private-saves.qml`).

### Changed

- **Text-anchored disclosure map**: converted all 151 citations in `docs/disclosure-map.md` from line numbers to unique text anchors verified by `tools/disclosure-map-check.sh` (with `--lines` and `--map`, plus 21 self-tests in `tools/package-check.sh`).

## 0.4.4

### Changed

- **Deepened panel hosts (`HelperPresence.qml` and `DockedRelayout.qml`)**: extracted helper-unit presence probing (with startup grace, watchdog, and `Retry` command) and the docked `general:gaps_out` relayout nudge (with bounded SIGTERM → SIGKILL escalation that waits for retiring child exits before advancing) out of `Panel.qml` into standalone offscreen-tested QML modules.
- **Emoji pick coordinator & overlay decoupling**: unified emoji pick disarming and `emojiArmSeq` capture in `SettingsSurfaces.beginEmojiPick()`, moved `customEditorClosesFirst` / `hexEditRelease` rules into `OverlayState.js` so it no longer imports `Config.js`, and dropped redundant `EmojiPage` bindings in `Panel.qml`.

### Fixed

- **Custom panel contrast & theme regression net**: `Config.typingKeyStep` now steps lift toward the panel background using the active hover mix from `Theme.qml` when lifted typing keys would fail readability floors (fixing low-contrast dark custom panels on light themes and mid-grey custom panels), backed by 181 offscreen `Theme.qml` contrast tests.
- **Floating drag & cross-monitor handoff**: moved the pointer monitor probe in `Panel.qml` onto `BoundedRead` (bounded timeout, superseded redrive, drag save on failure), switched `mergedGeometryState` to copy-and-patch so new state fields are never dropped, and added a `handingOff` guard so cross-monitor drag handoffs do not snap back to the old screen center.
- **Malformed config guard & setup lifecycle**: `SettingsFacade.chooseSizePreset` now refuses writes while `config.json` has a parse error, active-session source `oskar setup` restarts `oskar.service` once instead of twice, and `BoundedRead.qml` settles asynchronous stillborn spawns so superseded requests always redrive.
- **Canary & packaging safety**: `tools/integration/panel_canary.py` derives its QML warning filename matcher directly from `Makefile`'s `PLUGIN_RUNTIME` list (verified by `tools/package-check.sh`), preventing newly added plugin files from slipping past canary warning checks.

## 0.4.3

### Fixed

- **Installer & CLI build/upgrade hardening**: `install.sh` now runs `rustc` and `cargo build` from `daemon/`, unsets `CARGO_BUILD_TARGET`, pins `--target-dir` and `--target` to the host triple (failing closed if `rustc` cannot report it), so ambient Cargo environment variables or `.cargo/config.toml` settings can never silently install a stale helper binary; reports helper outcome over an inherited file descriptor (`OSKAR_HELPER_OUTCOME_FD`) with closed-FD and `SIGPIPE` isolation instead of a path variable; `oskar upgrade` defers the helper restart in `install.sh` so active-session source upgrades restart `oskar.service` once instead of twice; `oskar setup` warns clearly (while exiting 0) when keeping an existing helper without `cargo` or `--prebuilt`; legacy `$XDG_STATE_HOME/oskar/install-record` migration strictly validates raw lines (no NUL bytes, no tab-collapsing, 64-hex `file` digests) before migrating or removing.
- **Emoji search & hotplug recovery**: moved `emojiArmSeq` into `OverlayState.js` and carried the captured arm generation on every queued emoji pick so a late pick settlement never disarms or closes a freshly re-armed search; added a bounded `follow_udev` recheck (up to 8 × 250 ms) in `daemon/src/hyprland.rs` using `seat::keyboard_inventory` so a hotplugged physical keyboard transiently rejected while udev writes its database is announced again once udev settles.
- **Release consistency verification**: `tools/check-release.sh` now derives the prebuilt pin from the pushed tag (`v$pkgver:prebuilt.sha256`), verifies SHA256 digests for all four release assets (`tar.gz`, `.sha256`, `PKGBUILD`, `oskar.install`), fetches release notes and assets independently, and exits `2` on `INCOMPLETE` (`0` PASS, `1` FAIL).

## 0.4.2

### Fixed

- **Hotplug & NumLock safety in the helper**: added a sysfs libinput group fallback so a hotplugged mouse's keyboard node arriving before udev describes it is still rejected; added `Mod2` (NumLock) probing so keypad-typed digits (such as Armenian `am(eastern)`) are never overwritten by the reserved symbol catalogue; enabled `panic = "abort"` in `daemon/Cargo.toml` with `LimitCORE=0` in `systemd/oskar.service` so any worker panic triggers a clean systemd restart without core dumps.
- **Press, hold & dwell reliability**: plain US digit keys now repeat directly instead of opening duplicate empty hold strips; `Keyboard.qml` ignores `onEntered` while a button is held so drifting back onto a held modifier cannot strand it; clicking a toggle or command cap under Dwell now latches leave-before-rearm (`CapPress.latchToggle`) so parked clicks never double-fire.
- **Emoji search continuity**: picking an emoji from search results now keeps the query and filtered grid in place so the tile under the pointer does not shift under a follow-up click (Escape and a fresh open still clear the query).
- **Packaging & upgrade lifecycle**: `tools/decisions-check.sh` works without `.git` so `makepkg --check` builds cleanly from a source archive (and CI now verifies it); `tools/make-release-assets.sh` and `tools/check-release.sh` build and verify all four release assets (`tar.gz`, `.sha256`, `PKGBUILD`, `oskar.install`); `oskar upgrade` now reports when a source install kept an older helper (no `cargo` / `--prebuilt`) and exits 1; `install.sh` ends with an explicit `omarchy restart shell` reminder.
- **Documentation & disclosures**: updated `README.md` (known limits, Omarchy Lua overlay rule, comparison table, refreshed test counts), `SECURITY.md` (private GitHub Security Advisories reporting and LLM-audit clarity), `docs/decisions.md`, `docs/orientation.md`, `docs/package-notes.md`, and `docs/disclosure-map.md`.

## 0.4.1

### Security & Hardening

- **Emoji search `TextInput` construction gate (QTBUG-149610)**: `EmojiPage.qml` now creates its native `TextInput` inside a `Loader` gated on `qtClipboardSafe`, so no `QQuickTextInput` is instantiated on Qt < 6.12.1 or during asynchronous plugin loading before `/proc/self/maps` resolves. `SettingsLayer.qml` also clears the `/proc/self/maps` `FileView` path after parsing so its buffer is dropped from memory.
- **Dictation lifecycle & preload race**: `omarchy-dictation toggle` now runs via fixed argv `timeout -k 2 60 omarchy-dictation toggle` (no shell, no external `kill`), and `DictationHost.qml` queues `fileChanged` notifications arriving during the initial `FileView` preload.
- **RTL preedit & disclosures**: fixed RTL dead-key preedit cue alignment on the old-Qt fallback text, and refreshed `README.md`, `SECURITY.md`, `docs/disclosure-map.md`, and all ten screenshots for 0.4.x.

## 0.4.0

### Added

- **Optional Omarchy dictation button** in the keyboard header: detects Omarchy's configured dictation backend (from `omarchy/defaults/dictation`) without spawning any process on normal opens, shows the dictation toggle chip when available, and triggers `omarchy-dictation toggle`.
- **Dwell v2 (complete click-free operation)**: dwell typing now covers the full interface — chrome chips, the language chooser, the emoji page, Settings, hold-strip variants, and modifier latches — with a 1.5× dwell delay on chrome and anti-lockout guards on the dwell toggle and its reset chip.
- **XKB dead keys & diacritic composition**: `dead_*` keysyms resolve cleanly on keycaps and hold-strip variants (with contrast-checked dead-key ink), and emoji search composes dead accents with following letters via NFC with a visible preedit badge.
- **Custom control-key colour**: Appearance → Custom now includes a dedicated `Control key background` colour row (`control_key_background`) alongside typing keys, accent, border, and panel background, with visible `✓ Apply` and `Cancel` buttons in the colour editor.

### Changed

- **Key grid ergonomics & tonal hierarchy**: clearer tonal separation between typing, control, and landmark keys across dark, light, and high-contrast themes; bottom-row `&123` / `Fn` / emoji placement refined; AltGr legends gated on `RALT` actually mapping `ISO_Level3_Shift`; horizontal hold strip upgraded with diacritics and fitted cleanly above Row 1.
- **Emoji search click-to-focus & focus shield**: clicking Emoji Search focuses a native Qt `TextInput` (gated on the Qt ≥ 6.12.1 runtime probe) with a background input shield (`overlayBox \ shieldHole`) so moving the pointer across the screen to OSKar's keys under Hyprland `follow_mouse = 1` keeps search armed, while any background click or scroll disarms back to the previous window without closing the emoji card.
- **Touch ergonomics & compact viewports**: touch mode scales targets across the Emoji page, Settings popover, colour editor, and language menu (≥ 44 px targets, hold-to-repeat steppers, drag-safe colour plane) and clamps overlays cleanly on compact viewports.
- **Live Omarchy bar inset**: Settings and Emoji overlays read Omarchy's live `shell.bar` position, size, and hidden state so top, bottom, left, right, or hidden bars are never overlapped.
- **Settings & Emoji usability**: sticky Settings section header, improved emoji search ranking, and explicit degraded-state hints and recovery actions when the helper or clipboard tool is unavailable.

## 0.3.3

### Security

- Prebuilt helper archives are now pinned to the reviewed commit in `prebuilt.sha256`. `install.sh` snapshots the archive into a private `0700` work directory, verifies its SHA256 against `prebuilt.sha256`, and refuses to extract any modified, mismatched, or unverified archive (even under `--force`).

## 0.3.2

### Fixed

- Colour fields (`SettingsColorRow.qml` and `SettingsColorEditor.qml`) now stay read-only and non-focusable at runtime until `SettingsLayer.qml` verifies from `/proc/self/maps` that the running Quickshell process has loaded `libQt6Quick.so >= 6.12.1` (QTBUG-149610). Plugin-only upgrades on older Qt never expose writable `TextInput`s; visual colour picking, sliders and presets keep working normally.

## 0.3.1

### Fixed

- `install.sh` now enforces `qt6-declarative >= 6.12.1` via `pacman -T` on both source and `--prebuilt` install paths (as well as `oskar setup` and `oskar upgrade`), refusing before touching any file or service when Qt is older or cannot be verified, instead of warning and proceeding.

## 0.3.0

### Performance

- Opening the keyboard is roughly twice as fast: the invisible settings layer now waits until the keyboard has painted its first frame, unused Super-mark and dwell-underline items are created only where needed instead of on every key, and tooltips and the colour editor build on first use rather than at panel load. Memory use drops by ~20–25 MB compared to 0.2.5.
- Layout switches keep keycap delegates in place and stop rebuilding the hidden settings card when the UI language flips on auto; switch-to-frame time drops from ~35 ms to ~8–12 ms.
- Emoji search indexes words and tone families once at load and reuses grid tiles in place while typing; search latency drops from ~33 ms to ~5–9 ms per letter.
- Ordinary key presses no longer re-evaluate every modifier cap or copy state dynamically in JS, cutting shell CPU per key and press-to-byte latency.

### Changed

- Colour fields return to native Qt text editing (restoring undo and standard cursor/selection handling) now that `qt6-declarative` 6.12.1 fixes QTBUG-149610. OSKar's bounded paste-chord guards (`Ctrl+V`, `Shift+Insert`, no middle-click paste) remain in place, `PKGBUILD` requires `qt6-declarative>=6.12.1`, and `install.sh` warns when an older Qt is installed.
- Language, mode, paste, tone, gear and dismiss controls share one `ChromeChip` interaction model.

### Fixed

- Reserved symbols such as `×`, `≈`, `÷` and `≠` now type reliably into `kitty`. Ordinary spare punctuation keys (which carry a real level-1 symbol) are used before falling back to empty `AB11`/`AE13` slots whose `NoSymbol` base level kitty ignores.
- Killing the shell while the panel is open no longer leaves a stray `wl-paste --watch` child behind (uses `setpriv --pdeathsig TERM`; `util-linux` declared in `PKGBUILD`).
- The emoji page keeps a constant height across tabs and scrolls to the top of the usage header instead of hiding "Most frequent" off-top.
- `Caps`, `Fn`, `&123` and the emoji button stay live when the helper service is stopped, and switching language selects the active choice reliably again.

## 0.2.5

### Fixed

- A colour field no longer reads the clipboard when the clipboard changes. A Qt text field that can be edited reads the whole clipboard offer on every change to keep its paste state current, and the settings fields exist for as long as the keyboard is loaded, so a misbehaving clipboard owner could stall the shell at any time; the five colour fields are now read-only to Qt and take typing through OSKar's own handler, with the same behaviour for typing, Backspace, Delete, Cut, selection and copy. Undo in those fields goes with Qt's editing.

## 0.2.4

### Fixed

- Ctrl+V and Shift+Insert in a colour field now paste through the paste chip's bounded clipboard read, the same way a click on the chip does; Qt's own paste took the whole clipboard offer before trimming it, so a misbehaving clipboard owner could stall the shell. A middle click on a colour field no longer pastes the primary selection.

## 0.2.3

### Fixed

- The theme reads the shell palette as `Commons.Color`. qt6-declarative 6.12 ships a QtQuick `Color` type that shadows the Omarchy shell's palette singleton, so every palette colour resolved to undefined and the shell log said "Unable to assign [undefined] to QColor". Same fix as Omarchy's own plugins (basecamp/omarchy#14553).

## 0.2.2

### Fixed

- Switching between docked and floating while the panel is open now makes tiled windows reflow in both directions.
- A paste-button click into the emoji search or a colour field now says "Only text pastes here" when the clipboard holds an image or a secret, and changes nothing.
- A `#RGBA` hex colour, typed in the editor or set in `config.json`, now shows and saves as written instead of the previous colour.
- Clicking a second colour square closes the first one's unsaved draft before it opens, so Apply writes the colour you meant.
- The Custom look's frozen theme survives a shell restart, relogin or plugin update, so the first open still shows the look you froze.
- The settings steppers now move to the end of their range or the next step instead of dimming and doing nothing.
- A paste into a Wine or Proton window is no longer reported as failed because of an unrelated status reply, and a stalled share can no longer let a cancelled paste arrive late.
- A seat with no keyboard the panel can read now opens typing from the default layout instead of staying closed.
- The installer, `oskar setup --migrate-source` and `oskar teardown` refuse as root, refuse a clone registration before changing anything, and no longer leave the record out of step after a failed write.
- `oskar setup --migrate-source` refuses before moving anything when another `oskar.service` (an `/etc` override, a runtime copy) would take the packaged unit's place.
- `oskar` finds its own files when `XDG_STATE_HOME` or `XDG_CONFIG_HOME` is set only in the shell.

## 0.2.1

### Fixed

- The colour editor's check mark no longer applies while a hex or channel
  value is invalid; it used to save the last valid colour and close.
- A character typed into the emoji search now uses up a one-shot Shift,
  Ctrl, Alt or Super, as a key typed into an app does. Before, the latch
  stayed on and applied to the next key after the emoji page closed.
- Clipboard text in the paste button's preview and in the emoji search is
  shown as plain text, never read as formatting. Tooltips now use the
  Omarchy theme's own tooltip look instead of Qt's default.
- A save that was waiting when `config.json` or the state file became
  invalid no longer overwrites that file; the file is kept as you left it.
- Turning theme following back on in `config.json` while the keyboard is
  hidden now takes effect: the next time following is turned off, the
  keyboard keeps the look of that moment, not an older one.
- A paste that waits behind a slow keymap share is no longer reported as
  failed while it can still arrive.

## 0.2.0

### Changed

- **Look: Omarchy theme or Custom.** The "Follow Omarchy theme" switch is
  now a choice at the top of Appearance. With "Omarchy theme" the theme
  sets every appearance setting: both radii, all colours and the border.
  With "Custom" your own values apply, and the settings you have not
  changed keep the theme as it was.
- **If you set colours or radii before:** with `follow_theme: true` in
  `config.json` (the default) they are kept in the file but no longer
  applied. Choose "Custom" to get them back.
- The settings were redrawn with Omarchy's own controls, in four sections:
  General, Emoji page, Dwell, Appearance. The reset mark shows only where
  a reset would change something. A colour row is a square and a hex
  field; the square opens the colour editor, which now holds the theme's
  suggested colours. Enter applies a typed hex.
- The settings and the colour editor always use the Omarchy theme for
  their own look. Custom colours apply to the keyboard.
- A custom text colour also reaches the header buttons and the key edges.
  The menu of a held key takes the key background. Changing the panel
  background no longer changes the keys.
- "Accent colour" is named "Active colour": it marks what is on, such as
  a latched Shift, Caps Lock, the selected emoji tab. The `accent_color`
  key keeps its name.
- Panel radius is greyed out while docked (the docked panel is always
  square), and dwell delay while dwell typing is off.

### Added

- **Border** switch (`panel_border`). With "Omarchy theme" the panel has a
  border exactly when Hyprland draws window borders: `general:border_size`
  0 means no border. OSKar reads that value with `hyprctl getoption` when
  it loads, on each open and after a Hyprland config reload; it changes
  nothing in Hyprland.

### Fixed

- A translucent key background (`#AARRGGBB`) showed in its hex field as
  the solid colour the keys paint, and confirming the field saved the
  solid colour.

## 0.1.2

### Fixed

- Right after an install or a restart of the helper, Alt+Shift was
  ignored for ten seconds or more when pressed quickly: the caps stayed on
  the old layout while the system typed the new one. A toggle on the
  keyboard the panel reads is now followed as at any other time, a
  moment (150 ms) after the press.

## 0.1.1

The keyboard behaves as it did in 0.1.0. This release is about reading
and checking it.

- The README opens with the install. The source checkout, the pacman
  package and the prebuilt helper moved to "Other ways to install", and a
  row of links sits under the introduction.
- The test battery passes on GitHub again. It had failed there since the
  install record arrived, because the container ran it as root and one
  helper test expected a user session. Both were faults of the tests.

## 0.1.0 — the first release

The first published version: what the author has daily-driven, packaged
for other desks.

### Install channels

- `omarchy plugin add https://github.com/Vladkarok/oskar --enable`, then the
  plugin's `install.sh` for the helper. Until the helper is installed the
  panel says `oskar.service is not installed` and its Copy button hands
  over that command.
- A source checkout (`./install.sh`, `oskar setup`).
- The release tarball with its `PKGBUILD` (`makepkg -si`, `oskar setup`).
- Without a Rust toolchain: the release's prebuilt helper,
  `install.sh --prebuilt oskar-daemon-0.1.0-x86_64.tar.gz`.

### What works

- Caps follow the active keyboard layout, including non-Latin layouts:
  what is drawn is what gets typed, in native Wayland, XWayland, Wine/Proton
  and Electron windows.
- Switching languages from the panel moves the physical keyboard too, and
  the other way round. A two-layout seat toggles directly, and three or
  more layouts open a chooser. Each language is named in its own language.
- Docked mode, flush along the bottom edge and reserving that space, or
  floating mode, dragged by its bar.
- Holding a key opens its extra keymap levels as a column.
- A `?123` symbols page, with currency and punctuation on every layout.
- An emoji page with categories, recents, skin tones and search in
  English, Russian and Ukrainian. Every pick is delivered through the
  clipboard and a paste chord. The emoji page can optionally be dragged.
- Settings: mode, size preset, interface language, input profile (mouse by default,
  touch in beta, or auto; the mouse profile offers dwell-to-type), key-click
  sound, and appearance (corner radius and colours, applied live).
- Colours and geometry follow the Omarchy theme.
- `oskar setup | upgrade | status | teardown` manage the helper service and
  plugin registration.

### Fixed

- The emoji search's clear button sat under the skin-tone button.
- Settings: the Super mark row's reset button was cut off at the popover's
  edge, the reset icon drew as a stray hook in the theme's font, and the
  language row's labels overran each other on a seat with four layouts.
- `install.sh` reported the helper running before the new helper answered.
- The input profile defaults to Mouse; Auto (switch on the first touch)
  and Touch opt in, because the touch profile has met emulated hardware
  only.
- The Italian interface draft is held back until it has been proofread;
  the interface ships in English, Russian and Ukrainian.
- Summoning the panel on a second monitor no longer flashes it on the
  first one: the window maps only once the pointer's output is known.
- `oskar setup` and `oskar upgrade` take `--prebuilt <tarball>`; without
  cargo they keep the helper already installed instead of refusing, and a
  quick install-setup-upgrade sequence no longer trips the service's
  start-rate limit.
- The caps follow a layout switch made on the keyboard you type on, even
  when the compositor's current-keyboard flag sits on another device.
- The paste chip shows the kind and size of the clipboard and its text only
  while you point at it; content a password manager marks secret is never
  shown. A failed emoji pick puts the previous clipboard text back.
- `install.sh`, `uninstall.sh` and `oskar` replace, remove, move or
  switch on and off only files OSKar recorded when it wrote them and that
  are unchanged since. Anything else is left in place; `install.sh
  --force` moves it aside under a new dated name and deletes nothing. An
  install made before this release has no record and needs
  `./install.sh --force` once. `uninstall.sh` never leaves an enabled
  unit pointing at a removed helper (`uninstall.sh --force` moves what
  does not match aside), and the panel's Retry starts the service only
  when its unit is OSKar's.

