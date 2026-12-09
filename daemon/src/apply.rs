//! The helper's typing core: virtual keyboard state, commands applied to
//! the device, and every path that lifts a held key.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::claims::{Claims, Press, Release};
use crate::custody::Custody;
use crate::keymap::{hash_bytes, read_kb_file_bounded, InstalledKeymap, XkbConfig};
use crate::protocol::{caps_reply, Command, Key};

/// The narrow seam between the typing core and the Wayland virtual keyboard.
/// Production binds `WaylandKeyboard` (in `state.rs`); tests bind a recording
/// fake so every live command, Claim interaction, Churn ceiling and §118
/// `locked = 0` invariant runs directly in `cargo test`.
pub(crate) trait VirtualKeyboard: Send + Sync {
    fn key(&self, time: u32, code: u32, state: u32);
    fn modifiers(&self, depressed: u32, latched: u32, locked: u32, group: u32);
    fn upload_keymap(&self, text: &str) -> std::io::Result<()>;
    fn flush(&self);
    fn roundtrip(&self);
}

fn stamp() -> u32 {
    static COUNTER: AtomicU32 = AtomicU32::new(1);
    COUNTER.fetch_add(1, Ordering::Relaxed)
}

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

/// Private state guarded by `TypingCore`'s single typing lock.
#[derive(Default)]
struct Inner {
    keyboard: Option<Arc<dyn VirtualKeyboard>>,
    /// Set before shutdown releases the device. Socket threads may still have
    /// buffered commands, but none may mutate the keyboard after this point.
    shutting_down: bool,
    /// The keymap the device was last given, with every fact read off it.
    /// A virtual keyboard drops key events until it has been given one, so
    /// `None` is a device that cannot type yet. Replaced whole by `install`,
    /// so its text, codes, masks and caps records always describe one keymap.
    installed: Option<InstalledKeymap>,
    /// The generation stamped on every keycap-facts reply: the number of
    /// keymap installs this process has performed. A same-keymap reconfigure
    /// keeps it (the installed keymap did not change), a changed one bumps it
    /// together with `installed`.
    caps_gen: u64,
    /// Which compiled layout is active.
    group: u32,
    /// Evdev codes held at the device, with the connections claiming each.
    claims: Claims,
    /// Timestamps of recent changed-keymap compile attempts for churn gating.
    uploads: VecDeque<Instant>,
}

impl Inner {
    fn has_keymap(&self) -> bool {
        self.installed
            .as_ref()
            .is_some_and(|keymap| !keymap.codes.is_empty())
    }

    fn is_ready(&self) -> bool {
        self.keyboard.is_some() && self.has_keymap()
    }

    fn accepts_keys(&self) -> bool {
        !self.shutting_down && self.is_ready()
    }

    fn groups(&self) -> usize {
        self.installed.as_ref().map_or(0, |keymap| keymap.groups)
    }

    fn is_modifier(&self, code: u32) -> bool {
        self.installed
            .as_ref()
            .is_some_and(|keymap| keymap.modifier_masks.contains_key(&code))
    }

    fn keeps_keymap(&self, config: &XkbConfig, kb_file_mark: Option<u64>) -> bool {
        self.installed
            .as_ref()
            .is_some_and(|keymap| keymap.is_same(config, kb_file_mark))
    }

    /// The modifier mask the device should be reporting: every bit carried by
    /// a code some connection currently holds, read at the group the device is
    /// typing in (`Claims::modifier_mask`).
    fn modifier_mask(&self) -> u32 {
        self.installed.as_ref().map_or(0, |keymap| {
            self.claims.modifier_mask(&keymap.modifier_masks, self.group)
        })
    }

    /// The same-keymap reconfigure: nothing is compiled and the generation
    /// is kept (decisions §3).
    fn regroup(&mut self, config: &XkbConfig) {
        // A same-keymap reconfigure is only ever a group change: the
        // device state was never reset, so whatever a client's chord
        // holds must survive the swap. The group rides on the same
        // request as the mask, so the mask goes back out with it.
        if self.group != config.group {
            self.group = config.group;
            if let Some(keyboard) = self.keyboard.as_ref() {
                keyboard.modifiers(self.modifier_mask(), 0, 0, self.group);
            }
            // Logged because the failure this catches is invisible from
            // both ends: the panel believes it asked, the compositor
            // believes it was told, and the user is the only one who
            // finds out — by typing the previous alphabet.
            eprintln!("group -> {}", self.group);
        }
        if let Some(installed) = self.installed.as_mut() {
            installed.config = config.clone();
        }
    }

