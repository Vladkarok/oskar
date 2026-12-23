# OSKar — on-screen keyboard for Omarchy

OSKar (say it "OS-car", Оскар in Cyrillic) is a mouse-driven on-screen
keyboard for Omarchy Quattro. OSKar is not Oscar — no statuettes; it's
the OSK, ar. The key caps follow the active keyboard layout, so what is
drawn is what gets typed, and the panel takes its colours and geometry
from the Omarchy theme.

<p align="center">
  <img src="assets/screenshots/hero-floating.png" alt="OSKar showcase: dark English layout with dictation mic, emoji search, and light Ukrainian layout" width="780">
</p>

**[Install](#install)** · [Configuration](#modes-and-configuration) ·
[Known problems](#known-problems) · [Troubleshooting](#troubleshooting) ·
[What OSKar changes on your system](#what-oskar-changes-on-your-system)

## Install

OSKar needs Omarchy (its shell hosts the panel, with `qt6-declarative`
6.12.1 or newer) and, for the helper,
either a Rust toolchain to build it once (`omarchy pkg add rust`) or the
prebuilt helper from the release page (see
[Without a Rust toolchain](#without-a-rust-toolchain)).

### With Omarchy's plugin manager

```sh
omarchy plugin add https://github.com/Vladkarok/oskar --enable
bash ~/.config/omarchy/plugins/io.github.vladkarok.oskar/install.sh
omarchy restart shell
```

The first command puts the keyboard's icon in the bar. Until the helper is
installed the panel says `oskar.service is not installed`, and its **Copy**
button hands over the second command. `install.sh` builds the helper,
installs it with its user unit and the `oskar` command, and starts it.

To update: `omarchy plugin update io.github.vladkarok.oskar`, then rerun
`install.sh` and `omarchy restart shell` — or run `oskar upgrade`, which
reruns `install.sh` and restarts the helper and the Omarchy shell itself
(if a source install has neither `cargo` nor a `--prebuilt` tarball,
`oskar upgrade` still restarts the shell for the new panel, reports that
the helper was not updated, and exits 1). A panel whose protocol version
is newer than its helper says it needs updating, and its Copy button
hands over the command that reinstalls it (within the same protocol
version, rerun `install.sh` or `oskar upgrade` to pick up helper fixes).
To remove everything but your settings:

```sh
bash ~/.config/omarchy/plugins/io.github.vladkarok.oskar/uninstall.sh
omarchy plugin remove io.github.vladkarok.oskar
```

`uninstall.sh` removes only the files the install record proves
unchanged, and keeps the helper while a unit you edited still runs it, so
no enabled service is left pointing at a missing program. `uninstall.sh
--force` finishes anyway by moving the files that do not match the
record aside under a dated name; it deletes nothing of yours.

A source checkout, the release's pacman package and the prebuilt helper
are under [Other ways to install](#other-ways-to-install).

## Screenshots

| | |
|---|---|
| <img src="assets/screenshots/hero-docked.png" width="480" alt="Docked mode"> <br>**Docked** — flush along the bottom edge, full width | <img src="assets/screenshots/layout-ukrainian.png" width="480" alt="Ukrainian layout"> <br>**Caps follow the seat** — Ukrainian drawn and named Українська |
| <img src="assets/screenshots/language-menu.png" width="480" alt="Language chooser with endonyms"> <br>**Languages named in their own language** — English, Українська, Italiano; picking one moves the whole seat | <img src="assets/screenshots/hold-column-ukrainian.png" width="480" alt="Hold strip on a Ukrainian key"> <br>**Hold a key** — its extra levels open in a horizontal strip above the key |
| <img src="assets/screenshots/symbols-ukrainian.png" width="480" alt="Symbols page"> <br>**&123 symbols** — currency and punctuation on every layout | <img src="assets/screenshots/emoji-page.png" width="480" alt="Emoji page"> <br>**Emoji page** — categories, recents, the panel's own grid |
| <img src="assets/screenshots/emoji-search.png" width="480" alt="Emoji search"> <br>**Emoji search** — click to focus, type with physical or on-screen keys (with dead-key compose) | <img src="assets/screenshots/settings.png" width="480" alt="Settings popover"> <br>**Settings** — section tabs, mode, size, language, input profile, Dwell v2 |
| <img src="assets/screenshots/appearance-theme.png" width="480" alt="Appearance editor with a custom colour theme"> <br>**Appearance** — typing & control colours, radii and border, applied live | |

## Modes and configuration

The panel has two geometries. **Docked** (the default on first run) sits
flush along the bottom edge at full width and reserves that space through
the layer-shell exclusive zone, so windows opened while it is up avoid it. Windows
already tiled when it opens are moved by a `gaps_out` nudge that Omarchy's Lua
config refuses (see "What OSKar changes"), so on such a host they may keep
their bottoms behind the strip at scale 2. A
fullscreen window ignores exclusive zones and is overlaid instead. **Floating**
reserves nothing and is dragged by its bar. Mode is chosen in Settings or with the header's mode chip.

Maintained defaults ship in `Config.js`. Deliberate user choices are sparse in
`$XDG_CONFIG_HOME/oskar/config.json`; floating geometry is separate in
`$XDG_STATE_HOME/oskar/state.json`. Both files reload on change without
polling and GUI writes replace them atomically. Invalid external text stays
untouched while the panel keeps the last valid runtime value.

| key | values | default |
|---|---|---|
| `mode` | `docked` \| `floating` | `docked` |
| `size_preset` | preset name | `medium` |
| `sound` | `true` \| `false` | `false` |
| `follow_theme` | `true` \| `false` | `true` |
| `emoji_close_after_pick` | `true` \| `false` | `false` |
| `emoji_drag` | `true` \| `false` | `false` — the page opens centred and still; on, it grows a drag strip and its position is remembered |
| `emoji_page_size` | `medium` \| `large` \| `x-large` | `medium` |
| `super_mark` | `word` \| `omarchy` \| `windows` \| `macos` \| `penguin` | `word` |
| `dwell_enabled` | `true` \| `false` | `false` |
| `dwell_delay_ms` | whole milliseconds, 400–2000 | `800` |
| `ui_language` | `auto` \| `en` \| `ru` \| `uk` | `auto` |
| `input_profile` | `auto` \| `mouse` \| `touch` | `mouse` |
| `key_radius` | whole-pixel integer ≥ 0, 0–24 relative to M | `8` |
| `panel_radius` | whole-pixel integer ≥ 0 | `12` |
| `key_background` | hex colour (`#RGB`, `#RGBA`, `#RRGGBB`, `#AARRGGBB`) | `#303030` |
| `control_key_background` | hex colour (`#RGB`, `#RGBA`, `#RRGGBB`, `#AARRGGBB`) | `#252525` (derived from `key_background` and `panel_background` unless overridden) |
| `panel_background` | hex colour (`#RGB`, `#RGBA`, `#RRGGBB`, `#AARRGGBB`) | `#202020` |
| `text_color` | hex colour (`#RGB`, `#RGBA`, `#RRGGBB`, `#AARRGGBB`) | `#f5f5f5` |
| `accent_color` | hex colour (`#RGB`, `#RGBA`, `#RRGGBB`, `#AARRGGBB`) | `#7aa2f7` |
| `border_color` | hex colour (`#RGB`, `#RGBA`, `#RRGGBB`, `#AARRGGBB`) | `#5a5a5a` |
| `panel_border` | `true` \| `false` | `true`; following the theme, shown exactly when Hyprland draws window borders (`general:border_size` above 0) |

`state.json` contains the floating placement as `center` — the card centre in
output-local coordinates — or `null`, the emoji page's dragged position as
`emoji_center` (written when `emoji_drag` is on; kept across setting flips),
bounded emoji usage continuity, the emoji skin-tone selection (state, not
an override), and, while `follow_theme` is off, the theme as it was when
following stopped (`theme_snapshot`), so the custom look survives a relogin,
a shell restart or a plugin update. A `theme_snapshot` OSKar cannot read is
ignored, never an error.
Restores rederive
the top-left from that centre, clamped only enough to keep the complete card
on its output (the deterministic anchor of spec-v1.1 §4), so a saved
placement cannot jump near an edge when the preset or output changes. An
absent override follows the maintained value, so a later release can change
its default without rewriting the user's sparse file.

`sound: true` plays the freedesktop sound theme's `bell` event on each key
press through QtMultimedia — nothing is spawned per keystroke. It needs
`qt6-multimedia` and `ffmpeg`; the theme's Vorbis file is transcoded to PCM
once at startup (SoundEffect plays uncompressed WAV only), into
`$XDG_RUNTIME_DIR/oskar/keyclick.wav`. Without them the keyboard works and
stays silent.
Colours, fonts and corner radius all come from the shared Omarchy style tokens,
so switching the theme redraws the keyboard where it stands — no restart of the
shell or the plugin, and nothing on the typing path is touched. The card's
border shows when Hyprland draws window borders and hides when
`general:border_size` is 0.

`follow_theme` decides who owns the nine appearance fields in the table above
(the two radii, the six colours, `panel_border`). On, the theme answers all of
them and any of those keys in `config.json` is kept but ignored. Off, your
values apply, and every field you have not set keeps the theme as it was when
following stopped. Turning following back on hands every field to the theme
again; turning it off once more brings your values back. In the popover this
is the **Look** choice under Appearance: *Omarchy theme* hides the appearance
rows, *Custom* shows them. The popover itself always draws in the live Omarchy
theme, whatever look the keyboard has.

## Input profile (mouse and touch)

**Touch is beta.** OSKar's design centre is the mouse; the touch
profile scales targets across the keyboard, emoji page, settings
popover, colour editor and language chooser, and is usable end to end,
though it has not been tested on real touchscreen hardware yet. It is
opt-in: the default profile is Mouse, and nothing switches until you
choose Auto or Touch in Settings.

One setting, three values (**Mouse** by default; **Auto** or **Touch**
opt in):

- **Mouse** (the design centre): hover tooltips everywhere,
  **Dwell v2** (click-free typing and controls once the panel is open —
  rest on any key, hold-strip variant, modifier latch, chrome chip at
  1.5× delay, language entry, emoji tile or settings control, with
  anti-lockout guards on the dwell toggle and its reset chip), hold-a-key
  horizontal menus, press-typing with the compositor's own key repeat.
- **Touch** re-answers what a finger cannot do: a touch cannot hover,
  so dwell never arms and tooltips show on touch-and-hold
  (gear/close/paste) or stay hidden where a label already states the
  thing; fingers drift, so character caps **type on release** and
  sliding off cancels; long-press opens the same hold-strip menus
  (the mobile idiom); chrome, emoji, settings, colour-editor and
  language-menu targets scale up to comfortable touch sizes (≥ 44 px),
  steppers support hold-to-repeat, and the colour editor guards scroll
  vs drag; Space/BackSpace keep press semantics, so holding BackSpace
  repeats exactly as on a hardware keyboard, and the close cap answers
  a release like every character cap.
- **Auto** observes the pointer's source: the first touch-drawn event
  switches to the touch affordances **for that summon** (a hidden
  panel forgets), and the settings row says `Auto (touch)` while it
  stands — the manual Mouse pin is the deliberate escape. One guard
  is absolute: with **dwell enabled, auto never flips** — a chosen
  access method is not disarmed by a stray touch.

Known rough edges, named: pen input is untested (a pen receives the
touch affordances); the observation is panel-wide — a touch on one
monitor switches the caps on all of them until the panel hides. Touch
is proven against an emulated multitouch device end to end (evdev →
libinput → the compositor's wl_touch) and Qt's own touch synthesis on
the shipping Qt version; real-finger hardware has not been in our
hands yet.

## Languages

One product, four languages, each with a job:

- **QML** (the Quickshell panel) — what the panel is and where it draws.
- **JavaScript** (thirty-two pure modules beside the QML, plus three
  generated emoji-data files) — every decision
  the panel makes: what each keycap types, which modifiers a
  hold-column pick needs, how dead keys compose, how the emoji search
  ranks, how dwell and touch behave, whether the panel follows a
  layout-group change. Pure, stateless, and covered by 826 offscreen
  test cases plus 290 Qt Quick Tests and 450 install-check tests — the
  repo's main regression net.
- **Rust** (the `oskar-daemon` helper) — everything at the seat: it
  compiles and mirrors the XKB keymap, owns the virtual keyboard, and
  speaks the versioned socket protocol. 140 unit tests.
- **Python and one C file** (`tools/integration/`) — not part of the
  product: the lab harness that drives a real panel with real pointer
  events inside a throwaway VM, and a tiny Wayland client that spies on
  keymap deliveries. Development-only.

## Compatibility

- **Desktop**: Omarchy (tested against Omarchy 4.6.1 with its own
  `omarchy` package; current as of Quickshell 0.3.2, Hyprland 0.57.2
  and `qt6-declarative` 6.12.1, with live `shell.bar` inset tracking
  across top, bottom, left, right and hidden bars). Wayland only; there
  is no Xorg, GNOME or KDE host, and GTK/KDE portability is explicitly
  post-release.
- **Typed-into consumers, verified**: native Wayland clients (foot,
  kitty), XWayland windows (wine/Proton get the paced plain Ctrl+V
  paste), and Chromium-family editors (Electron receives
  supplementary-plane emoji byte-exact through the clipboard
  transaction — the one channel, §91). Other toolkits are untested.
- **Language coupling**: any number of configured XKB layouts, including
  `dead_*` keys and diacritic composition (both on keycaps/hold strips
  and via NFC compose inside emoji search); typing and the caps follow
  the compositor's layout state in both directions. The UI ships in
  English, Russian and Ukrainian, following the active layout (a
  settings override pins one); the emoji search understands English,
  Russian and Ukrainian keywords.
- **Not tested**: real-hardware sleep/wake (the lab VM cannot suspend);
  real touchscreen hardware (the touch profile is emulator- and
  Qt-synthesis-proven; see
  [Input profile](#input-profile-mouse-and-touch)).

## Known problems

1. ~~**The helper's keymap becomes the seat's.**~~ **Closed by design.** Hyprland
   re-points the seat at the typing device before forwarding input, but a client
   is only told about a keymap change when the bytes differ
   (`CWLKeyboardResource::sendKeymap`, `src/protocols/core/Seat.cpp`). The helper
   compiles the identical RMLVO the compositor uses, so switching between the
   physical keyboard and the helper is invisible to clients. The churn storm that
   motivated this (56 rebuilds a minute, 56,547 in five minutes once it fed back)
   only happened because the old keymaps differed. Remaining work is proof, not
   design: the nested-session harness bounds compositor rebuilds by threshold,
   and the claim still needs daily-use confirmation.
2. ~~**The compiled keymap is incomplete.**~~ **Closed.** The `configure` command
   carries rules, model, layouts, variants, options and a keymap file, and the
   panel sends it with the full set read from the compositor.
3. **Device selection is imperfect.** The helper serves the seat's facts
   over its socket — every keyboard with its layouts and live group, which
   devices it positively identifies as physical, and a pushed event whenever
   a keyboard's group moves or the device set changes — and the panel reads
   layouts from the most convincing typed keyboard among them: the
   compositor's active-keyboard flag (`main`, the seat's current keyboard) if
   a filtered device holds it; else a filtered keyboard that moved by itself
   (a toggle such as Alt+Shift moves only the keyboard it was pressed on:
   one keyboard moved, nothing else moved within 150 ms of it, and the
   panel's own click did not move it); else the keyboard learned that way
   before; else layout progress. That second tier is what keeps the caps
   right when an input method such as fcitx5 holds `main` for good. With no
   positive evidence the language button does nothing rather than guess.
   What remains, in plain words:
   - With two real keyboards, the caps show the group of the keyboard you
     toggled last. Typing on the other one types its own group, which may
     differ, until you press the language button: it moves both keyboards to
     one group.
   - Two keyboards toggled within the same instant (150 ms) read as one
     burst; the panel then falls back to the group it remembers.
   - A keyboard holding the compositor's current-keyboard flag outranks a
     keyboard that moved by itself.
   - A script that moves one idle keyboard alone is followed as if you had
     switched on it.
   - In the first ten seconds after the helper restarts (the settle
     window), a toggle on the keyboard the panel already reads is followed
     as usual. A toggle on another keyboard, or any toggle made after you
     pressed the language button in those seconds, is followed only once
     it has stayed for a second, and each press of the button starts the
     ten seconds again.
   - Hotplug and mouse media keys can move the flag until the next physical
     keypress, and tied-at-zero devices are assumed to share the seat's
     RMLVO.

   The root cause is upstream: layout state lives per device (including
   power buttons and gaming mice), and nothing announces a change of the
   seat's current keyboard.
4. ~~**Held keys are tracked per connection**~~ **Closed.** The device is
   shared, so held keys carry per-connection claims: the press belongs to the
   first claim, the release to the last, a release from a connection that
   never claimed the code is refused, a tap cannot lift another connection's
   hold, and a disconnect releases only that connection's claims (smoke
   covered, including two clients sharing one hold).

5. ~~**Multi-monitor summon flash.**~~ **Closed.** The panel's windows map
   only once the summon has resolved the pointer's output, so the first
   frame is on the right monitor; a probe that never answers shows the
   panel where it was after a short fallback. The lab's summon-output leg
   pins it with a headless second output.
6. **NumLock or Caps Lock can switch off in the focused app.** The
   helper's virtual keyboard reports no lock state. On stock Hyprland,
   when it becomes the seat's keyboard (a Shift click, a layout follow,
   or the keymap the helper sends when it starts or the layouts change),
   the focused app is told NumLock and Caps Lock are off while the
   physical keyboard's lights stay on; the next physical lock press puts
   it right. Reporting the physical keyboard's locks instead would be
   worse: Hyprland keeps a virtual keyboard's last locks and adds them to
   every window it focuses, so a lock you switched off would come back
   on (decisions §118). The cause is Hyprland's seat-keyboard handling;
   this stays a known limitation.
7. **Omarchy menus and popups share the `Overlay` layer.** Omarchy's
   launcher menu and network popup map a full-screen dismiss scrim on
   the same `Overlay` layer as OSKar. When OSKar was already open
   *before* the menu or popup opens, the scrim sits above OSKar and a
   click on a key dismisses the menu; opening OSKar *after* the menu
   places OSKar on top so typing lands directly in the menu's search
   field. If you want OSKar above them in either order, add an optional
   Omarchy Lua layer rule in your Hyprland config:
   `hl.layer_rule({ match = { namespace = "^io[.]github[.]vladkarok[.]oskar.*$" }, order = -1 })`
   (tested via `hyprctl eval` on Hyprland 0.57.2 / Omarchy 4.0: the
   menu and network popup survive clicks on OSKar and OSKar's Settings
   stay above the keyboard; note that `order = -1` also places OSKar
   above other default-order `Overlay` surfaces such as polkit or
   shutdown prompts).
8. **Lock screen (`hyprlock`).** OSKar intentionally does not set
   `above_lock`, so it is not available on the lock screen.
9. **Overlapping finger presses under Touch.** The touch profile tracks
   one active press at a time; touching a second key before releasing
   the first can cancel or drop the earlier letter.
10. **Removing a plugin-manager install.** Run
    `bash ~/.config/omarchy/plugins/io.github.vladkarok.oskar/uninstall.sh`
    *before* `omarchy plugin remove io.github.vladkarok.oskar`: removing
    the plugin first deletes `uninstall.sh` while leaving the helper
    unit and binary behind.

## Troubleshooting

Run `oskar doctor` — it checks the service, socket and protocol,
registration, the keymap share, keycap-fallback journal lines, layouts
and theme dependencies, and names the one fix to try for each failure
(exit 0 is healthy).

## Other ways to install

### From a source checkout

```sh
git clone https://github.com/Vladkarok/oskar.git oskar && cd oskar
./install.sh           # builds the helper, installs it + its unit + the
                       # oskar command, enables and starts the service
oskar setup            # registers the checkout under the stable plugin id,
                       # enables the plugin in Omarchy, re-checks the service
omarchy restart shell  # the running shell only picks up a newly registered
                       # plugin at restart (or log out and back in)
```

After updating the checkout, rerun `./install.sh` (or `oskar upgrade`, which
reruns it and also restarts the helper and the Omarchy shell): the panel and the helper share a protocol
version, and a panel updated without its helper says so rather than
typing nothing.

### From a release, with pacman

Each release carries a `PKGBUILD` and `oskar.install`: download both
with the release tarball, run `makepkg -si`, then `oskar setup` and
`omarchy restart shell`. The package installs files only; `oskar setup`
activates them. An AUR package follows when AUR account registration
reopens.

To remove the package, run `/usr/bin/oskar teardown` first, and only
while the package is the active install (not a plugin-manager clone or a
source checkout), then `sudo pacman -R oskar`. The note pacman prints
during removal comes too late for this: `/usr/bin/oskar` goes with the
package.

### Without a Rust toolchain

Each release also carries `oskar-daemon-<version>-x86_64.tar.gz` (the
helper, its unit and the `oskar` command) with its SHA256 pinned in this
commit's `prebuilt.sha256`. Any `install.sh` above verifies the archive's
SHA256 against `prebuilt.sha256` before extracting anything, and refuses
any modified or mismatched archive:

```sh
bash install.sh --prebuilt ~/Downloads/oskar-daemon-0.4.5-x86_64.tar.gz
```

`install.sh` writes three files outside the checkout: the user unit
`~/.config/systemd/user/oskar.service`, the helper
`~/.local/libexec/oskar-daemon` and the command `~/.local/bin/oskar`.
It notes what it wrote in an install record
(`~/.local/state/oskar/install-record`). OSKar replaces or removes one
of these files only when the record lists it and it is unchanged since
OSKar wrote it, so a file you edited or one that belongs to something
else stays as it is. If the install finds such a file, it stops and
names it. `--force` moves it aside under a dated name and then
installs; nothing is deleted. An install made by an OSKar version older
than the install record has no record yet, so it needs `--force` once.
Another checkout's install is taken over without it. `uninstall.sh` and
`oskar setup --migrate-source` follow the same rule, and `oskar` starts,
restarts, enables or stops `oskar.service` only when the unit systemd
runs is the oskar package's or the recorded one. Switching it off removes
only the enablement links that point at OSKar's own unit, and
`install.sh` will not shadow another program's `oskar.service` without
`--force`.

A matching tarball placed beside `install.sh` is picked up without the
flag (and still verified against `prebuilt.sha256` before extraction), and
`oskar setup --prebuilt <tarball>` / `oskar upgrade --prebuilt <tarball>`
thread it through the lifecycle command. Without cargo and without a
tarball, a rerun keeps the helper already installed and says how to
update it. Any archive whose SHA256 does not match `prebuilt.sha256` is
refused before extraction.

The panel can be toggled from a keybinding too:

```sh
omarchy-shell shell toggle io.github.vladkarok.oskar
```

`oskar setup` is idempotent (on a source install with neither `cargo`
nor `--prebuilt <tarball>`, it registers and enables the panel, keeps
the existing helper, and warns how to update it if the panel reports a
version mismatch) and also owns `status` and `teardown`.
`teardown` deactivates: it disables the plugin in Omarchy, stops OSKar's
unit and removes its enablement links, and unlinks the registration when
it points at OSKar's payload. It deletes no file: config, state, the
installed files and the install record stay (`uninstall.sh` removes a
source install's files).

`install.sh` has no hand-typed equivalent. Files installed by hand are
missing from the install record, so `oskar`, the panel's Retry and
`uninstall.sh` leave them alone until `./install.sh --force` adopts them
once.

The panel alone can be enabled with `omarchy plugin enable io.github.vladkarok.oskar`.

## Security posture

One sentence: OSKar is a **same-user** tool. What it keeps lives in
your `/run/user/<uid>/oskar/`, `~/.config/oskar/` and
`~/.local/state/oskar/`, plus the three installed files and the install
record listed below; a directory OSKar creates is `0700` and its files
`0600`, a directory that already exists keeps its mode, and parents such
as `~/.local/state` are created with your umask. The daemon runs as your
user without privileges, and the control socket is connectable only by
processes running as you — other users on the machine cannot inject
keystrokes or read your keymap.

Honest edges: root can do what root always can (no same-user tool
draws that line); the daemon trusts its same-user callers on a line
protocol (the same-user trust boundary is documented in
SECURITY.md); there is no network listener, no telemetry, no accounts — the
vision document calls the product a system utility and means it.

## What OSKar changes on your system

Everything OSKar changes outside its own directories, and what it puts
back. This list is the contract: a change that is not here is a bug.

- **Installed files.** A source install writes three files outside the
  checkout: the user unit `~/.config/systemd/user/oskar.service`, the
  helper `~/.local/libexec/oskar-daemon` and the command
  `~/.local/bin/oskar`, and lists them in
  `~/.local/state/oskar/install-record`. It replaces or removes only
  files that record lists unchanged (see
  [Other ways to install](#other-ways-to-install)). `oskar setup`
  registers the plugin under `~/.config/omarchy/plugins/` (a link to the
  checkout or the package's copy), enables it with `omarchy plugin
  enable`, and enables `oskar.service`, which adds systemd's link under
  `~/.config/systemd/user/`. The pacman package itself installs under
  `/usr` only.
- **Settings and state.** `~/.config/oskar/config.json` holds the
  settings you changed. `~/.local/state/oskar/state.json` holds the
  panel's placement, emoji usage, skin tone and last layout, and is
  written without any action of yours: after an emoji pick, when you
  move the panel or the emoji page, and when the helper acknowledges a
  layout group or names a keyboard the panel has not remembered yet. A
  directory OSKar creates is `0700`, each file `0600`; a directory that
  already exists keeps its mode, and its parents are created with your
  umask. A file that does not parse is never overwritten: the panel
  shows the error and keeps the last valid values. A file that is a
  symlink (a dotfile manager's) is written through: the link stays, and
  its target is replaced by a new file with mode `0600` (hard links to
  the old target no longer share it); before creating the temp file, the
  writer (bounded by `timeout -k 2 10`) sweeps any stale `.oskar-save.*`
  temp file of its own older than a minute in that target directory. Keys OSKar does not know are kept,
  up to 64 KiB of them; a file carrying more is treated as unparseable.
- **Runtime files.** `$XDG_RUNTIME_DIR/oskar/` holds the control socket,
  the keymap the helper publishes (`keymap.xkb`), the record of your own
  `kb_file` (`user-keymap-source`) and, with the click sound on,
  `keyclick.wav`. The directory goes away when your last session ends.
- **What the panel reads.** While the panel is open, `wl-paste --watch
  echo .` notifies it on clipboard changes (note: `wl-paste --watch`
  asks the owning app for the selection on every change into a pipe that
  neither `wl-paste` nor `echo` reads, so the bytes never reach OSKar,
  though a one-shot clipboard offer can be consumed even when marked
  secret). On each change the panel reads the clipboard's type list and,
  for ordinary text, streams up to 64 KiB + 1 byte through `wc` (without
  storing the text) for the paste chip,
  which shows only the kind and the number of characters ("Paste text ·
  24 characters"). The text itself is read only while you point at the
  paste chip (or hold it, on touch), shown in its tooltip and dropped when
  you move away; at the moment you paste into OSKar's own fields (the
  emoji search, a colour field); and during an emoji pick: once before
  publishing, to be able to put it back if the pick fails; up to five
  times to verify that its own publish landed; and, if the pick fails,
  once more to decide whether to put the previous text back. The text
  read before publishing is held only until the pick settles; what the
  other pick reads return is compared and not kept. Every read (and the
  character-count probe) checks the type list before and after reading
  and fails closed (printing nothing: hiding the chip count or refusing
  paste/snapshot) if either listing fails or the payload contains NUL
  bytes; if either check reports content marked secret by a password
  manager (the `x-kde-passwordManagerHint` type), nothing is read or
  kept, and the chip says "Hidden content" while still pasting it into
  the focused app by the paste chord. OSKar's own fields
  (the emoji search, a colour field) take text only: a click there with
  hidden content or an image on the clipboard shows "Only text pastes
  here" and reads nothing. Ctrl+V and Shift+Insert in OSKar's text fields
  (colour fields and the emoji search `TextInput`) are routed to the chip's
  bounded read, and a middle click there pastes nothing; standard text
  selection and Copy/Cut in those fields follow Qt's normal clipboard
  behaviour. Only content
  offered with that type is recognised as secret, and a secret that appears and is replaced again
  between the two checks of a single read could be read. Once, when the
  overlay layer loads, the panel reads its own `/proc/self/maps` to check
  that the loaded `libQt6Quick.so` is 6.12.1 or newer (QTBUG-149610); the
  text is parsed in memory and then dropped, only the yes/no answer is
  kept, and nothing from it is written or sent anywhere. Until that
  check passes, the colour fields stay read-only and the emoji search
  creates no Qt text field at all: on older Qt it still takes the
  on-screen and physical keys, without native caret editing. From the panel's first
  paint until the shell exits, it also watches
  `$XDG_CONFIG_HOME/omarchy/defaults/dictation` (or
  `~/.config/omarchy/defaults/dictation`) and checks with `command -v` whether
  `omarchy-dictation`, its adapter, and the named backend are on `PATH` — on
  first load, when that file changes, or after a failed dictation toggle — so
  the optional dictation button appears only when a dictation backend is
  installed and steady-state re-opens spawn no processes. The panel also
  makes read-only status queries (`hyprctl cursorpos`, `hyprctl -j
  getoption general:border_size`, `systemctl --user show oskar.service`),
  and the helper reads keyboard metadata under `/sys/class/input` and
  `/run/udev/data` to skip pseudo-devices (when releasing a stuck key
  held past the safety cap or on shutdown, the helper also logs the
  released Linux key codes to its user journal).
- **The clipboard.** An emoji pick goes through the clipboard: the emoji
  replaces what the clipboard held, and a delivered pick leaves it there.
  A pick that fails puts back what was there before, as plain text, only
  if it was text of up to 64 KiB that the pick could read and a read
  right before shows the clipboard still holds the pick; if anything else
  was copied during the pick, that stays. Known limit: something copied
  in the moment between that read and the put-back is replaced. An
  image, other non-text content, or content marked secret is not put
  back; the clipboard then keeps the emoji. The emoji
  page says that a pick replaces the clipboard. What OSKar puts on the
  clipboard stays there after the shell restarts or the plugin is
  disabled, until something else is copied. The **Copy** button of the
  "not installed" and "needs updating" notices writes the install command
  (plus `&& omarchy-restart-shell` when updating) to the clipboard when you
  click it, or, with dwell on, when the pointer rests on it; that copy
  belongs to the shell and is gone when the shell exits.
- **`input:kb_file` (Hyprland, runtime only).** As soon as the shell
  loads the plugin and the helper answers — whether or not the panel is
  open — the panel asks the helper to point `input:kb_file` at its
  published keymap, so every keyboard on the seat compiles the keymap the
  helper types with. That keymap is your own (your layouts, or your own
  `kb_file`) with OSKar's reserved symbol block added on levels five to
  eight (the Level5 modifier) of the digit row `AE01`–`AE12`, then as
  needed of `AD11`, `AD12`, `AC10`, `AC11`, `AB08`–`AB10`, `TLDE`, `BKSL`
  and `LSGT`, and of `AB11` and `AE13` where your keymap leaves them
  free. A position is used only when your layouts put nothing above
  level four on it and it does not change with Lock, NumLock, Control,
  Alt or Super; if any of your keys already reaches level five, only
  the free positions are used. Without the shared keymap, applications
  switch layout on
  every focus change (decisions §35). Your own `kb_file`, if you set one,
  is recorded verbatim, even when the file it names is missing. Your value
  (or none) is put back when the helper stops — `systemctl stop`, `oskar
  upgrade`, logout — and when the shell running the panel exits cleanly.
  A config reload (`hyprctl reload`, a theme change) also resets it to
  your config's value, and the panel then shares the keymap again. The
  helper does not take over a relative `kb_file`, because it could not
  put it back: the panel then shows that layout sync failed, and typing
  still works. Known limit: while OSKar runs, the global `kb_file` also
  applies to keyboards that have their own layout in a `device` section,
  so per-device keymaps are overridden.
- **`general:gaps_out` (Hyprland, docked mode only).** When the docked
  panel appears, when it closes, and when the open panel switches between
  docked and floating, OSKar raises the first number of
  `gaps_out` by one and writes your exact value back about 60 ms later
  (plus four `hyprctl` calls), so Hyprland moves already-tiled windows
  around the panel. Every write is checked by reading the value back.
  It uses `hyprctl keyword`, which Omarchy's Lua config refuses: there
  it is a no-op. A value in a form OSKar does not recognise is left
  alone. If writing the value back fails twice, the journal names the
  original value. A shell killed inside that window leaves the first
  number one higher until a config reload.
- **`cursor:hide_on_key_press` (Hyprland, runtime only).** Turned off
  while the panel is open, so the pointer does not vanish while you
  click keys, and set back to your value when it closes. A config
  reload also restores it.
- **Layouts.** The panel's language button moves the keyboards OSKar
  positively identifies as physical and that share the reading
  keyboard's layout list, together, to the chosen layout.
- **Clicks while the emoji search is armed.** While you type into the
  emoji search, OSKar's overlay covers the screen outside the keyboard
  and the emoji page, so moving the pointer across does not hand focus
  back to the window underneath (`follow_mouse = 1`). The first click
  (any button) or wheel scroll on that background goes to OSKar, not to
  the window: it disarms the search and returns keyboard focus to the
  window you were in, and the emoji page stays open.
- **Buttons that run something.** The dependency banner's **Install
  package** button opens a terminal that runs `omarchy pkg add hyprland`
  when you click it. **Retry** starts `oskar.service` through `oskar
  start`, which starts it only when the unit systemd resolves is
  OSKar's. When Omarchy's configured dictation backend is installed,
  the header's microphone button runs `omarchy-dictation toggle`, handing
  off to Omarchy's dictation wrapper and configured backend (which manage
  their own lock file, microphone capture, and transcript insertion — for
  example, the Hex adapter writes the transcript through the clipboard).
  OSKar runs it as `timeout -k 2 60 omarchy-dictation toggle` (a fixed
  argument list, no shell). On its 60-second deadline `timeout` sends
  SIGTERM to the wrapper's process group (and SIGKILL two seconds later
  if `timeout` is still alive waiting on the wrapper). On plugin unload
  or shell exit OSKar stops `timeout` through Quickshell, so `timeout`
  forwards SIGTERM to the group only if it receives SIGTERM before
  Quickshell's teardown kills `timeout` directly; OSKar signals nothing
  else. An
  adapter the wrapper already started that ignores SIGTERM, or outlives
  `timeout` or the shell's exit, stays under Omarchy's dictation backend
  and can still finish, including pasting a transcript. That is deliberate: backends such as Hex start a
  long-lived daemon (`hex start`) on first use, which OSKar must not
  kill. OSKar itself records and sends no audio, but a backend set to
  transcribe in the cloud (Superwhisper in Cloud mode, for example) may
  send your audio off the device once the toggle hands off. With dwell
  on, the microphone, **Retry** and **Copy** buttons also fire when the
  pointer rests on them, not only on a click.
- **Not put back after a crash or `SIGKILL`.** If the helper is killed
  outright, it cannot put `kb_file` back: the compositor stays on the
  published keymap until a Hyprland reload or logout (or until a helper
  started later stops cleanly and puts your value back); typing keeps
  working because the published file persists. If the
  shell is killed while the panel is open, cursor hiding stays off until
  a config reload. A key the helper holds at the moment it is killed
  stays pressed for the application that has focus.

## Why there is a helper at all

QML cannot drive `zwp_virtual_keyboard`, so typing has to go through a separate
process. The first version spawned `wtype` once per keystroke, which cost 37.8ms
a key (measured) and never reached XWayland clients, because `wtype` uploads a
small synthetic keymap that XWayland ignores — keystrokes vanished into Proton
games and Electron apps. A single long-lived helper with a complete keymap
brought that to 0.4ms average and does reach XWayland.

## How this compares

Surveyed September 2026. Most Wayland on-screen keyboards ship their own
layout lists switched only by their own key, or rely on a
compositor-coupled input method.

| | This keyboard | GNOME OSK | plasma-keyboard (6.6) | squeekboard / Stevia | wvkbd | onboard |
|---|---|---|---|---|---|---|
| Mouse-driven desktop use | yes — the design centre (a touch profile ships; see [Input profile](#input-profile-mouse-and-touch)) | touch activation only | touch-first (mouse use still a known gap) | touch-first | touch-first | yes (its niche) |
| Caps follow the system layout | both directions — switch with the physical shortcut and the caps follow; switch from the panel and the physical keyboard follows | yes, inside GNOME (mutter/ibus) | Qt Virtual Keyboard's own layout lists | its own layout files | static keycap sets | reads X11 keymap, own layout geometry |
| What is drawn is what is typed | yes, including non-Latin and per-group variants, proven byte-exact | within GNOME's input stack | within Qt's stack | within Phosh | — | X11 only |
| XWayland / wine-Proton | proven (paced paste chord) | — | — | — | types, no layout coupling | X11 only |
| Chromium/Electron emoji | proven (byte-exact clipboard transaction — the one channel every pick uses) | — | — | — | — | — |
| Host | Omarchy (Hyprland + Quickshell), Wayland | GNOME (mutter/ibus) | Plasma 6.6+, input-method-v1 | Phosh | wlroots mobile shells | X11 |
| State (2026) | active | active | new (Feb 2026) | squeekboard replaced by Stevia in postmarketOS | active | unmaintained upstream (distro forks) |

Notes from the survey:

- **wvkbd** types through the same virtual-keyboard protocol but ships
  static keycap sets switched only by its own key, and its auto-show
  occupies the single input-method slot.
- **plasma-keyboard** wraps Qt Virtual Keyboard and rides
  input-method-v1 — a protocol Hyprland does not implement — and
  **maliit**, the previous Plasma option, spoke the same one.
- **IME/text-input routes** (fcitx5, maliit, GNOME apps) never reach
  XWayland, which is a hard requirement here, and would fight Caps-Lock
  layout toggles with a second layout state.
- **GNOME Shell's OSK** is the proof the design is right — a
  compositor-owned virtual device over one system-wide input source —
  but it is welded to mutter/ibus. **Sway** already has the
  compositor-side fix (same-keymap devices share layout state, switches
  skip virtual keyboards); that is the model for the eventual Hyprland
  upstream work.

## Status

Alpha, daily-driven by its author on his own machine — that is how most
of it was found and fixed. **0.4.5 is the current release**; 0.1.0 was the first. It installs
through Omarchy's plugin manager, from a source checkout, or from the
release with its `PKGBUILD` and a prebuilt helper (see [Install](#install)
and [Other ways to install](#other-ways-to-install)).
[CHANGELOG.md](CHANGELOG.md) lists what works; `docs/decisions.md`
explains why it works that way.

## Layout

| path | what it is |
|---|---|
| `manifest.json` | plugin manifest (`io.github.vladkarok.oskar`) |
| `Panel.qml`, `ChromeChip.qml`, `HelperPresence.qml`, `DockedRelayout.qml` | the keyboard window (docked strip or floating overlay), shared header/chrome chip, helper-unit presence probe, and docked relayout nudge |
| `Keyboard.qml` + the extracted seams (`HelperLink.qml`, `PasteChords.qml`, `HoldMenu.qml`) | key grid, layout tracking, reply dispatch, keycap pipeline; the socket client and paste chords live in their seams (§105–§106) |
| `KeyboardLayout.js`, `CapPress.js`, `HoldColumn.js` | key rows, keysym and dead-key tables, XKB position mapping, press/touch/dwell cap state machine, and hold-strip variants |
| `Dwell.js`, `DwellTrigger.qml`, `InputProfile.js` | Dwell v2 click-free state machine, reusable dwell trigger for chrome/overlays, and mouse/touch/auto pointer profile |
| `EmojiPage.qml`, `EmojiPage.js`, `EmojiCatalog.js` | the panel's own emoji page with click-to-focus search and NFC dead-key composition; catalogue generated from vendored Unicode data (`third_party/emoji/`) |
| `SettingsLayer.qml`, `SettingsPopover.qml`, `SettingsColorEditor.qml`, `OverlayState.js`, `SettingsPlacement.js` | overlay window host (including the `follow_mouse=1` emoji search input shield and live `shell.bar` inset), settings popover, colour editor, and overlay placement |
| `UiStrings.js` | English, Russian and Ukrainian UI string tables |
| `ClipboardPaste.js` | the emoji delivery transaction (a failed pick puts the previous text back) and the paste chip's target rule (colour field, emoji search, external client) |
| `Dictation.js`, `DictationHost.qml` | optional header dictation chip: checks Omarchy's configured dictation backend (`omarchy/defaults/dictation`) and toggles it via `omarchy-dictation toggle` |
| `ChordAcks.js` | reply correlation: every command one queue slot, every reply pops it — the paste chord's verdict is its own final line's ack |
| `PasteChords.js` | the paste lifecycle: busy-gate, dispatch region, Wine pacing, lock-drift check, and ordered cancellation |
| `ShareQueue.js` | the keymap-share scheduler: one share run at a time, the pending generation consumed on success |
| `GapsNudge.js` | the docked relayout nudge: reads `general:gaps_out` in any form Hyprland answers, writes the exact value back |
| `LanguageControl.js` | the language control's shapes and the chooser's entries; languages named in their own language |
| `LayoutDevices.js` | which keyboard the panel reads its layout from, and which ones the language button moves |
| `SettleGuard.js` | the post-reconnect echo window: which uncommanded group flips to follow |
| `SeatMotion.js` | who moved on the seat over time: a keyboard toggled alone, told from a burst and from the panel's own click |
| `SeatFollow.js` | the seat as the panel sees it: which group is followed or held, the anchor, the switch set, and what goes out because of it |
| `HoverTooltip.qml` | one shared hover tooltip for ambiguous icon controls |
| `ModifierReducer.js` | the modifier state machine (pure, tested) |
| `Config.js` | maintained defaults plus override/state validation and serialization |
| `Theme.qml` | the panel's one reader of Omarchy's shared style tokens |
| `BarWidget.qml` | bar icon that toggles the panel |
| `daemon/` | Rust helper holding one virtual keyboard |
| `tools/nested-session.sh` | runs a command against a throwaway nested Hyprland |
| `tools/smoke-daemon.sh` | end-to-end check of the helper |
| `tools/integration/` | the assertions that check runs, and their plumbing |
| `docs/orientation.md` | what this is and how the pieces fit — read first |
| `docs/decisions.md` | why the design looks like this, and the dead ends |
| `docs/vm-handoff.md` | the dogfooding VM: operating manual and queue |

## Testing

Never exercise the helper against the session you are working in. A keymap
feedback loop in an earlier version drove xkbcomp 56,547 times in five minutes
and froze the desktop hard enough to require a TTY switch.

```sh
cargo build --release --manifest-path daemon/Cargo.toml
tools/nested-session.sh ./daemon/target/release/oskar-daemon
tools/nested-session.sh tools/smoke-daemon.sh
```

The harness starts a disposable nested Hyprland, gives the subject a private
`XDG_RUNTIME_DIR` so its control socket cannot collide with an installed
service, and fails the run if compositor keymap rebuilds exceed a threshold.

`tools/smoke-daemon.sh` owns the helper process; the assertions live in
`tools/integration/suite.py` and everything that talks to the socket, the
log or `hyprctl` lives in `tools/integration/harness.py`, so a new check is
a new `@test` and nothing else. The script waits for the control socket to
appear; the suite then bounds the compositor's keymap rebuilds by a ceiling
derived from the seat identities the run installs (a byte-identical
`configure` must short-circuit; the derivation lives in
`tools/nested-session.sh`), checks that the device's group
follows `configure`/`group` commands with an assertion before every tap
(read back from `hyprctl devices`), that a client disconnecting mid-chord
leaves the helper serving, and the multi-client claim rules (foreign
releases refused, a shared press surviving one claim's release, taps
refusing to lift a claim, a re-claim after a keymap swap re-pressing). VM
integration legs verify the protocol and keymap seams; every emoji pick
is delivered by the clipboard transaction (§91 — the typed delivery
routes are gone), whose helper ack proves the chord reached the
compositor, not that the destination consumed the paste — that residual
is stated in decisions §107. Visual feel and real-host application
behavior remain owner-acceptance work.

```sh
cd daemon && cargo test
```
