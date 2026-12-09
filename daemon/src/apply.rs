//! Commands applied to the device, and every path that lifts a held key.

use std::time::{Duration, Instant};

use wayland_client::Connection;

use crate::keymap::{hash_bytes, read_kb_file_bounded, InstalledKeymap};
use crate::protocol::{caps_reply, Command, Key};
use crate::claims::{Press, Release};
use crate::custody::Custody;
use crate::state::{stamp, Shared, SharedRef};

/// How long a non-modifier code may stay held before the helper lifts it.
/// Fifteen seconds of held backspace is about six hundred
/// repeats; nobody does that with a mouse button, so a hold that long means
/// the panel is alive but wedged.
const DEFAULT_HOLD_CAP: Duration = Duration::from_secs(15);

/// The cap, overridable so the integration seam can assert on it without
/// sleeping fifteen seconds. Read once: a value that changed under a live
/// hold would make the deadline already armed on a client thread a lie.
fn hold_cap() -> Duration {
    static CAP: std::sync::OnceLock<Duration> = std::sync::OnceLock::new();
    *CAP.get_or_init(|| {
        std::env::var("OSKAR_HOLD_CAP_MS")
            .ok()
            .and_then(|raw| raw.trim().parse::<u64>().ok())
            .filter(|ms| *ms > 0)
            .map_or(DEFAULT_HOLD_CAP, Duration::from_millis)
    })
}

/// Whether a group index can be carried by the installed keymap. The
/// caps facts are per-group, so their count is the group count; with nothing
/// installed, no group is valid. An out-of-range `group` from any client is
/// refused without touching device state.
fn group_in_range(group: u32, installed_groups: usize) -> bool {
    installed_groups > 0 && (group as usize) < installed_groups
}

/// Releases whatever a departing client left pressed and, when nothing is
/// held any more, zeroes the modifier mask — so a dropped connection cannot
/// strand the session with a stuck key, while a surviving connection's
/// chord survives a neighbour disconnecting. The whole cleanup runs under
/// one lock acquisition: an emptiness check followed by a separate
/// re-locked `mods` would admit another connection's claim in between and
/// clear the mask out from under it.
pub(crate) fn release_all(shared: &SharedRef, connection: &Connection, conn_id: u64) {
    let mut guard = shared.lock().unwrap();
    let shared = &mut *guard;
    // A device that refuses key commands refuses the cleanup too, and the
    // claims stay for the shutdown release to lift.
    let (Some(keyboard), Some(keymap), true) =
        (shared.keyboard.clone(), shared.installed.as_ref(), shared.accepts_keys())
    else {
        shared.claims.forget(conn_id);
        return;
    };
    let group = shared.group;
    let departure = shared
        .claims
        .drop_connection(conn_id, &keymap.modifier_masks, group);
    for lift in departure.lifts {
        if lift.release {
            keyboard.key(stamp(), lift.code, 0);
        }
        if let Some(mask) = lift.mask {
            keyboard.modifiers(mask, 0, 0, group);
        }
        let _ = connection.flush();
    }
    if departure.zero_mask {
        keyboard.modifiers(0, 0, 0, group);
        let _ = connection.flush();
    }
}

/// When the client thread must next wake to enforce the cap: the earliest
/// expiry among the non-modifier codes this connection is claiming, or `None`
/// when it holds nothing capped. `None` means the read blocks with no deadline
/// at all, which is what keeps this from being a poll — an idle connection
/// wakes zero times, and a holding one wakes once.
pub(crate) fn hold_deadline(shared: &SharedRef, conn_id: u64) -> Option<Instant> {
    let shared = shared.lock().unwrap();
    let masks = shared.installed.as_ref()?;
    shared
        .claims
        .next_deadline(conn_id, hold_cap(), &masks.modifier_masks)
}

/// Lifts every non-modifier code held past the cap, whichever connection
/// claims it; `conn_id` is the connection whose thread enforces it.
pub(crate) fn expire_stuck_keys(shared: &SharedRef, connection: &Connection, conn_id: u64) {
    let mut shared = shared.lock().unwrap();
    let cap = hold_cap();
    let Some(keyboard) = shared.keyboard.clone() else {
        return;
    };
    let shared = &mut *shared;
    let Some(keymap) = shared.installed.as_ref() else {
        return;
    };
    let expired = shared
        .claims
        .expire(conn_id, Instant::now(), cap, &keymap.modifier_masks);
    if expired.is_empty() {
        return;
    }
    for code in &expired {
        keyboard.key(stamp(), *code, 0);
        eprintln!(
            "releasing stuck key {code} held past {} ms",
            cap.as_millis()
        );
    }
    let _ = connection.flush();
}

