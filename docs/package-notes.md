# OSKar package notes

This package installs the helper, its user unit, the runtime plugin
payload and one lifecycle command. Installation is files only — a
package hook runs as root and must not guess a user's session bus — so
activation is one explicit, idempotent user command:

```bash
oskar setup
```

## Layout

- `/usr/bin/oskar` — the lifecycle command (setup / upgrade /
  status / teardown)
- `/usr/lib/oskar/oskar-daemon` — the input helper
- `/usr/lib/systemd/user/oskar.service` — the user unit (already
  points at the packaged helper)
- `/usr/share/oskar/plugin/` — the runtime QML/JS/assets payload

## The lifecycle

- **`oskar setup`** — preflight dependencies; register exactly
  `/usr/share/oskar/plugin` under the stable plugin id
  `io.github.vladkarok.oskar`; rescan; enable the plugin through the
  official Omarchy commands; daemon-reload; enable/start the user
  service. Idempotent: on an already-correct setup it converges (it may
  restart a healthy helper in a live session; the end state is the same;
  on a source install with neither `cargo` nor `--prebuilt <tarball>`,
  it registers/enables the panel, reports the existing helper was kept,
  and exits 1). A source
  install's `~/.config/systemd/user` unit overrides the packaged one —
  setup refuses while it stands and `setup --migrate-source` moves it
  aside (kept, renamed `*.migrated-<timestamp>`) and removes
  `~/.local/libexec/oskar-daemon` and `~/.local/bin/oskar` — each only
  when the install record proves it OSKar's and unchanged. A user unit
  named `oskar.service` that the record does not prove is not a source
  install: setup stops, says so, and leaves it for the user to rename or
  remove; no flag moves it.
- **`oskar upgrade`** — after a package or source update: daemon-reload,
  restart the helper in a live session, restart the shell so the
  keep-loaded panel reloads its QML. Reports each phase; safe to rerun.
  On a source install without `cargo` or `--prebuilt <tarball>`, the old
  helper is kept, the unit and shell still restart for the updated panel,
  and `oskar upgrade` reports that the helper was not updated and exits 1.
- **`oskar status`** — payload, registration target, plugin
  enabled state, unit enabled/active, socket presence, protocol
  compatibility. Read-only.
- **`oskar teardown`** — disable the plugin through Omarchy,
  stop the unit and remove only the enablement links that point at
  OSKar's own unit file, unlink the registration — but only a
  registration whose target is the packaged payload (a git clone or a
  developer checkout is left untouched). Config
  (`~/.config/oskar`) and state (`~/.local/state/oskar`) are
  the user's and survive everything, including removal.

## Source installs

A checkout lives on the same command: `install.sh` installs the helper,
the user unit, and links `bin/oskar` into `~/.local/bin`, where it
manages that checkout (payload = the checkout, helper = `~/.local`).
Both worlds never coexist silently — see `setup --migrate-source`.

## Dependency contract

Hard: `omarchy` (the shell this panel is built for), `hyprland`,
`quickshell`, `qt6-declarative>=6.12.1`, `jq`, `util-linux` (`setpriv`
ends the clipboard watcher with the shell), `wl-clipboard` (the paste
chip and every emoji pick's clipboard transaction execute
`wl-copy`/`wl-paste`), `libxkbcommon` (the helper links it), `gcc-libs`,
`glibc`. Optional: `qt6-multimedia` and `ffmpeg` together provide the
key-click sound.

## Proven

The full acceptance choreography (clean install → status → setup ×2 →
protocol → upgrade → teardown ×2 → reinstall → legacy source migration →
cold boot, plus a clean-chroot build and namcap/ldd inspection) runs
green in the lab VM via `tools/package-test.sh <phase>`; the 2026-09-13
run is recorded on ticket 32.

## Publish-day checklist (owner-gated)

- [x] RENAME FIRST (ticket 59): the tree ships as `oskar` — package,
      plugin id, service, paths, strings — before the public push.
      Done 2026-09-17: the sweep renamed package, binary, payload dirs,
      unit, plugin id, socket/keymap paths, log prefix and UI strings.
      Nothing was published under the old name, so nothing walks it
      (decisions §112). The GitHub repo is created/renamed to `oskar` at publish (still
      owner-gated); the council's record and collision checks live in
      .scratch/next-iteration/evidence/naming-council/.

- [x] README's `<REPOSITORY-URL>` placeholder in the Install section
      replaced with the public clone URL (added by the ticket-47
      review; a stranger could not acquire the tree without it).
- [ ] The AUR path promoted to primary in README's Install section.
- [ ] F7 hygiene: after `pacman -R oskar`, no unowned files may
      remain under /usr/share/oskar (the 0.1.0-2 pkgrel once
      left LanguageControl.js/HoldColumn.js behind — file-list drift
      between pkgrels; verify with `pacman -Ql` vs the tree before
      tagging — `oskar doctor` names any strays in its
      version-drift check).
- [ ] Fresh-lab-boot emoji legs re-run (ticket 44's lab anomaly: the
      churned lab's Hyprland drops post-first keymap uploads; the host
      is exonerated by live evidence).

## Branch archaeology (for the public repo)

The pre-publish history carried working branches; they are retired as
archive tags so the public repo shows one clean line:

- `archive/pre-v1.1-squash` — the v1-era tree before its squash
  (247 commits; kept deliberately, see the squash's own commit).
- `archive/spec-v1-keyboard` — the v1 spec era branch (61 commits,
  pre-oskar naming).
- `archive/spec-v1.1-fixes` — the audited round at its final
  pre-merge state (master contains it; the tag marks the tip).

The old-name working branches (`spec/v1.1-fixes`, `spec/v1-keyboard`
on the old origin) can be deleted on the AUR/publish day; the tags
keep every commit reachable.