    /// Uploads a compiled keymap and makes it the installed one.
    fn install(&mut self, keymap: InstalledKeymap, custody: &Custody) -> bool {
        // The churn budget is paid by apply's configure gate, before any
        // compile attempt — counting it here again would double-bill every
        // changed configure.
        let Some(keyboard) = self.keyboard.as_ref() else {
            return false;
        };
        if self.has_keymap() {
            for code in self.claims.drain() {
                keyboard.key(stamp(), code, 0);
            }
            keyboard.modifiers(0, 0, 0, self.group);
        }
        if let Err(error) = keyboard.upload_keymap(&keymap.text) {
            eprintln!("cannot upload requested keymap: {error}");
            return false;
        }

        // A new keymap resets the device's group, so re-assert it.
        self.group = keymap.config.group;
        keyboard.modifiers(0, 0, 0, self.group);
        // The keycap facts are the same install's answer about itself: read
        // off the compile of the exact text that was just uploaded, so the
        // panel's caps and the compositor's typing can never disagree about
        // the keymap.
        self.caps_gen += 1;
        // Published after the upload, never before: the file is an offer to
        // the compositor to share this exact keymap, and offering one that
        // was not installed would invite the divergence it exists to end.
        custody.publish_keymap(&keymap.text);
        eprintln!(
            "keymap compiled for '{}' ({} bytes)",
            keymap.config.layouts,
            keymap.text.len()
        );
        self.installed = Some(keymap);
        self.has_keymap()
    }
}

/// The helper's synchronized typing core, shared between the Wayland startup
/// binding, the control-socket client threads and the shutdown handler.
pub(crate) struct TypingCore {
    inner: Mutex<Inner>,
}

impl TypingCore {
    pub(crate) fn new() -> Self {
        Self {
            inner: Mutex::new(Inner::default()),
        }
    }

    /// Binds the virtual keyboard once at startup and installs the default
    /// keymap so the device is ready before the control socket opens.
    pub(crate) fn attach_keyboard(&self, keyboard: Arc<dyn VirtualKeyboard>, custody: &Custody) {
        let mut inner = self.inner.lock().unwrap();
        if inner.keyboard.is_some() {
            return;
        }
        inner.keyboard = Some(keyboard);
        let default = XkbConfig::default();
        match InstalledKeymap::compile(&default, None) {
            Some(keymap) => {
                inner.install(keymap, custody);
            }
            None => eprintln!("cannot compile requested XKB configuration"),
        }
    }

    /// Everything that must be true before a key can actually land.
    pub(crate) fn is_ready(&self) -> bool {
        self.inner.lock().unwrap().is_ready()
    }

    /// Whether shutdown has closed the command gate.
    pub(crate) fn is_shutting_down(&self) -> bool {
        self.inner.lock().unwrap().shutting_down
    }

    /// Releases whatever a departing client left pressed and, when nothing is
    /// held any more, zeroes the modifier mask — so a dropped connection cannot
    /// strand the session with a stuck key, while a surviving connection's
    /// chord survives a neighbour disconnecting. The whole cleanup runs under
    /// one lock acquisition: an emptiness check followed by a separate
    /// re-locked `mods` would admit another connection's claim in between and
    /// clear the mask out from under it.
    pub(crate) fn release_all(&self, conn_id: u64) {
        let mut guard = self.inner.lock().unwrap();
        let inner = &mut *guard;
        // A device that refuses key commands refuses the cleanup too, and the
        // claims stay for the shutdown release to lift.
        let (Some(keyboard), Some(keymap), true) = (
            inner.keyboard.clone(),
            inner.installed.as_ref(),
            inner.accepts_keys(),
        ) else {
            inner.claims.forget(conn_id);
            return;
        };
        let group = inner.group;
        let departure = inner
            .claims
            .drop_connection(conn_id, &keymap.modifier_masks, group);
        for lift in departure.lifts {
            if lift.release {
                keyboard.key(stamp(), lift.code, 0);
            }
            if let Some(mask) = lift.mask {
                keyboard.modifiers(mask, 0, 0, group);
            }
            keyboard.flush();
        }
        if departure.zero_mask {
            keyboard.modifiers(0, 0, 0, group);
            keyboard.flush();
        }
    }

    /// When the client thread must next wake to enforce the cap: the earliest
    /// expiry among the non-modifier codes this connection is claiming, or `None`
    /// when it holds nothing capped. `None` means the read blocks with no deadline
    /// at all, which is what keeps this from being a poll — an idle connection
    /// wakes zero times, and a holding one wakes once.
    pub(crate) fn hold_deadline(&self, conn_id: u64) -> Option<Instant> {
        let inner = self.inner.lock().unwrap();
        let masks = inner.installed.as_ref()?;
        inner
            .claims
            .next_deadline(conn_id, hold_cap(), &masks.modifier_masks)
    }

