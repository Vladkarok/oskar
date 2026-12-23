# Security policy

## Report

Report security issues privately via GitHub Security Advisories
(`https://github.com/Vladkarok/oskar/security/advisories/new`) rather
than opening a public issue. There is no bug bounty — there is gratitude
and fast fixes.

## Posture (audited 2026-09-18, on the pre-release tree)

Two independent adversarial LLM reviews (models from different labs,
both with full tree access — not an external human security firm)
converged: **needs-hardening, core sound**. The full findings
and their fixes live in the commits of 2026-09-18; the shape:

**What held up under audit** — no XKB injection (configure payloads
are compiled under keycode and cleanliness gates and re-proved against
the compiled map; the typed-payload keysym engine is gone with §91); no
shell interpolation on any clipboard path (argv arrays throughout); a
strict allowlist config parser with prototype-pollution defense; an
offline, checksum-gated emoji generator; no root, setuid, udev rules,
or network listener anywhere; a systemd sandbox (`ProtectSystem=
strict`, `ProtectHome=read-only`, `PrivateTmp`) that contains the
daemon's own sloppy writes.

**What the audits found and 2026-09-18 fixed:**

- **Lua injection through the keymap path** — a crafted filename
  escaped the `hyprctl eval` string literal; both auditors flagged it,
  one proved it in a stub. Fixed: `Session.luaQuote` seals every
  interpolation into Lua literals (quotes, backslashes, control bytes
  escaped; double quotes covered for the bash layer), and the share
  path rides positional arguments instead of spliced strings. Since
  protocol 7 the panel builds no Lua and spawns no shell for the seat:
  the helper talks to the compositor's socket directly and seals the one
  literal itself (`lua_quote` in `daemon/src/hyprland.rs`, pinned by its
  unit tests).
- **Five writes could kill the keyboard permanently** — an unbounded
  line plus `MemoryMax` plus `StartLimitBurst` meant a same-user
  client could OOM-loop the unit into `failed`, and a user who types
  through OSKar cannot type their way out. Fixed with a manual
  chunked read loop (the first cut's post-hoc length check missed an
  active newline-free stream — the cross-round caught it): every
  read is capped at one 8 KiB buffer, the frame cap is enforced per
  chunk, overflow answers `err line too long` and closes.
- **Slot starvation** — four idle connections held every slot forever
  while the socket stayed alive (the panel reported the helper
  healthy). Fixed with an ABSOLUTE 5-second connect-to-`hello`
  deadline (a renewable timeout evicted no one — the cross-round's
  catch) and a loud `err too many clients` on refusal. A post-handshake
  connection silent for 60 s is dropped through the ordinary release
  path (§107): the panel's never-stopping probe speaks every 15 s and
  never trips it; a hung same-user client cannot park a slot for the
  process lifetime.
- **Socket-directory pre-bind impersonation** — the daemon refuses to
  serve from any runtime directory it does not solely own (uid +
  0700 asserted at start; explicit mode on create). Residual, stated
  plainly: a same-user attacker who binds their own socket before the
  daemon's first start still races it — the panel does not yet verify
  the peer; the same-user boundary is the actual wall.
- **Clipboard preview rich text** — a text/plain payload with a
  remote image tag could make the preview issue a network request.
  Fixed: `Text.PlainText`, always; `wl-copy` takes the text on stdin, never in argv; every
  `wl-paste` reader is stream-capped at 64 KiB + 1 sentinel byte
  (snapshots accept up to 64 KiB inclusive and reject embedded NUL bytes;
  local paste fields truncate at the reader cap) so a malicious
  clipboard owner cannot balloon the shell's memory through the
  collector.
- **Dev-tool surfaces** — the nested-lab harness used a predictable
  `/tmp` path (now `mktemp -d` exclusive); the wall's logs are
  private; CI pins its action by commit SHA, declares
  `permissions: contents: read`, and persists no credentials; the
  panel no longer falls back to a predictable `/tmp` sound file.

**Later hardening (0.3.1–0.4.6):**

- **Qt clipboard read-on-change guard (QTBUG-149610)** — `install.sh`
  and `oskar setup`/`upgrade` require `qt6-declarative >= 6.12.1` via
  `pacman -T` before touching any file or service, and at runtime every
  colour-field `TextInput` stays read-only and non-focusable, and the
  emoji search constructs no `TextInput` at all (a `Loader` gated on the
  check), until `SettingsLayer.qml` verifies `libQt6Quick.so >= 6.12.1`
  from `/proc/self/maps` (read once, parsed in memory, then dropped).
  Paste chords
  (`Ctrl+V`, `Shift+Insert`) route through the bounded reader;
  middle-click paste stays disabled.
- **Pinned prebuilt helper verification** — `prebuilt.sha256` pins each
  release's prebuilt helper archive to its commit. `install.sh
  --prebuilt` snapshots the archive into a private `0700` work
  directory, verifies its SHA256 against `prebuilt.sha256`, and refuses
  to extract any modified, mismatched, or unverified archive (even
  under `--force`).
- **Optional dictation hand-off** — `DictationHost.qml` validates the
  backend name against Omarchy's own pattern, passes it only as `$1`
  after `--` during availability probes, spawns zero processes on
  steady-state panel re-opens, and triggers toggling only through the
  fixed argv `["timeout", "-k", "2", "60", "omarchy-dictation", "toggle"]`
  (no shell). On its 60 s deadline `timeout` sends SIGTERM to the
  wrapper's process group (and SIGKILL 2 s later while `timeout` is
  still waiting on the wrapper); on unload OSKar asks Quickshell to stop
  `timeout`, which forwards SIGTERM to the group only if it receives
  SIGTERM before Quickshell kills `timeout` directly, and OSKar sends
  no other signal. An adapter that ignores SIGTERM or outlives `timeout`
  or the shell's exit stays under Omarchy's dictation backend and can
  still finish, including pasting a transcript: backends such as
  `omarchy-dictation-hex` start a long-lived daemon (`hex start`) that
  OSKar must not kill, so there is no cgroup or `kill -- -pgid`
  teardown. The chip also fires on dwell
  when dwell is on. OSKar captures no audio, but a cloud backend
  configured in Omarchy (Superwhisper in Cloud mode, for example) may
  send audio off the device after the hand-off.
- **Fail-closed clipboard MIME checks & helper/build hardening** — both
  `READ_SCRIPT` and `COUNT_SCRIPT` check `wl-paste --list-types` before
  and after reading and exit closed (code 4, printing nothing) if either
  listing fails; `PrivateSaves` bounds every directory-creation and
  atomic-write process under `timeout -k 2 10`; the helper compiles with
  `panic = "abort"` and `systemd/oskar.service` sets `LimitCORE=0`;
  hotplugged devices pass a sysfs libinput group fallback plus bounded
  udev recheck; both `install.sh` and `Makefile` pin Cargo's target
  directory and host triple; and `bin/oskar` strictly validates the
  install record before trusting or migrating it.

**What OSKar changes outside its own directories** — installed files,
settings files, the clipboard, Hyprland runtime settings — what it puts
back, and what a crash leaves behind, is listed in README.md, "What
OSKar changes on your system". That list is the contract.

**The honest boundary**: OSKar is a same-user tool. The control socket
is reachable by anything running as you — that is the design, and the
0700 runtime directory is the wall other users cannot cross. Root sees
everything, as root always does.