/// Lifts every code the device is holding, zeroes the modifier mask and
/// flushes, so nothing is left pressed when this process stops.
///
/// Every other way of losing a hold is already covered — a departing client
/// runs `release_all`, a wedged one is caught by the cap in
/// `expire_stuck_keys`, a keymap-changing configure drains in
/// `install_config` — and all three run on a thread that dies with the
/// process. Hyprland does not lift a destroyed keyboard's presses, so without
/// this a SIGTERM mid-press leaves the key repeating for the rest of the
/// session, and a restarted helper cannot clear it (its keyboard is a new
/// object).
///
/// Unconditional rather than per-claim, like the cap: the device holds a key
/// once, so lifting it means dropping every claim on it. Modifiers are not
/// exempt here — the cap exempts them because a locked Shift is meant to stay
/// down, and that reason ends with the process.
///
/// Returns the codes it lifted, so the caller can say what happened rather
/// than claim a release that had nothing to release.
pub(crate) fn release_everything(shared_arc: &SharedRef, connection: &Connection) -> Vec<u32> {
    // Close the command gate under the lock used by every command. From
    // this instant a client thread can only receive `err shutting down`;
    // a command already under the lock completes or is refused, and
    // nothing new starts while the release round-trips — the gate closes
    // first precisely so the release is the last writer.
    {
        let mut shared = shared_arc.lock().unwrap();
        shared.shutting_down = true;
    }
    let mut shared = shared_arc.lock().unwrap();
    let Some(keyboard) = shared.keyboard.clone() else {
        return Vec::new();
    };
    let held = shared.claims.drain();
    for code in &held {
        keyboard.key(stamp(), *code, 0);
    }
    keyboard.modifiers(0, 0, 0, shared.group);
    // The lock is dropped before the round trip: it blocks on the compositor,
    // and holding `shared` across that would stall any client thread still
    // serving a line.
    drop(shared);
    // A round trip, not a flush. `flush` only writes the bytes; the process
    // then exits and closes the connection, and a compositor that reaches the
    // disconnect with the release still unread destroys the virtual keyboard
    // holding the key. The sync callback is the proof that the compositor
    // processed the release before this process leaves.
    let _ = connection.roundtrip();
    held
}

pub(crate) fn apply(
    shared: &SharedRef,
    custody: &Custody,
    connection: &Connection,
    command: Command,
    conn_id: u64,
) -> String {
    // Every command runs under the lock; the lock is held only for bounded
    // work — compiles pay the churn budget at the gate.
    let mut guard = shared.lock().unwrap();
    apply_locked(&mut guard, custody, connection, command, conn_id)
}

