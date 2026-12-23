# Why the design looks like this

**Entries state what the code does as of the commit that last changed this
file. When the code and an entry disagree, the code wins: fix or delete the
entry in the same change.** `tools/decisions-check.sh` fails when a
citation names an entry that no longer exists.

One line per decision: the rule, then the reason. Section numbers stay
fixed because code, tests and docs cite them as `decisions §N`. The long
form, with the measurements and every rejected variant, is in git:
`git show abc1357:docs/decisions.md` (v0.2.5). §13 is in spec-v1. §61–§90,
§92–§102 and §104 were review journals, kept in the private repo; their
lasting rules are §107.

## Open

- None. (§120 sunset landed 2026-12-09 on qt6-declarative 6.12.1-1.)

## Known limitations

- **§118 lock state.** The helper reports no lock state, so the focused app
  can see NumLock and Caps Lock off while the physical lights stay on
  (README known problem 6). The cause is Hyprland's seat-keyboard handling;
  it will not be reported upstream.

## Decisions

- **§1 Separate helper.** QML cannot drive `zwp_virtual_keyboard_v1`. A
  `wtype` per key cost 37.8 ms and never reached XWayland; one long-lived
  helper with a full keymap types in 0.4 ms.
- **§2 Positions, not characters.** The panel sends `AD01` and the
  compositor's layout decides the character, so the drawn cap and the typed
  one cannot disagree. Shift is a real Shift press.
- **§3 Own keymap, never the seat's.** The helper compiles from the RMLVO the
  panel sends and never subscribes to `wl_keyboard.keymap`. Mirroring the
  seat once caused 56,547 keymap rebuilds in five minutes and froze the
  desktop. All layouts are groups of one keymap, a switch is `group n`, and
  an identical `configure` must not recompile: it keeps the generation
  (`apply.rs` `same_keymap`; the nested suite asserts it, and
  `tools/nested-session.sh` fails on more than 120 compositor rebuilds).
  The most important rule in the project.
- **§4 The compositor owns the layout.** The panel follows Hyprland's
  `activelayout` and `configreloaded`, which the helper reads and pushes as
  `events` (§109); its button only asks Hyprland to switch.
- **§5 Device tiers.** Hyprland keeps a layout per device, including power
  buttons, mice and IME keyboards. Only keyboards the helper positively
  identified, minus pseudo-devices, are read or switched
  (`LayoutDevices.readable`). The reading is the safe keyboard holding
  `main`, then the named anchor (§115), then the safe set's majority; on a
  diverged seat the remembered group is tried before the majority. With no safe keyboard the button greys out.
- **§6 One language everywhere.** The owner's reason for the project: switch
  the identified set, then mirror the group to the helper's device, which
  starts at group 0.
- **§7 Held keys are per-connection claims.** First claim presses, last
  releases; a foreign `up` or a `tap` on a held code is refused; a
  disconnect releases only its own claims. This is what prevents a stuck
  Ctrl after a shell restart.
- **§8 Readiness handshake.** `hello <version>` answers only once the device
  has a keymap (`err not ready` before), so a keyboard that would drop every
  key never looks ready, and a panel/helper version mismatch shows up.
- **§9 systemd user unit.** `PartOf=graphical-session.target`, exit on
  Wayland failure instead of reconnecting, socket under
  `RuntimeDirectory=`, caps `CPUQuota=10%`, `MemoryMax=64M`, `TasksMax=20`.
  A second instance is refused by connecting to the socket, not by a lock
  file.
- **§10 Rebuild the socket, never toggle it.** Quickshell's `connected`
  cannot recover a failed connect and stays true on a dead peer. The
  `Socket` lives in a Loader and is rebuilt when a hello goes unanswered for
  5 s; the rebuild also clears what the disconnect path would
  (`ShareQueue.connectionReset`).
- **§11 Superseded by §23.** Caps come from the helper's keymap facts; a
  position the facts do not answer is logged as a keycap miss
  (`KeyboardLayout.reportMisses`), because a correct layout label is no
  evidence that the caps are correct.
- **§12 Testing ladder.** cargo tests; a nested Hyprland that fails on too
  many keymap rebuilds but cannot see what an app receives; the VM lab with
  a real Omarchy and a mixed set of input devices; real hardware for
  sleep/wake (QEMU will not do S3).
- **§14 Licence history.** The shell layer was rewritten from spec-v1 until
  it shared no line with upstream `e3771b6`; the provenance gate that
  checked this was retired on 2026-09-20. Nothing in the code depends on it.
- **§15 Startup evidence from udev.** A keyboard counts only with a physical
  bus and path, `ID_INPUT_KEYBOARD=1`, typing positions, and a libinput
  group shared with no pointer device (this rejects gaming mice). On hotplug,
  if an event node arrives before udev writes its properties, the helper
  derives the same libinput group key from sysfs and rejects any keyboard
  sharing a group with an undescribed peer node; the hotplug watcher then
  runs a bounded recheck (`follow_udev`, up to 8 × 250 ms) and emits one
  follow-up `Devices` event once udev settles so a real keyboard is not left
  rejected. Missing metadata rejects; it never guesses.