    /// Lifts every non-modifier code held past the cap, whichever connection
    /// claims it; `conn_id` is the connection whose thread enforces it.
    pub(crate) fn expire_stuck_keys(&self, conn_id: u64) {
        self.expire_stuck_keys_inner(conn_id, None);
    }

    #[cfg(test)]
    fn expire_stuck_keys_at(&self, conn_id: u64, now: Instant) {
        self.expire_stuck_keys_inner(conn_id, Some(now));
    }

    fn expire_stuck_keys_inner(&self, conn_id: u64, fixed_now: Option<Instant>) {
        let mut guard = self.inner.lock().unwrap();
        // Sample the clock *after* waiting for the typing lock (decisions §121)
        // so a deadline that fell due during a lock wait is never missed.
        let now = fixed_now.unwrap_or_else(Instant::now);
        let inner = &mut *guard;
        let cap = hold_cap();
        let Some(keyboard) = inner.keyboard.clone() else {
            return;
        };
        let Some(keymap) = inner.installed.as_ref() else {
            return;
        };
        let expired = inner
            .claims
            .expire(conn_id, now, cap, &keymap.modifier_masks);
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
        keyboard.flush();
    }

    /// Lifts every code the device is holding, zeroes the modifier mask and
    /// round-trips, so nothing is left pressed when this process stops.
    ///
    /// Every other way of losing a hold is already covered — a departing client
    /// runs `release_all`, a wedged one is caught by the cap in
    /// `expire_stuck_keys`, a keymap-changing configure drains in
    /// `install` — and all three run on a thread that dies with the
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
    pub(crate) fn release_everything(&self) -> Vec<u32> {
        // Close the command gate and drain claims under one lock acquisition:
        // from this instant a client thread can only receive `err shutting down`,
        // and nothing new starts while the release round-trips.
        let (keyboard, held) = {
            let mut inner = self.inner.lock().unwrap();
            inner.shutting_down = true;
            let Some(keyboard) = inner.keyboard.clone() else {
                return Vec::new();
            };
            let held = inner.claims.drain();
            for code in &held {
                keyboard.key(stamp(), *code, 0);
            }
            keyboard.modifiers(0, 0, 0, inner.group);
            (keyboard, held)
        };
        // The lock is dropped before the round trip: it blocks on the compositor,
        // and holding the typing lock across that would stall any client thread
        // still serving a line.
        // A round trip, not a flush. `flush` only writes the bytes; the process
        // then exits and closes the connection, and a compositor that reaches the
        // disconnect with the release still unread destroys the virtual keyboard
        // holding the key. The sync callback is the proof that the compositor
        // processed the release before this process leaves.
        keyboard.roundtrip();
        held
    }

    pub(crate) fn apply(&self, custody: &Custody, command: Command, conn_id: u64) -> String {
        self.apply_inner(custody, command, conn_id, None)
    }

    #[cfg(test)]
    fn apply_at(
        &self,
        custody: &Custody,
        command: Command,
        conn_id: u64,
        now: Instant,
    ) -> String {
        self.apply_inner(custody, command, conn_id, Some(now))
    }

    fn apply_inner(
        &self,
        custody: &Custody,
        command: Command,
        conn_id: u64,
        fixed_now: Option<Instant>,
    ) -> String {
        // Every command runs under the lock; the lock is held only for bounded
        // work — compiles pay the churn budget at the gate. The clock is read
        // after acquiring the lock (decisions §121) so lock waits never skew
        // hold caps or churn ordering.
        let mut guard = self.inner.lock().unwrap();
        let now = fixed_now.unwrap_or_else(Instant::now);
        apply_locked(&mut guard, custody, command, conn_id, now)
    }

    #[cfg(test)]
    fn is_locked_now(&self) -> bool {
        matches!(self.inner.try_lock(), Err(std::sync::TryLockError::WouldBlock))
    }

    #[cfg(test)]
    fn close_gate(&self) {
        self.inner.lock().unwrap().shutting_down = true;
    }

    #[cfg(test)]
    fn snapshot_meta(&self) -> (u64, u32, usize) {
        let inner = self.inner.lock().unwrap();
        (inner.caps_gen, inner.group, inner.groups())
    }
}