fn apply_locked(
    shared: &mut Shared,
    custody: &Custody,
    connection: &Connection,
    command: Command,
    conn_id: u64,
) -> String {
    if shared.shutting_down {
        return "err shutting down".to_string();
    }
    if let Command::Configure(mut config) = command {
        // The user's own `kb_file` source is recorded first, in this same
        // typing-lock acquisition as the gate check above and the install
        // below (`Custody` states the orderings this keeps).
        custody.note_configure(&config.kb_file);
        // Never treat our own published keymap as an input file: the
        // compositor's RMLVO is the source and the published file is only
        // ever this helper's output. Normalizing it here keeps `keeps_keymap`
        // consistent after `share` and avoids reading or hashing our own file.
        if custody.is_published(&config.kb_file) {
            config.kb_file.clear();
        }
        // A group the configure's own map cannot carry is refused whole,
        // with no device state changed. Bounded by the incoming map, never
        // the installed one, or a correct grow (one group to two) would be
        // refused. A custom keymap's groups are asked of the one bounded
        // snapshot that will also be installed, so the ceiling and the map
        // cannot describe two different files.
        let kb_file_bytes = if config.kb_file.is_empty() {
            None
        } else {
            match read_kb_file_bounded(&config.kb_file) {
                Some(bytes) => Some(bytes),
                // Unreadable now is refused now: the install would refuse
                // the same map one round later anyway.
                None => return "err cannot configure keymap".to_string(),
            }
        };
        // An unchanged keymap skips the ceiling compile entirely, so group
        // flips never pay a compile under the lock. The installed map's own
        // group count is the ceiling that fits it.
        let mark = kb_file_bytes.as_deref().map(hash_bytes);
        let unchanged = shared.keeps_keymap(&config, mark);
        if !unchanged {
            // Compile attempts pay the churn budget here, before any work,
            // so a file engineered to fail late in parse is still rate
            // limited. This is the only churn accounting.
            let now = Instant::now();
            while shared
                .uploads
                .front()
                .is_some_and(|at| now.duration_since(*at) > Duration::from_secs(10))
            {
                shared.uploads.pop_front();
            }
            if shared.uploads.len() >= 4 {
                eprintln!("refusing excessive keymap reconfiguration");
                return "err cannot configure keymap".to_string();
            }
            shared.uploads.push_back(now);
        }
        // One compile serves the whole changed path: the ceiling counts it,
        // the install uploads it. Two compiles would cost double under the
        // lock and could disagree if the system xkb database changed in
        // between; one value makes the ceiling the installed map's count.
        let installed = if unchanged {
            if !group_in_range(config.group, shared.groups().max(1)) {
                return "err bad group".to_string();
            }
            shared.regroup(&config);
            true
        } else {
            let Some(keymap) = InstalledKeymap::compile(&config, kb_file_bytes.as_deref()) else {
                return "err cannot configure keymap".to_string();
            };
            if !group_in_range(config.group, keymap.groups.max(1)) {
                return "err bad group".to_string();
            }
            shared.install(keymap, custody)
        };
        let _ = connection.flush();
        // The generation rides on the reply: it is what the
        // panel correlates its keycap facts against, and a same-keymap
        // reconfigure deliberately answers with the generation it kept.
        return if installed {
            format!("configured\t{}", shared.caps_gen)
        } else {
            "err cannot configure keymap".to_string()
        };
    }

    let Some(keyboard) = shared.keyboard.as_ref() else {
        return "err no virtual keyboard".to_string();
    };
    if !shared.has_keymap() {
        return "err no keymap yet".to_string();
    }

    // Held-key bookkeeping below mutates `shared`, so drop the borrow the
    // proxy carries by cloning it — proxies are cheap handles.
    let keyboard = keyboard.clone();

    // Codes go out as evdev numbers, the xkb keycode minus 8.
    let resolve = |key: &Key| match key {
        Key::Code(code) => Some(*code),
        Key::Name(name) => shared
            .installed
            .as_ref()
            .and_then(|keymap| keymap.codes.get(name))
            .copied(),
    };

    let mut pressed = None;
    let mut released = None;

    match command {
        // A tap participates in the same ownership as down/up: while any
        // connection holds the code, the key is down, so the compositor
        // would drop the duplicate press and the tap's release would lift
        // someone else's hold. Neither is sent; the claim is left alone.
        Command::Tap(ref key) => match resolve(key) {
            Some(code) => {
                if shared.claims.is_held(code) {
                    return "err key held".to_string();
                }
                keyboard.key(stamp(), code, 1);
                keyboard.key(stamp(), code, 0);
            }
            None => return "err unknown key".to_string(),
        },
        Command::Down(ref key) => match resolve(key) {
            Some(code) => {
                if shared.claims.down(conn_id, code, Instant::now()) == Press::Pressed {
                    keyboard.key(stamp(), code, 1);
                }
                pressed = Some(code);
            }
            None => return "err unknown key".to_string(),
        },
        Command::Up(ref key) => match resolve(key) {
            Some(code) => {
                match shared.claims.up(conn_id, code) {
                    Release::NotHolding => return "err not holding".to_string(),
                    outcome if outcome.sends_release() => keyboard.key(stamp(), code, 0),
                    _ => {}
                }
                released = Some(code);
            }
            None => return "err unknown key".to_string(),
        },
        // The group rides along with every modifier update: dropping it would
        // silently reset the device to the first layout.
        Command::Mods(mask) => keyboard.modifiers(mask, 0, 0, shared.group),
        // A language switch mid-chord must not drop what is held, so the
        // group goes out alongside the mask the held keys imply rather than
        // alongside a zero.
        Command::Group(group) => {
            if !group_in_range(group, shared.groups()) {
                return "err bad group".to_string();
            }
            let keyboard = keyboard.clone();
            shared.group = group;
            keyboard.modifiers(shared.modifier_mask(), 0, 0, group);
        }
        // Facts, not keys: nothing is pressed, nothing is held, and the
        // answer is read out of the installed keymap's pre-resolved records.
        // The group is validated rather than wrapped — xkb would silently
        // answer another group's facts for a past-the-count group.
        Command::Caps { group, positions } => {
            let _ = keyboard;
            let per_group = shared
                .installed
                .as_ref()
                .map_or(&[][..], |keymap| keymap.caps_per_group.as_slice());
            return match caps_reply(shared.caps_gen, per_group, group, &positions) {
                Some(reply) => reply,
                None => "err bad group".to_string(),
            };
        }
        Command::Configure(_) => unreachable!("handled above"),
    }

    // A key event carries no modifier state of its own. The compositor learns
    // what is held from `modifiers` and from nothing else, so a chord that was
    // only ever pressed and released arrives modifierless (`down LFSH / tap
    // AD01 / up LFSH` would type `q`). Re-assert the mask whenever a modifier
    // code goes down or comes up, and the tap in between lands under it.
    if let Some(code) = pressed.or(released) {
        if shared.is_modifier(code) {
            keyboard.modifiers(shared.modifier_mask(), 0, 0, shared.group);
        }
    }

    // Requests sit in the connection buffer until flushed, and the event loop
    // may be parked with nothing to wake it, so flush here rather than hoping
    // it happens soon.
    let _ = connection.flush();
    "ok".to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::parse;

    /// Shutdown closes the command gate before it releases anything, so the
    /// release is the last writer: every command after it — a keystroke
    /// included — is refused with `err shutting down` and never reaches the
    /// device. Neither path touches the connection (no keyboard is bound
    /// yet), so an unconnected socket pair stands in for the compositor.
    #[test]
    fn shutdown_refuses_every_later_command() {
        let (ours, _theirs) = std::os::unix::net::UnixStream::pair().unwrap();
        let connection = Connection::from_socket(ours).unwrap();
        let shared: SharedRef = std::sync::Arc::new(std::sync::Mutex::new(Shared::default()));
        let scratch = std::env::temp_dir().join(format!("osk-apply-gate-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&scratch);
        std::fs::create_dir_all(&scratch).unwrap();
        let custody = Custody::new(crate::custody::OwnFiles::in_dir(&scratch));
        assert_ne!(
            apply(&shared, &custody, &connection, Command::Mods(0), 1),
            "err shutting down",
            "an open gate serves commands"
        );
        assert!(release_everything(&shared, &connection).is_empty());
        assert!(shared.lock().unwrap().shutting_down, "the release closes the gate");
        for command in [Command::Mods(0), Command::Group(0), parse("tap AD01").unwrap()] {
            assert_eq!(apply(&shared, &custody, &connection, command, 1), "err shutting down");
        }
        // A refused configure records nothing: the shutdown restore reads
        // the record, and one changed after that read would be a value
        // nobody puts back.
        crate::custody::persist_user_source(&scratch, Some("/home/u/custom.xkb")).unwrap();
        for kb_file in ["/home/u/other.xkb", ""] {
            assert_eq!(
                apply(&shared, &custody, &connection, configure_of(kb_file), 1),
                "err shutting down"
            );
        }
        assert_eq!(
            std::fs::read_to_string(scratch.join("user-keymap-source")).unwrap(),
            "/home/u/custom.xkb\n"
        );
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// A scratch custody, a connection nothing reads and an empty state.
    fn rig(tag: &str) -> (SharedRef, Custody, Connection, std::path::PathBuf) {
        let (ours, theirs) = std::os::unix::net::UnixStream::pair().unwrap();
        std::mem::forget(theirs);
        let connection = Connection::from_socket(ours).unwrap();
        let shared: SharedRef = std::sync::Arc::new(std::sync::Mutex::new(Shared::default()));
        let scratch = std::env::temp_dir().join(format!("osk-apply-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&scratch);
        std::fs::create_dir_all(&scratch).unwrap();
        let custody = Custody::new(crate::custody::OwnFiles::in_dir(&scratch));
        (shared, custody, connection, scratch)
    }

    /// Puts a FIFO where the record is staged, so the record write blocks
    /// until `unstall` reads it; nothing else a configure does opens it.
    fn stall_the_record(dir: &std::path::Path) -> std::path::PathBuf {
        let staging = dir.join(format!("user-keymap-source.tmp-{}", std::process::id()));
        let c_path = std::ffi::CString::new(staging.to_string_lossy().as_bytes()).unwrap();
        // SAFETY: a valid NUL-terminated path.
        assert_eq!(unsafe { libc::mkfifo(c_path.as_ptr(), 0o600) }, 0);
        staging
    }

    fn unstall(staging: &std::path::Path) {
        use std::io::Read;
        let mut sink = Vec::new();
        let _ = std::fs::File::open(staging).and_then(|mut fifo| fifo.read_to_end(&mut sink));
    }

    fn configure_of(kb_file: &str) -> Command {
        Command::Configure(crate::keymap::XkbConfig {
            kb_file: kb_file.into(),
            ..Default::default()
        })
    }

    /// A configure's record and its answer are one typing-lock acquisition:
    /// while the record is being written nothing else may take the lock,
    /// so another configure cannot install between this one's record and
    /// its install, and the shutdown gate cannot close between them — a
    /// configure that recorded is never answered `err shutting down`.
    #[test]
    fn a_configure_records_and_answers_under_one_typing_lock() {
        let (shared, custody, connection, scratch) = rig("record-lock");
        let staging = stall_the_record(&scratch);
        let (locked, reply) = std::thread::scope(|scope| {
            let configure = scope.spawn(|| {
                apply(&shared, &custody, &connection, configure_of("/nonexistent-osk/a.xkb"), 1)
            });
            std::thread::sleep(Duration::from_millis(300));
            let locked = matches!(shared.try_lock(), Err(std::sync::TryLockError::WouldBlock));
            let gate = scope.spawn(|| shared.lock().unwrap().shutting_down = true);
            std::thread::sleep(Duration::from_millis(100));
            unstall(&staging);
            let reply = configure.join().unwrap();
            gate.join().unwrap();
            (locked, reply)
        });
        assert!(locked, "the record is written under the typing lock");
        assert!(
            std::fs::symlink_metadata(scratch.join("user-keymap-source")).is_ok(),
            "the configure recorded its source"
        );
        assert_eq!(
            reply, "err cannot configure keymap",
            "a configure that recorded is answered for its own keymap, never refused by the gate"
        );
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// The value the exit watchdog prints never waits on a record write:
    /// a configure stuck in the filesystem holds no lock the watchdog needs.
    #[test]
    fn the_watchdog_value_never_waits_on_a_stalled_record() {
        let (shared, custody, connection, scratch) = rig("record-watchdog");
        let custody = std::sync::Arc::new(custody);
        let staging = stall_the_record(&scratch);
        let answered = std::thread::scope(|scope| {
            scope.spawn(|| {
                apply(&shared, &custody, &connection, configure_of("/nonexistent-osk/a.xkb"), 1)
            });
            std::thread::sleep(Duration::from_millis(300));
            // Detached: a value that waits is the failure, and must not
            // hold the suite up behind it.
            let (tx, rx) = std::sync::mpsc::channel();
            let watchdog = std::sync::Arc::clone(&custody);
            std::thread::spawn(move || {
                let _ = tx.send(watchdog.shutdown_value());
            });
            let answered = rx.recv_timeout(Duration::from_secs(1));
            unstall(&staging);
            answered
        });
        assert_eq!(answered, Ok(String::new()), "nothing recorded yet, and no wait");
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// decisions §3, through the socket's configure branch: a configure for
    /// the keymap already installed compiles nothing, keeps the generation
    /// and only moves the group.
    #[test]
    fn an_identical_socket_configure_compiles_nothing_and_keeps_the_generation() {
        let (shared, custody, connection, scratch) = rig("same-keymap");
        let config = crate::keymap::XkbConfig {
            layouts: "us,ua".into(),
            ..Default::default()
        };
        {
            let mut state = shared.lock().unwrap();
            state.installed = InstalledKeymap::compile(&config, None);
            state.caps_gen = 1;
        }
        let regrouped = crate::keymap::XkbConfig {
            group: 1,
            ..config.clone()
        };
        let before = crate::keymap::xkb_compiles();
        assert_eq!(
            apply(&shared, &custody, &connection, Command::Configure(regrouped), 1),
            "configured\t1"
        );
        assert_eq!(crate::keymap::xkb_compiles(), before, "an identical configure compiles nothing");
        let state = shared.lock().unwrap();
        assert_eq!(state.caps_gen, 1, "and keeps the generation");
        assert_eq!(state.group, 1);
        drop(state);
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// The installed keymap's group count is the authority for what a
    /// `group` command may carry. Nothing installed
    /// (an empty caps table) validates nothing.
    #[test]
    fn group_bounds_come_from_the_installed_keymap() {
        assert!(group_in_range(0, 1), "a one-group map carries group 0");
        assert!(group_in_range(1, 2));
        assert!(!group_in_range(2, 2), "two groups stop before 2");
        assert!(!group_in_range(9, 2));
        assert!(!group_in_range(0, 0), "nothing installed validates nothing");
    }

    #[test]
    fn a_configures_group_is_bounded_by_its_own_compiled_map() {
        // The incoming map is the authority: the ceiling counts what the
        // configure compiles to, never the declaration — classic evdev drops
        // layouts past the fourth. A grow from one group to two must not be
        // refused for the old map's count.
        let count = |layouts: &str| {
            match parse(&format!("configure\tevdev\tpc105\t{layouts}\t\t\t\t0")) {
                Some(Command::Configure(config)) => {
                    InstalledKeymap::compile(&config, None)
                        .expect("the fixture compiles")
                        .groups
                }
                other => panic!("expected a configure, got {other:?}"),
            }
        };
        assert_eq!(count("us"), 1);
        assert_eq!(count("us,ua"), 2);
        assert_eq!(count("us,ua,de,ru"), 4);
        // Separators are not layouts; a file-only configure still
        // compiles one group and carries group 0.
        assert_eq!(count("us,"), 1);
        assert!(group_in_range(1, 2));
        assert!(!group_in_range(2, 2), "two groups stop before 2");
        assert!(group_in_range(0, 1));
    }

    /// The RMLVO ceiling counts the compiled map, never the declaration —
    /// classic evdev rules resolve only layout[1..=4], so five declared
    /// layouts compile to four groups and a group-4 configure must be
    /// refused, or it would type group 0's alphabet under the fifth
    /// language's name. This is the path apply's configure arm walks.
    #[test]
    fn rmlvo_ceiling_counts_the_compiled_map_not_the_declaration() {
        let layouts = "us,ru,ua,it,fr";
        let declared = layouts.split(',').filter(|s| !s.trim().is_empty()).count();
        assert_eq!(declared, 5, "the fixture must declare five");
        match parse("configure\tevdev\tpc105\tus,ru,ua,it,fr\t\t\t\t0") {
            Some(Command::Configure(config)) => {
                let keymap = InstalledKeymap::compile(&config, None)
                    .expect("the five-layout declaration compiles");
                assert_eq!(keymap.groups, 4);
                assert_eq!(keymap.caps_per_group.len(), 4);
            }
            other => panic!("expected a configure, got {other:?}"),
        }
    }

    #[test]
    fn configure_naming_our_published_keymap_uses_rmlvo_without_reading_it() {
        let (shared, custody, connection, scratch) = rig("published-rmlvo");
        let config = crate::keymap::XkbConfig {
            layouts: "us,ua".into(),
            ..Default::default()
        };
        {
            let mut state = shared.lock().unwrap();
            state.installed = InstalledKeymap::compile(&config, None);
            state.caps_gen = 1;
        }
        // After `share`, the compositor reports our own published keymap.xkb;
        // the panel echoes that path on configure, even before/without reading it.
        let published = scratch.join("keymap.xkb").to_string_lossy().to_string();
        let echoed = crate::keymap::XkbConfig {
            kb_file: published,
            group: 1,
            ..config.clone()
        };
        let before = crate::keymap::xkb_compiles();
        let reply = apply(&shared, &custody, &connection, Command::Configure(echoed), 1);
        assert_eq!(reply, "configured\t1", "echoing our published path must regroup, not fail");
        assert_eq!(crate::keymap::xkb_compiles(), before, "same RMLVO must compile nothing");
        let _ = std::fs::remove_dir_all(scratch);
    }
}