- **§16 Only Shift locks.** A locked Super turns letters into shortcuts.
  Ctrl, Alt and Super are one-shot latches, Caps is a letters-only toggle
  that sends no Caps key, and Fn is a display toggle.
- **§17 The symbols page widens no input path.** It shows only what the
  installed keymap can type: no clipboard, IME, Unicode chord or keymap swap
  to type a symbol. Emoji are §91's separate route.
- **§18 Defaults, overrides and state are separate.** Writes are atomic, and
  a malformed external edit is kept, not overwritten. Config.js owns the key
  space: a camelCase alias gets the same validation, unknown keys ride
  verbatim, and keys like `__proto__` are dropped.
- **§19 Supervised helper, visible state.** systemd restarts the helper; the
  panel shows socket and handshake state and disables only input caps.
  Retry runs `oskar start`, which starts the unit only when it is OSKar's; a
  version mismatch offers "Copy install command" (`oskar setup`, or the
  checkout's `install.sh`). No status poll beyond the repair timer.
- **§20 Theme tokens come from Omarchy's Style.** `Theme.qml` reads
  `Style.*`; OSKar adds no second reader of Hyprland rounding. The stock
  `Commons/Style.qml` re-reads on `configreloaded`, so a rounding change
  reaches a running panel.
- **§21 Docking reserves space only.** The exclusive zone is guaranteed; how
  a client scrolls inside the smaller window is the client's business. No
  per-app hacks; floating mode is the escape hatch.
- **§22 One grid.** Every row is 15.5 units on a shared pitch, a half-unit
  lattice with the Windows touch keyboard's stagger; 12.5 units sit left of
  both ↑ and ↓. `Keyboard.qml` logs an error for any row that misses 15.5
  or leaves the lattice. The page key sits bottom right and Del ends row
  two.
- **§23 Caps come from the helper's keymap.** The `caps` reply carries the
  install generation, and the panel accepts facts only for the generation it
  acknowledged. While facts are missing, typing stays off and the built-in
  table draws only as a gated placeholder.
- **§24 Superseded.** Emoji are the panel's own page (§37, §91, §103);
  OSKar coordinates with no external picker.
- **§25 Cursor hiding has one owner.** `CursorPolicy.js` serializes probe,
  override and restore of `cursor:hide_on_key_press`, tags each answer with
  its generation, restores only what it applied (after a verify read), and
  keeps the restore obligation when a write's outcome is unknown.
- **§26 The paste chip never writes the clipboard.** It shows the
  clipboard's kind and size (the text only during a peek) and hides when
  the clipboard is empty. A panel-local input (colour field, emoji search)
  takes the paste through a bounded read; otherwise the helper sends a
  CLIPBOARD chord, never PRIMARY: Ctrl+V to Wine/Proton, Ctrl+Shift+V to
  terminals and to an empty class, Shift+Insert to anything else
  (`ModifierReducer.pasteChordForClass`).
- **§27 Omarchy mark mechanism (choice moved to §38).** U+E900 from the
  omarchy font, drawn only if `/usr/share/fonts/omarchy/omarchy.ttf` exists;
  Qt's family checks miss this font, so the file is the gate.
- **§28 Five rows.** The owner chose a dedicated digit row over a shorter
  keyboard (2026-09-07). The pair-cap plan was replaced by §30. The
  four-row compact letters page is dropped (owner, 2026-11-12).
- **§29 Settings on a second overlay.** A full-screen overlay with the
  keyboard band cut out of its input region, so keys still type and other
  clicks dismiss; placed in the centre of the leftover space. Colour fields
  take a brief Exclusive focus, then OnDemand, on that overlay, never on the
  keyboard surface.
- **§30 `&123` is one direct punctuation page.** The top row carries
  `! @ # …` and Shift gives the digits on the same caps; every other ASCII
  mark has its own cap. Every character comes from the helper's reserved
  block (§33), so the page never borrows a `us` group. The terminal paste
  chord uses V (AB04); AB06 is N, a new window in kitty, ghostty and agterm.
- **§31 Caps facts belong to the install, not to a group.** All groups are
  fetched once per generation, so a language switch picks from memory
  without dimming the board. Typing waits only for a configure that drains
  keys. The "starting service" notice waits 400 ms before it shows.
- **§32 The helper's keymap may add symbols.** Allowed as long as no
  existing definition changes (where they go: §33; how the seat stays on
  one map: §35).
- **§33 The reserved block lives on levels 5–8 of ordinary positions.**
  Chromium drops unknown keycodes (only AB11 and AE13 of the free ones
  survive) and Wine substitutes them. Levels 1–4 stay identical, checked per
  keycode, group and modifier. Positions that answer to Lock, NumLock (Mod2),
  Ctrl, Alt or Super are not used. Probe the modifier, never a key
  (`grp:caps_toggle` moved the group). The built map must prove LevelFive
  reaches the block. Cost: hosted positions consume LevelThree and
  LevelFive; some layouts host fewer slots (`de(neo)` two, Armenian layouts
  eight).
- **§34 What the panel reads is what the button moves.** One filter picks
  both (`LayoutDevices.select` returns the reading and the switch set from
  the same safe set). A diverged seat follows the keyboard that moved by
  itself (§59, §115); without that evidence the remembered group, then the
  majority (lowest index on a tie) answers. The logic is in
  `LayoutDevices.js` with tests, not in a jq string.
- **§35 One keymap on the seat, the extended one.** The helper publishes
  `$XDG_RUNTIME_DIR/oskar/keymap.xkb` and points `input:kb_file` at it, at
  runtime only. Two keymaps swapped on every focus change and reset clients'
  group: Telegram typed the old layout until a modifier was pressed. The
  panel still sends the configured RMLVO. Check: over six focus changes a
  traced client sees one distinct keymap.
- **§36 Static QML check.** Nothing on the host loads `Panel.qml` (and
  `tests/quick/keyboard-press.qml` loads `Keyboard.qml` only against stubs),
  so `tools/qml-check.sh` fails on chosen qmllint messages, one at a time,
  each added once the tree has none; whole categories are too noisy to gate
  on.
- **§37 Vendored emoji data.** The catalogue is generated offline from
  emoji-test 16.0 and CLDR 46 in `third_party/emoji/` (Unicode License V3),
  not read from the system. Search lowercases both sides. Upgrading is a
  deliberate step.
- **§38 Super says "Super" by default.** `super_mark`: word, omarchy,
  windows, macos, penguin. The other marks are drawn vectors, no vendored
  art; Tux keeps the supplied SVG's geometry in fixed black and white. An
  unknown value or a missing font falls back to the word.
- **§39 Superseded by §91.** No emoji goes through a keymap; a pick
  installs nothing.
- **§40 Superseded by §91.** No Ctrl+Shift+U or other typed emoji route
  exists.
- **§41 No liveness probe before the chord.** When the paste goes to an
  external client, the chip sends the chord unconditionally (owner,
  2026-09-11): a dead clipboard owner pasting nothing is Wayland's
  behaviour.
- **§42 Superseded by §91.** The clipboard is the only emoji route, not an
  option: the publication is verified before the chord, and a delivered pick
  leaves the emoji on the clipboard.
- **§43 Sole copyright.** Since 2026-09-12 (`LICENSE`); the README does not
  tell the history (§14).
- **§44 One pick owns clipboard and chord.** Later picks queue in order;
  usage and close-after-pick fire only on real completion; an aborted chord
  releases what it pressed; a pick carries the client class it was clicked
  for.
- **§45 One command owns activation.** The package only installs files (root
  hooks cannot reach the user's session); `oskar setup` / `teardown`
  activate and deactivate. A registration that is a real directory (a git
  clone) is never touched; config and state survive teardown.
- **§46 The helper remembers the user's `kb_file`.** It writes
  `user-keymap-source` in its runtime directory, so a crashed shell cannot
  lose it; the published path is compared by exact identity. The record
  lives as long as the session. §114 replaces its missing-file rule.
- **§47 A remembered group must fit the current map.** Otherwise the
  consensus answers. The helper refuses an out-of-range group (`err bad
  group`).
- **§48 The usage view is a snapshot.** Taken on entry, so tiles do not move
  while clicking; the store updates per delivery.
- **§49 Language control shapes.** One layout: no chip. Two: a toggle. Three
  or more: a chooser inside the card, because the input mask is the card.
  Hidden means nothing to switch; grey means no safe device.
- **§50 No prediction or autocorrect.** They fight drawn-is-typed and add
  moving targets. Revisit only if a heavy mouse typist asks for fewer
  clicks.
- **§51 Hold for levels 3–4.** Holding a character cap ~320 ms offers its
  keymap levels 3–4. Such caps type on release, so a hold types nothing;
  levels 5–8 stay on `&123`.
- **§52 The emoji search borrows the keyboard only on click.** Opening the
  emoji drawer leaves `searchArmed` false and `WlrKeyboardFocus.None`, so
  picking a recent/common emoji never steals compositor focus from the active
  app; while disarmed, both physical and on-screen Escape go to the focused app
  (close the drawer with `×` or `☺`). Clicking the real `TextInput` arms search
  on release (75 ms Exclusive prime, then OnDemand) with §119 bounded paste and
  §120 runtime `readOnly` guards, giving native caret editing, dead keys, and
  IME alongside undo-preserving on-screen key insertion (on Qt < 6.12.1 no
  `TextInput` exists, §120, and a non-TextInput `FocusScope` takes the keys). While armed (`OverlayState.emojiShield`),
  the settings layer expands its input shield across `usableOutput` minus the
  keyboard cut-out (`SettingsPlacement.shieldHole`, matching §29): hovering
  across the gap to OSK keys or beside a floating card never triggers Hyprland
  `follow_mouse = 1` `rawSurfaceFocus` back to the background window, and any
  click or wheel scroll on the shield disarms search without closing the drawer
  (`backdropClick`), restoring focus to the last-focused window via Hyprland's
  `refocusLastWindow` (click-free dwell users disarm via OSK Escape, a pick, or
  `☺`). `EmojiPage.disarmIfFocusLost` acts as a backstop for
  real compositor focus transfers (hotkey layers, other monitors). Escape while
  armed (outside an active IME preedit) disarms, clears, and returns input to
  the app; every disarm or close clears `emojiSearchArmed` and parks Qt focus.
  A pick disarms search before delivering while keeping the query and filtered
  results visible so the tile under the pointer does not shift under a
  follow-up click; Escape and a fresh open clear the query. Each pick carries
  the `emojiArmSeq` generation it started under, so an earlier pick settling
  after the user re-armed a fresh search never disarms or closes the active
  search.
- **§53 Settle guard.** For 10 s after a new helper connection, an
  uncommanded group flip is held until it stays for 1 s; the user's click is
  never held (`SettleGuard.js`; amended by §115).
- **§54 Dwell.** Off by default, 400–2000 ms, default 800. It types through
  the cap's own click path, once per rest, and cancels on leave. Originally
  excluded command caps and chrome; amended by §128 so click-free users can
  operate the whole panel, overlays, and recovery path behind a 1.5× chrome
  delay and leave-before-rearm latch.
- **§55 UI words live in `UiStrings.js`.** en/ru/uk. The language follows the
  active layout (ua → uk, ru → ru, anything else → en) unless `ui_language`
  pins one the seat has a layout for (English is always offered). An unknown id throws, and the suite
  checks every call site. Keymap text and diagnostics are data, not
  translated.
- **§56 The mode chip is in the header.** Owner, 2026-09-15: he switches
  docked/floating more than expected.
- **§57 Input profile.** auto/mouse/touch in `InputProfile.js`; the default
  is mouse since 2026-09-24, because touch is proven only in emulation. Auto
  turns to touch on the first touch-synthesized press and stays for the
  panel's life. Touch types on release, cancels on slide-off, never dwells,
  and gets larger invisible hit areas.
- **§58 Name.** `oskar` for everything machine-facing, OSKar for people.
  `OSK_*` test variables stay; runtime variables are `OSKAR_*`. There is no
  old-name migration (§112).
- **§59 The mover breaks a split.** When the keyboard that moved is the
  anchor, its group answers; keyboards that never type get no vote against
  it.
- **§60 Layouts are named in their own language.** Endonyms in
  `LanguageControl.js` (46 codes), falling back to the base.lst title, then
  the code.
- **§91 Every emoji pick goes through the clipboard.** Publish, verify, paste
  chord. Typed delivery and client detection were deleted (the owner's
  call): no list can enumerate every client. Cost: each pick replaces the
  clipboard.
- **§103 Draggable emoji page.** Behind `emoji_drag` (default off: the page
  stays centred). One `DragLine` component for the card's and the page's
  bars; the page's centre is saved as `emoji_center`.
- **§105–§106 Split by moves.** Keyboard.qml and Panel.qml lost HelperLink,
  PasteChords, PrivateSaves, EmojiDelivery, SettingsLayer and HoldMenu, each
  a checked pure move. Split further only when a feature asks for it.
  HoldMenu deliberately ignores the pointer source.
- **§107 Rules the review rounds left behind.**
  - Helper input: an interior NUL or a keycode above 4096 is refused before
    xkbcommon; a custom `kb_file` is opened non-blocking, checked as a
    regular file of ≤ 2 MiB, and read once.
  - The group ceiling comes from the compiled map, not the declared list.
  - Nothing but a matching `hello` runs before negotiation; handshake
    window, hold cap and frame cap hold on every iteration; every reply
    write is bounded.
  - One reply line per command line, in order, empty lines included.
  - Commands run under the shared lock, held only for bounded work.
  - Liveness is traffic: the panel pings every 15 s, and the helper drops a
    connection silent for 60 s.
  - The protocol version moves whenever the command set does.
  - Panel: every command takes one `ChordAcks` slot and every reply pops the
    oldest; a chord fails only on an `err` for one of its own key lines.
  - A handoff completes when the counterpart answers, not when the write
    returns; a verdict carries the sequence it was armed for.
  - A killed process is never re-armed inline; a row rebuild releases any
    held key.
  - Every refusal is visible (`flashRefused`); silence is the worst defect
    class here.
  - Saves are private (umask 077, temp + rename), queued per target, and
    failures are reported per path.
  - Tests: pin overlaps on the live socket; derive expected values
    independently; a gate that enumerates nothing fails; every runtime
    module must be in `PLUGIN_RUNTIME`.
- **§108 Helper modules; comments state invariants.** `daemon/src/` is split
  by responsibility. Comments carry the current invariant and its evidence,
  not tickets or history; `tools/comment-only.py` proves a prose pass left
  the code alone.
- **§109 The helper owns the seat.** Protocol 7 (`seat`, `switch`, `share`,
  `events`) talks to Hyprland's IPC sockets from Rust with no shell; the
  panel spawns nothing for the seat. `hello 6` is still served, so the
  helper can be updated before the panel. Rejected: a uinput/root path.
- **§110 Reply meaning is a pure module.** `HelperReplies.js` returns
  actions; Keyboard.qml runs them in order against live state, because an
  earlier action can release a key or drop the connection.
- **§111 Windows map after the output is known.** No frame on the wrong
  monitor; a short fallback keeps the panel from staying hidden.
- **§112 The install record decides what OSKar may replace.**
  `~/.local/state/oskar/install-record` holds the sha256 or link text of the
  unit, the helper and `~/.local/bin/oskar`; anything else is left alone,
  and `--force` moves it aside, never deletes. systemctl acts only on the
  recorded unit or the oskar package's own, and `systemctl disable` is
  never used. There is no old-name migration: nobody else ever had the old
  name.
- **§113 Who changes it restores it, and it is listed.** The helper puts
  `input:kb_file` back (on SIGTERM too); a failed pick restores the previous
  clipboard text. README "What OSKar changes on your system" is the
  contract: a change missing from it is a bug.
- **§114 Restore only what is still OSKar's.** A copy the user made during a
  pick is not overwritten. `wl-copy` reads stdin and runs without
  `--foreground`, so the text survives a shell restart. Restore times are
  bounded. A missing user `kb_file` keeps its value; foreign settings keys
  are capped at 64 KiB.
- **§115 A keyboard that moved alone becomes the anchor.** "Alone" means: no
  other device moved within 150 ms, it is not the panel's own echo within
  500 ms, and it is the only identified keyboard that changed. Needed
  because fcitx5 and the helper hold `main`. Inside the settle window such a
  move is followed when it is the keyboard the panel already reads and no
  click was made. Limits: README known problem 3.
- **§116 Follow theme means all of it.** On, the theme answers all eight
  appearance fields and overrides lie dormant; editing a field turns
  following off. The frozen theme is saved as `theme_snapshot`.
  `panel_border` follows Hyprland's `general:border_size`. The text colour
  drives every foreground.
- **§117 The popover looks like an Omarchy panel.** Shell controls, four
  sections, Look: Omarchy theme | Custom, reset only where it changes
  something. Its chrome always uses the Omarchy theme, so a bad custom
  colour cannot hide the controls that undo it.
- **§118 The helper reports no lock state.** It always sends `locked = 0`
  (every `keyboard.modifiers` call in `apply.rs` and `state.rs`). Sending real locks makes Hyprland
  turn Caps Lock back on in each window it focuses. Known limitation, not
  reported upstream (see above).
- **§119 A colour field's paste chord is the paste chip.** Qt's own paste
  reads the whole offer before trimming it; the chip's read is bounded. This
  stays after the Qt fix.
- **§120 Colour fields are read-only to Qt (retired 2026-12-09).** A writable
  `TextInput` read the whole clipboard on every clipboard change and every
  focus-in (+193 MB for a 200 MB offer; QTBUG-149610, Qt 6.10.3–6.12.0, fixed
  in 6.12.1). Retired on `qt6-declarative 6.12.1-1` after verifying
  `QQuickTextInput::canPaste()` / `q_canPasteChanged()` in `libQt6Quick.so.6`
  call `QMimeData::hasText()` instead of `QMimeData::text()`: removed
  `readOnly`, custom cursor delegates, `ConfigFile.fieldKeyEdit`, and
  `tests/quick/colour-field-typing.qml`; restored native Qt typing (undo,
  redo, dead keys, IME) and `SettingsColorEditor.applyRgbChannels` now updates
  only `hexInput` during channel typing so replacing a selection (e.g. `2`
  over the selected `1` of `100` -> `200`) is never clobbered. Kept §119's
  `StandardKey.Paste` routing and middle-click `MouseArea` guard in all five
  fields, enforced by `tools/qml-check.sh`, enforced
  `qt6-declarative>=6.12.1` in both `PKGBUILD` and `install.sh` (source and
  `--prebuilt` paths refuse to install on older or unverifiable Qt), and kept a
  fail-closed runtime guard (`readOnly: !surfaces.qtClipboardSafe`, flipped true
  only after `SettingsLayer.qml` verifies `libQt6Quick.so >= 6.12.1` in
  `/proc/self/maps`) so plugin-only upgrades on older Qt never expose writable
  `TextInput`s. The emoji search goes further: its `TextInput` sits in a
  `Loader` whose `active` is `surfaces.qtClipboardSafe`, so on older Qt (and
  before the probe resolves) none is constructed. Omarchy incubates
  `Panel.qml` asynchronously, and incubation can yield between C++
  construction (already subscribed to `QClipboard::dataChanged`, `readOnly`
  false) and the `readOnly` binding. A plain `Text` shows the query
  meanwhile; a probe that lands while search is armed hands the query and
  focus to the new field. `tools/qml-check.sh` enforces the gate. The colour
  fields need no `Loader` of their own: `popoverLoader` and `editorLoader`
  start inactive and are activated by a user action, outside any
  asynchronous incubation, so construction and bindings finish in one call.
- **§121 Deepen where the wiring was the bug.** Amends §105–§106: a decision
  that lived in a QML handler over several ledgers moves behind one pure
  module that returns actions (§110's shape), without a feature asking. Done
  because the suites tested copies of the wiring (`tests/layout-follow.qml`
  restated the follow order by hand) and every fix round landed in the glue.
  Panel: `SeatFollow.js` (the follow decision), `ShareQueue.js` (the share
  ladder), `CapPress.js` (hold, dwell, touch), `HintLine.js`, `Placement.js`,
  `ReadLane.js` + `BoundedRead.qml` (one-shot reads), `SettingsFacade.qml` +
  `SettingsSurfaces.qml` (what the settings surfaces may reach),
  `ChromeChip.qml`. Helper: `InstalledKeymap` (one compile, every fact from
  it), `claims.rs` (§7, pure), `custody.rs` (`input:kb_file`), `deadlines.rs`.
  Rules the reviews left: the `kb_file` record is written inside the
  configure's typing-lock acquisition, lock order is typing then custody, and
  nothing waits on the custody lock across a filesystem call; a deadline is
  judged on a clock read taken after the lock wait; a press is refused only
  for a cap that produces input, so Caps, Fn, page and emoji stay live while
  the helper is not ready. The remaining exceptions from that pass (peek and
  snapshot reads, `CursorPolicy`'s option read, and the language, mode, paste
  and tone chips) were folded into the shared modules in §122.
- **§122 Second deepening pass (helper seams + panel coordinators).** Deepened
  both halves behind testable interfaces without changing user-facing
  behaviour, plus two seam bug fixes:
  - Helper (`daemon/src/`): `TypingCore` (`apply.rs`) encapsulates the virtual
    keyboard, claims, keymap, deadlines, and Churn budget behind a
    `VirtualKeyboard` trait so `state.rs` is only the Wayland adapter;
    `OwnFiles` (`custody.rs`) owns runtime-dir claiming and published-keymap
    identity with no process-wide static, fixing `configure` to fall back to
    RMLVO when `kb_file` names our own published `keymap.xkb`; `protocol.rs`
    owns the full wire grammar and `caps` framing while `keymap.rs` returns
    structured `GroupCaps` with zero crate dependencies; `custody.rs` owns the
    `kb_file` gate (`Condvar`) and share readback retries behind a narrower
    5-method `SeatBackend` (breaking the `seat.rs`/`custody.rs` cycle);
    `server.rs` accepts an injected `ServerEnv` and no global subscriber static.
  - Panel: `PasteChords.js` absorbs `PasteFlow.js`, Wine pacer, lock-drift
    check, and compensating releases; `ClipboardHost.qml` unifies clipboard
    observation, local paste, and the emoji transaction with **every** payload
    read (including peek and emoji snapshot, amending §121) on `BoundedRead.qml`
    so retired runs cannot race later reads; `OverlayState.js` owns overlay
    surface mutual exclusion, Escape-twice, outside-dismiss, and the 75 ms
    focus prime; `CapPress.js` absorbs modifier-chord planning and tap/hold/
    special dispatch from `Keyboard.qml`; `CursorPolicy.js` absorbs physical
    process-slot queuing and the 10 s watchdog; `PrivateSaves.js` absorbs
    write coalescing, retry-once-unless-newer, stand-off filtering, and the
    0600 writer script. The remaining §121 chip exceptions (language, mode,
    paste, tone) moved onto `ChromeChip.qml`.
- **§123 Optional dictation chip delegates to `omarchy-dictation`.** `docs/vision.md`
  names "voice" among the unanimous traps — OSKar still ships no STT engine,
  audio capture, or backend integration. Instead, the header shows an optional
  microphone chip only when `$XDG_CONFIG_HOME/omarchy/defaults/dictation` (or
  `~/.config/omarchy/defaults/dictation`) names a valid backend matching
  Omarchy's strict grammar (`^[a-z0-9][a-z0-9-]*$`, LF-terminated) and
  `omarchy-dictation`, `omarchy-dictation-<backend>`, and `<backend>` are all
  on `PATH` (Omarchy's own `dictation.lua` contract), probed lazily after
  `panelPainted` on first load, file change, or failed toggle so startup,
  `open_to_frame`, and steady-state re-opens pay zero processes. Click (or
  dwell, §128) runs `["timeout", "-k", "2", "60", "omarchy-dictation",
  "toggle"]` through `DictationHost.qml` + `Dictation.js`. Quickshell's
  `Process` signals only the direct PID and SIGKILLs it on destruction, and
  `omarchy-dictation` runs the adapter as a child, so GNU `timeout` (its own
  process-group leader) carries SIGTERM to the group on its deadline or on
  `running = false`, bounding a hung `flock` or adapter run. The host's 65 s
  watchdog and 4 s SIGKILL grace are backstops on `timeout` itself. OSKar
  signals nothing else: no `kill -- -pgid` (an external `kill` and a reused
  group id were both unverified) and no cgroup teardown, because adapters
  such as `omarchy-dictation-hex` start the long-lived `hex` daemon (`hex
  start`) on first use and a kill-all would take it down. The boundary is
  disclosed: an adapter that ignores SIGTERM, or outlives a shell exit
  where Quickshell SIGKILLs `timeout` before it forwards, stays under
  Omarchy's dictation backend and can still finish, transcript paste
  included. FileView ignores a same-path
  `reload()` while a read is live, including the preload that binding `path`
  starts, so the host marks that preload in flight and queues a
  `fileChanged` that arrives during it. OSKar stays decoupled from any
  specific STT backend (Superwhisper, Voxtype, Hex, or future adapters) and
  adds no dependency beyond coreutils' `timeout`.
- **§124 Ergonomics overhaul from 5-model blind UX review (supersedes §22's
  bottom-right page slot and Symbols-only Fn media swap).** Keeps the `15.5u`
  half-unit lattice and `↑`/`↓` alignment at `12.5u`: drops the duplicate right
  `Ctrl`, widens `Space` to `5.5u` dead-centre flanked by `Alt`/`AltGr`, moves
  `&123`/`ABC` and `☺` to the bottom-left beside `Ctrl`, and moves `Fn` to the
  bottom-right. Mirrors main Row 0 on `&123` (`~/\``, `!1..)0`, `_-`, `+=`),
  restores `Caps Lock` + `≤/≥` + `∞/¬` on Symbols Row 2, drops the stray `` `~ ``
  from `functionRow` (`Esc 1.5 + F1..F12 + ⌫ 2.0`), maps `Fn`+arrows/`Del` to
  `Home`/`End`/`PgUp`/`PgDn`/`Ins` on the main page (Row 0 only on Symbols so
  nav caps never duplicate), exposes ISO `LSGT` via `Shift(1.5)+LSGT(1.0)` when
  its base character is absent from ANSI levels 1–2, updates legends under
  `AltGr` (`Caps XOR Shift` for letters), adds tonal hierarchy (`typingKeyFill`,
  `controlKeyFill` with optional `control_key_background` override,
  `landmarkKeyFill`), clamps docked header clusters to the grid width, converts
  `HoldMenu` to an elevated horizontal strip with press-slide-release, ranks
  exact emoji names first, and adds a sticky Settings header with `×` and
  section jumps.

- **§125 Light/high-contrast floors, live bar inset, and degraded-UX clarity.**
  Pure WCAG helpers in `Config.js` (`readableInkOn`, `cardTintMix`, `edgeAlpha`,
  `inkOnFill`, `accentInkOn`, `controlKeyStep`) keep secondary legends, overlay
  hints, borders, locked keys, and control-key boundaries legible on light and
  extreme themes; `SettingsFacade.editorSeedColor` preserves translucent alpha
  for both opening seed and live updates in the colour editor; `gearGlyph` uses
  a hollow ring + outer teeth so its axle is genuinely transparent;
  `SettingsLayer` reads the live Omarchy bar (`shell.bar.position`,
  `barSizeFor(screenName)` including notch floor, `barHidden`) through
  `SettingsPlacement.usableOutput` and clips its `inputMask` to the usable
  rectangle so tall overlays never cover the bar on any edge; disabled
  `pasteButton` yields header width to active error notices; `unitProbeSettled`
  (with watchdog + spawn-failure settle) prevents the first-run `"not running"`→
  `"not installed"` flash; malformed `config.json`/`state.json` warnings sit at
  the top of Settings and reset scroll on open; missing `wl-clipboard`
  (separating `wl-paste` from `wl-copy`), `ffmpeg`, `qt6-multimedia`, and old
  Qt (`< 6.12.1`) report their exact cause.

- **§126 Dead-key legends, hold-strip diacritics, and local NFC composition.**
  `daemon/src/keymap.rs` already reports XKB `dead_*` keysyms as
  `{ none: "dead_*" }`. `KeyboardLayout.js` maps the 22 common European `dead_*`
  keysyms via `DEAD_KEY_INFO` (`levelDisplay`, `deadKeyGlyph`, `deadKeySpacing`,
  `deadKeyUnderModifiers`, `composeDeadKey`) so layouts such as `de`, `fr`,
  `es`, `pl`, and `us(altgr-intl)` draw their real diacritic legends (`´`,
  `` ` ``, `^`, `¨`, `~`, `¸`, …) tinted in contrast-floored `Theme.deadKeyInk`
  (≥4.5:1 on key rest/hover and popups, falling back to `keyForeground`) rather
  than retaining built-in US punctuation (`=/+`, `[/{`, `'/"`). `HoldColumn.js`
  surfaces AltGr dead levels in the hold strip with `dead: true` (changing
  such keys from repeat to hold-strip, matching §51), normal app typing still
  sends the real XKB position/chord so clients compose natively, and on-screen
  emoji search runs its pure composition state machine (`EmojiPage.deadKeyStep`)
  with a visible preedit badge at the caret and Unicode NFC composition.

- **§127 Touch ergonomics across overlays and compact-viewport safety.**
  Mouse-mode geometry stays byte-identical while touch mode (`minChromeTargetPx
  > 0`) raises compact targets across every surface: header chips widen their
  inter-chip gap, notice-edge clearance, and bottom room so every 30px chip
  reaches a full non-overlapping 44×44 hit box; `ChromeChip` emits
  `sourceObserved` on `onPressed` (alongside the drag bar, language menu, emoji
  tabs, and skin-tone picker) so `auto` detects touch before release and
  `pasteArea.onContainsMouseChanged` always clears any in-flight hover peek on
  leave; `HoldColumn.thresholdFor("touch")` uses a 450 ms hold threshold,
  `HoldMenu.entryIndexAt` snaps across inter-entry gaps inside `menuList`
  under touch only (`snapGaps`), and `CapPress.release` unifies drag-pick,
  readiness-drop cleanup, slow-tap base recovery, and slide-off cancel in one
  pure reducer; EmojiPage, LanguageMenu, SettingsPopover, SettingsColorRow,
  SettingsResetChip, SettingsConfirmChip, and SettingsColorEditor enlarge
  targets under touch (with `GridView.pressDelay`, touch-gated hold-to-repeat
  on custom `StepButton`, and scroll-friendly colour-plane drag stealing);
  `SettingsPlacement.overlayMaxHeight` enforces a 180px usable floor on
  ultra-short scaled viewports (e.g. `1024×600@1.5×`, trading partial top-band
  overlap for a usable scrollable surface while staying strictly inside
  `usableOutput` below the Omarchy bar) while both `SettingsPopover` and
  `SettingsColorEditor` add horizontal scroll fallback when narrower than their
  natural width.

- **§128 Dwell v2: complete click-free operation (amends §54).**
  Dwell users previously could not close the panel, switch layouts, open
  Settings, retry a stopped helper, lock Shift, or pick a hold-strip accent
  without double-typing (`"eé"`). `Dwell.js` now scales `menuWindowFor(delay)`
  with `max(HOLD_THRESHOLD_MS, round(delay * 0.6))`, enters `"pending"` at
  `delay` on column caps without emitting the base key yet (leaving during
  `[delay, menuDelay)` commits the base once; continuing to `menuDelay` opens
  `HoldMenu` with `HoldColumn.withBaseEntry` as entry 0 so picking a variant
  never double-types), and exposes `chromeDelayFor(delay) = round(delay * 1.5)`.
  `CapPress.js` adds a leave-before-rearm `latchedDelegate` for command caps
  and modifiers (latched on both dwell fire and physical press/release via
  `latchToggle`, so a parked click never double-fires when dwell is on;
  `Keyboard.qml` also ignores `onEntered` while a button is held so drifting
  back onto a modifier cap cannot re-arm dwell or strand a held key), explicit
  Shift lock (`ModifierReducer` `"lock"` event) when
  dwelling an already-latched Shift after leave, local dwell in emoji search
  (characters + `BackSpace` + `Escape`), `MENU_APPROACH_GRACE_MS = 350` ms
  diagonal approach grace when moving to a dwell-opened strip, and a
  `POST_PICK_MOVE_PX = 6` px stationary-pointer guard after picking an entry.
  Reusable `DwellTrigger.qml` (thin shell over pure `Dwell.chromeStep`, no
  `MouseArea`) extends latched 1.5× dwell to `ChromeChip`, `Retry`/`Copy`,
  `LanguageMenu`, `EmojiPage`, `SettingsPopover`, and `SettingsResetChip`,
  latching on physical press/click and on becoming active while hovered so
  controls never double-fire or self-toggle. To prevent unintended paste or
  click-free lockout, the header paste chip (hover-to-peek), the Dwell toggle
  switch itself, and the Touch input-profile option are excluded from dwell
  activation; `SettingsPopover` dims the Dwell controls with an explanatory
  hint while the explicit Touch input profile is active.

## Dead ends — do not retry

- Mirroring the seat keymap, or rate-limiting its symptoms (§3).
- `wtype` or any process per keystroke (§1).
- `hyprctl switchxkblayout all`, advancing a guessed device, unfiltered
  `main` (§5).
- Toggling `Socket.connected` to reconnect (§10).
- `hyprctl keyword` under the Lua config: it refuses; use `hyprctl eval`
  with `hl.config({...})`.
- IME or text-input routes: they never reach XWayland and fight layout
  toggles. Blaming the IME was measured wrong twice (§35).
- A helper keymap that differs from the compositor's without handing the
  compositor the same file (§35).
- Running the helper against the session you work in.
- Exotic free keycodes, or levels 3–4 where the layout leaves room, for the
  reserved block; gating it on `foot` or `x11cat`, which resolve keysyms
  themselves (§33).
- Delivering the block to Wine or Proton: Wine knows only Windows VK plus
  modifiers (§33).
- Recommending `grp:caps_toggle`: it breaks layout switching behind fcitx5.
- Disarming armed emoji search on Qt `activeFocus` loss without an overlay
  input shield: under Hyprland `follow_mouse = 1`, simply moving the pointer
  across the gap toward the OSK keys hovers the background window, causing
  `rawSurfaceFocus` to pull keyboard focus off the OnDemand layer mid-hover (§52).
- Keeping `WlrKeyboardFocus.Exclusive` for the whole armed emoji search:
  Hyprland `FocusState::rawWindowFocus` refuses window switches while an
  Exclusive layer exists, blocking hotkey launchers, workspace switches, and
  `refocusLastWindow` (§52).