fn apply_locked(
    inner: &mut Inner,
    custody: &Custody,
    command: Command,
    conn_id: u64,
    now: Instant,
) -> String {
    if inner.shutting_down {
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
        if custody.is_published(config.kb_file.trim()) {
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
        let unchanged = inner.keeps_keymap(&config, mark);
        if !unchanged {
            // Compile attempts pay the churn budget here, before any work,
            // so a file engineered to fail late in parse is still rate
            // limited. This is the only churn accounting.
            while inner
                .uploads
                .front()
                .is_some_and(|at| now.saturating_duration_since(*at) > Duration::from_secs(10))
            {
                inner.uploads.pop_front();
            }
            if inner.uploads.len() >= 4 {
                eprintln!("refusing excessive keymap reconfiguration");
                return "err cannot configure keymap".to_string();
            }
            inner.uploads.push_back(now);
        }
        // One compile serves the whole changed path: the ceiling counts it,
        // the install uploads it. Two compiles would cost double under the
        // lock and could disagree if the system xkb database changed in
        // between; one value makes the ceiling the installed map's count.
        let installed = if unchanged {
            if !group_in_range(config.group, inner.groups().max(1)) {
                return "err bad group".to_string();
            }
            inner.regroup(&config);
            true
        } else {
            let Some(keymap) = InstalledKeymap::compile(&config, kb_file_bytes.as_deref()) else {
                return "err cannot configure keymap".to_string();
            };
            if !group_in_range(config.group, keymap.groups.max(1)) {
                return "err bad group".to_string();
            }
            inner.install(keymap, custody)
        };
        if let Some(keyboard) = inner.keyboard.as_ref() {
            keyboard.flush();
        }
        // The generation rides on the reply: it is what the
        // panel correlates its keycap facts against, and a same-keymap
        // reconfigure deliberately answers with the generation it kept.
        return if installed {
            format!("configured\t{}", inner.caps_gen)
        } else {
            "err cannot configure keymap".to_string()
        };
    }

    let Some(keyboard) = inner.keyboard.clone() else {
        return "err no virtual keyboard".to_string();
    };
    if !inner.has_keymap() {
        return "err no keymap yet".to_string();
    }

    // Codes go out as evdev numbers, the xkb keycode minus 8.
    let resolve = |key: &Key| match key {
        Key::Code(code) => Some(*code),
        Key::Name(name) => inner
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
                if inner.claims.is_held(code) {
                    return "err key held".to_string();
                }
                keyboard.key(stamp(), code, 1);
                keyboard.key(stamp(), code, 0);
            }
            None => return "err unknown key".to_string(),
        },
        Command::Down(ref key) => match resolve(key) {
            Some(code) => {
                if inner.claims.down(conn_id, code, now) == Press::Pressed {
                    keyboard.key(stamp(), code, 1);
                }
                pressed = Some(code);
            }
            None => return "err unknown key".to_string(),
        },
        Command::Up(ref key) => match resolve(key) {
            Some(code) => {
                match inner.claims.up(conn_id, code) {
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
        Command::Mods(mask) => keyboard.modifiers(mask, 0, 0, inner.group),
        // A language switch mid-chord must not drop what is held, so the
        // group goes out alongside the mask the held keys imply rather than
        // alongside a zero.
        Command::Group(group) => {
            if !group_in_range(group, inner.groups()) {
                return "err bad group".to_string();
            }
            inner.group = group;
            keyboard.modifiers(inner.modifier_mask(), 0, 0, group);
        }
        // Facts, not keys: nothing is pressed, nothing is held, and the
        // answer is read out of the installed keymap's pre-resolved records.
        // The group is validated rather than wrapped — xkb would silently
        // answer another group's facts for a past-the-count group.
        Command::Caps { group, positions } => {
            let per_group = inner
                .installed
                .as_ref()
                .map_or(&[][..], |keymap| keymap.caps_per_group.as_slice());
            return match caps_reply(inner.caps_gen, per_group, group, &positions) {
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
        if inner.is_modifier(code) {
            keyboard.modifiers(inner.modifier_mask(), 0, 0, inner.group);
        }
    }

    // Requests sit in the connection buffer until flushed, and the event loop
    // may be parked with nothing to wake it, so flush here rather than hoping
    // it happens soon.
    keyboard.flush();
    "ok".to_string()
}

#[cfg(test)]
pub(crate) mod fake {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Mutex;

    use super::VirtualKeyboard;

    #[derive(Debug, Clone, PartialEq, Eq)]
    pub(crate) enum Event {
        Key { code: u32, state: u32 },
        Modifiers { depressed: u32, latched: u32, locked: u32, group: u32 },
        UploadKeymap { bytes: usize },
        Flush,
        Roundtrip,
    }

    /// Recording fake `VirtualKeyboard` for in-process `cargo test` coverage.
    pub(crate) struct RecordingKeyboard {
        events: Mutex<Vec<Event>>,
        fail_upload: AtomicBool,
    }

    impl RecordingKeyboard {
        pub(crate) fn new() -> Self {
            Self {
                events: Mutex::new(Vec::new()),
                fail_upload: AtomicBool::new(false),
            }
        }

        pub(crate) fn set_fail_upload(&self, fail: bool) {
            self.fail_upload.store(fail, Ordering::Relaxed);
        }

        pub(crate) fn take_events(&self) -> Vec<Event> {
            std::mem::take(&mut *self.events.lock().unwrap())
        }
    }

    impl VirtualKeyboard for RecordingKeyboard {
        fn key(&self, _time: u32, code: u32, state: u32) {
            self.events.lock().unwrap().push(Event::Key { code, state });
        }

        fn modifiers(&self, depressed: u32, latched: u32, locked: u32, group: u32) {
            self.events.lock().unwrap().push(Event::Modifiers {
                depressed,
                latched,
                locked,
                group,
            });
        }

        fn upload_keymap(&self, text: &str) -> std::io::Result<()> {
            if self.fail_upload.load(Ordering::Relaxed) {
                return Err(std::io::Error::other("injected upload failure"));
            }
            self.events
                .lock()
                .unwrap()
                .push(Event::UploadKeymap { bytes: text.len() });
            Ok(())
        }

        fn flush(&self) {
            self.events.lock().unwrap().push(Event::Flush);
        }

        fn roundtrip(&self) {
            self.events.lock().unwrap().push(Event::Roundtrip);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::fake::{Event, RecordingKeyboard};
    use super::*;
    use crate::custody::OwnFiles;
    use crate::protocol::parse;

    /// A scratch custody and an unattached typing core.
    fn rig(tag: &str) -> (Arc<TypingCore>, Custody, std::path::PathBuf) {
        let typing = Arc::new(TypingCore::new());
        let scratch = std::env::temp_dir().join(format!("osk-apply-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&scratch);
        std::fs::create_dir_all(&scratch).unwrap();
        let custody = Custody::new(OwnFiles::in_dir(&scratch));
        (typing, custody, scratch)
    }

    /// A ready typing core backed by a `RecordingKeyboard` and scratch custody.
    fn ready_rig(
        tag: &str,
    ) -> (
        Arc<TypingCore>,
        Arc<RecordingKeyboard>,
        Custody,
        std::path::PathBuf,
    ) {
        let (typing, custody, scratch) = rig(tag);
        let kb = Arc::new(RecordingKeyboard::new());
        typing.attach_keyboard(Arc::clone(&kb) as Arc<dyn VirtualKeyboard>, &custody);
        assert!(typing.is_ready());
        (typing, kb, custody, scratch)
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
        Command::Configure(XkbConfig {
            kb_file: kb_file.into(),
            ..Default::default()
        })
    }

    fn configure_layouts(layouts: &str, group: u32) -> Command {
        Command::Configure(XkbConfig {
            layouts: layouts.into(),
            group,
            ..Default::default()
        })
    }

    /// Shutdown closes the command gate before it releases anything, so the
    /// release is the last writer: every command after it — a keystroke
    /// included — is refused with `err shutting down` and never reaches the
    /// device.
    #[test]
    fn shutdown_refuses_every_later_command() {
        let (typing, custody, scratch) = rig("gate");
        assert_ne!(
            typing.apply(&custody, Command::Mods(0), 1),
            "err shutting down",
            "an open gate serves commands"
        );
        assert!(typing.release_everything().is_empty());
        assert!(typing.is_shutting_down(), "the release closes the gate");
        for command in [Command::Mods(0), Command::Group(0), parse("tap AD01").unwrap()] {
            assert_eq!(typing.apply(&custody, command, 1), "err shutting down");
        }
        // A refused configure records nothing: the shutdown restore reads
        // the record, and one changed after that read would be a value
        // nobody puts back.
        crate::custody::persist_user_source(&scratch, Some("/home/u/custom.xkb")).unwrap();
        for kb_file in ["/home/u/other.xkb", ""] {
            assert_eq!(
                typing.apply(&custody, configure_of(kb_file), 1),
                "err shutting down"
            );
        }
        assert_eq!(
            std::fs::read_to_string(scratch.join("user-keymap-source")).unwrap(),
            "/home/u/custom.xkb\n"
        );
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// A configure's record and its answer are one typing-lock acquisition:
    /// while the record is being written nothing else may take the lock,
    /// so another configure cannot install between this one's record and
    /// its install, and the shutdown gate cannot close between them — a
    /// configure that recorded is never answered `err shutting down`.
    #[test]
    fn a_configure_records_and_answers_under_one_typing_lock() {
        let (typing, custody, scratch) = rig("record-lock");
        let staging = stall_the_record(&scratch);
        let (locked, reply) = std::thread::scope(|scope| {
            let configure = scope.spawn(|| {
                typing.apply(&custody, configure_of("/nonexistent-osk/a.xkb"), 1)
            });
            std::thread::sleep(Duration::from_millis(300));
            let locked = typing.is_locked_now();
            let gate = scope.spawn(|| typing.close_gate());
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
        let (typing, custody, scratch) = rig("record-watchdog");
        let custody = Arc::new(custody);
        let staging = stall_the_record(&scratch);
        let answered = std::thread::scope(|scope| {
            scope.spawn(|| {
                typing.apply(&custody, configure_of("/nonexistent-osk/a.xkb"), 1)
            });
            std::thread::sleep(Duration::from_millis(300));
            let (tx, rx) = std::sync::mpsc::channel();
            let watchdog = Arc::clone(&custody);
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

    /// decisions §3: a configure for the keymap already installed compiles
    /// nothing, keeps the generation, and only moves the group.
    #[test]
    fn an_identical_socket_configure_compiles_nothing_and_keeps_the_generation() {
        let (typing, kb, custody, scratch) = ready_rig("same-keymap");
        assert_eq!(
            typing.apply(&custody, configure_layouts("us,ua", 0), 1),
            "configured\t2"
        );
        kb.take_events();
        let before = crate::keymap::xkb_compiles();
        assert_eq!(
            typing.apply(&custody, configure_layouts("us,ua", 1), 1),
            "configured\t2"
        );
        assert_eq!(
            crate::keymap::xkb_compiles(),
            before,
            "an identical configure compiles nothing"
        );
        assert_eq!(typing.snapshot_meta(), (2, 1, 2));
        assert_eq!(
            kb.take_events(),
            vec![
                Event::Modifiers { depressed: 0, latched: 0, locked: 0, group: 1 },
                Event::Flush,
            ]
        );
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// Echoing our own published keymap.xkb on configure normalizes to RMLVO
    /// without reading or hashing the file, and regroups without compiling.
    #[test]
    fn configure_naming_our_published_keymap_uses_rmlvo_without_reading_it() {
        let (typing, kb, custody, scratch) = ready_rig("published-rmlvo");
        assert_eq!(
            typing.apply(&custody, configure_layouts("us,ua", 0), 1),
            "configured\t2"
        );
        // Remove the published file on disk to prove configure does not read it.
        std::fs::remove_file(scratch.join("keymap.xkb")).unwrap();
        kb.take_events();
        let published = scratch.join("keymap.xkb").to_string_lossy().to_string();
        let echoed = XkbConfig {
            layouts: "us,ua".into(),
            kb_file: published,
            group: 1,
            ..Default::default()
        };
        let before = crate::keymap::xkb_compiles();
        assert_eq!(
            typing.apply(&custody, Command::Configure(echoed), 1),
            "configured\t2"
        );
        assert_eq!(crate::keymap::xkb_compiles(), before);
        assert_eq!(typing.snapshot_meta(), (2, 1, 2));
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// Live typing verbs, modifier-mask re-assertion, group switch mid-chord,
    /// caps query, and the decisions §118 `locked = 0` invariant.
    #[test]
    fn live_typing_verbs_reassert_modifiers_and_keep_locked_zero() {
        let (typing, kb, custody, scratch) = ready_rig("live-typing");
        assert_eq!(
            typing.apply(&custody, configure_layouts("us,ua", 0), 1),
            "configured\t2"
        );
        // Startup and configure published into the scratch dir, never host.
        assert!(scratch.join("keymap.xkb").exists());
        kb.take_events();

        // Hold Left Shift (LFSH = evdev 42), tap Q (AD01 = evdev 16), switch
        // group mid-chord, then release Shift.
        assert_eq!(typing.apply(&custody, parse("down LFSH").unwrap(), 1), "ok");
        assert_eq!(typing.apply(&custody, parse("tap AD01").unwrap(), 1), "ok");
        assert_eq!(typing.apply(&custody, Command::Group(1), 1), "ok");
        assert_eq!(typing.apply(&custody, parse("up LFSH").unwrap(), 1), "ok");
        assert_eq!(typing.apply(&custody, Command::Mods(4), 1), "ok");

        let events = kb.take_events();
        assert!(
            events.iter().all(|e| !matches!(e, Event::Modifiers { locked, .. } if *locked != 0)),
            "decisions §118: locked must always be 0, got {events:?}"
        );
        assert_eq!(
            events,
            vec![
                Event::Key { code: 42, state: 1 },
                Event::Modifiers { depressed: 1, latched: 0, locked: 0, group: 0 },
                Event::Flush,
                Event::Key { code: 16, state: 1 },
                Event::Key { code: 16, state: 0 },
                Event::Flush,
                Event::Modifiers { depressed: 1, latched: 0, locked: 0, group: 1 },
                Event::Flush,
                Event::Key { code: 42, state: 0 },
                Event::Modifiers { depressed: 0, latched: 0, locked: 0, group: 1 },
                Event::Flush,
                Event::Modifiers { depressed: 4, latched: 0, locked: 0, group: 1 },
                Event::Flush,
            ]
        );

        // Caps replies carry the generation and refuse out-of-range groups.
        let caps = typing.apply(&custody, parse("caps 1 AD01").unwrap(), 1);
        assert!(caps.starts_with("caps\t2\t1\tAD01"), "{caps}");
        assert_eq!(
            typing.apply(&custody, parse("caps 9 AD01").unwrap(), 1),
            "err bad group"
        );
        assert_eq!(
            typing.apply(&custody, Command::Group(2), 1),
            "err bad group"
        );
        assert_eq!(
            typing.apply(&custody, parse("tap NO_SUCH_KEY").unwrap(), 1),
            "err unknown key"
        );
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// Multi-connection claims (§7): first claim presses, second claim shares,
    /// foreign `up` and `tap` on held key are refused, and `release_all` frees
    /// only the departing connection's holds.
    #[test]
    fn claims_and_departure_isolate_connections() {
        let (typing, kb, custody, scratch) = ready_rig("claims");
        kb.take_events();

        assert_eq!(typing.apply(&custody, parse("down LFSH").unwrap(), 1), "ok");
        assert_eq!(typing.apply(&custody, parse("down LFSH").unwrap(), 2), "ok");
        assert_eq!(typing.apply(&custody, parse("down AD01").unwrap(), 1), "ok");
        assert_eq!(
            typing.apply(&custody, parse("tap AD01").unwrap(), 2),
            "err key held"
        );
        assert_eq!(
            typing.apply(&custody, parse("up AD01").unwrap(), 2),
            "err not holding"
        );
        kb.take_events();

        // Connection 1 disconnects: AD01 lifts, LFSH stays held for conn 2.
        typing.release_all(1);
        let after_conn1 = kb.take_events();
        assert!(
            after_conn1.contains(&Event::Key { code: 16, state: 0 }),
            "conn 1's unshared key must lift: {after_conn1:?}"
        );
        assert!(
            !after_conn1.contains(&Event::Key { code: 42, state: 0 }),
            "conn 2 still holds LFSH: {after_conn1:?}"
        );
        assert!(
            !after_conn1.contains(&Event::Modifiers { depressed: 0, latched: 0, locked: 0, group: 0 }),
            "mask must stay asserted while conn 2 holds LFSH: {after_conn1:?}"
        );

        // Connection 2 disconnects: LFSH lifts and mask zeroes.
        typing.release_all(2);
        let after_conn2 = kb.take_events();
        assert!(after_conn2.contains(&Event::Key { code: 42, state: 0 }));
        assert!(after_conn2.contains(&Event::Modifiers {
            depressed: 0,
            latched: 0,
            locked: 0,
            group: 0
        }));
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// Hold cap expires stuck non-modifier keys while exempting modifiers, and
    /// `release_everything` drains everything including modifiers and round-trips.
    #[test]
    fn expire_stuck_keys_and_shutdown_release_everything() {
        let (typing, kb, custody, scratch) = ready_rig("expire-shutdown");
        let t0 = Instant::now();
        assert_eq!(typing.apply_at(&custody, parse("down LFSH").unwrap(), 1, t0), "ok");
        assert!(
            typing.hold_deadline(1).is_none(),
            "modifiers are exempt from the hold cap"
        );
        assert_eq!(typing.apply_at(&custody, parse("down AD01").unwrap(), 1, t0), "ok");
        assert!(typing.hold_deadline(1).is_some());
        kb.take_events();

        // Advance past the hold cap: AD01 lifts, LFSH stays held.
        typing.expire_stuck_keys_at(1, t0 + hold_cap() + Duration::from_secs(1));
        assert_eq!(
            kb.take_events(),
            vec![Event::Key { code: 16, state: 0 }, Event::Flush]
        );
        assert!(typing.hold_deadline(1).is_none());

        // Shutdown lifts LFSH too, zeroes modifiers, and round-trips.
        let lifted = typing.release_everything();
        assert_eq!(lifted, vec![42]);
        assert_eq!(
            kb.take_events(),
            vec![
                Event::Key { code: 42, state: 0 },
                Event::Modifiers { depressed: 0, latched: 0, locked: 0, group: 0 },
                Event::Roundtrip,
            ]
        );
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// Churn rate-limiter: four changed configures in 10 s pass; the fifth is
    /// refused; unchanged configures spend no budget; advancing past 10 s resets.
    #[test]
    fn churn_budget_caps_four_changed_configures_per_ten_seconds() {
        let (typing, _kb, custody, scratch) = ready_rig("churn");
        let t0 = Instant::now();
        let configs = ["us,ua", "us,de", "us,ru", "us,fr"];
        for (i, layouts) in configs.iter().enumerate() {
            let reply = typing.apply_at(
                &custody,
                configure_layouts(layouts, 0),
                1,
                t0 + Duration::from_secs(i as u64),
            );
            assert_eq!(reply, format!("configured\t{}", i + 2));
        }
        // Unchanged regroup costs zero churn budget.
        assert_eq!(
            typing.apply_at(&custody, configure_layouts("us,fr", 1), 1, t0 + Duration::from_secs(4)),
            "configured\t5"
        );
        // Fifth changed configure inside 10 s is refused.
        assert_eq!(
            typing.apply_at(&custody, configure_layouts("us,es", 0), 1, t0 + Duration::from_secs(5)),
            "err cannot configure keymap"
        );
        // Past 10 s from the oldest upload, the budget opens again.
        assert_eq!(
            typing.apply_at(&custody, configure_layouts("us,es", 0), 1, t0 + Duration::from_secs(11)),
            "configured\t6"
        );
        let _ = std::fs::remove_dir_all(scratch);
    }

    /// A failed keymap upload drains held keys, keeps the previous keymap and
    /// generation untouched, and does not overwrite the published keymap file.
    #[test]
    fn upload_failure_drains_claims_and_keeps_previous_keymap() {
        let (typing, kb, custody, scratch) = ready_rig("upload-fail");
        let before_published = std::fs::read_to_string(scratch.join("keymap.xkb")).unwrap();
        assert_eq!(typing.apply(&custody, parse("down AD01").unwrap(), 1), "ok");
        kb.take_events();

        kb.set_fail_upload(true);
        assert_eq!(
            typing.apply(&custody, configure_layouts("us,ua", 0), 1),
            "err cannot configure keymap"
        );
        let events = kb.take_events();
        assert!(events.contains(&Event::Key { code: 16, state: 0 }));
        assert_eq!(typing.snapshot_meta(), (1, 0, 1));
        assert_eq!(
            std::fs::read_to_string(scratch.join("keymap.xkb")).unwrap(),
            before_published,
            "failed upload must not publish the rejected keymap"
        );
        let _ = std::fs::remove_dir_all(scratch);
    }

    #[test]
    fn expire_stuck_keys_reads_clock_after_waiting_on_typing_lock() {
        let (typing, kb, custody, scratch) = ready_rig("clock-after-lock");
        let typing = Arc::new(typing);
        let almost_due = Instant::now() - (hold_cap() - Duration::from_millis(30));
        assert_eq!(
            typing.apply_at(
                &custody,
                Command::Down(Key::Name("AC01".into())),
                1,
                almost_due
            ),
            "ok"
        );
        kb.take_events();

        // Hold the typing lock across the instant the hold cap expires while
        // another thread is already blocked in `expire_stuck_keys`. Sampling
        // the clock after the lock wait must catch the due hold.
        let ready = Arc::new(std::sync::Barrier::new(2));
        let waiter_typing = Arc::clone(&typing);
        let waiter_ready = Arc::clone(&ready);
        let guard = typing.inner.lock().unwrap();
        let handle = std::thread::spawn(move || {
            waiter_ready.wait();
            waiter_typing.expire_stuck_keys(1);
        });
        ready.wait();
        std::thread::sleep(Duration::from_millis(55));
        drop(guard);
        handle.join().unwrap();

        let events = kb.take_events();
        assert!(
            events.iter().any(|e| matches!(e, Event::Key { state: 0, .. })),
            "hold that fell due during lock wait must be released: {events:?}"
        );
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
}
