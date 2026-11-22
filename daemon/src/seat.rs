//! The session around the helper: its runtime directory, the physical
//! keyboards the seat carries, and the compositor-neutral half of the seat
//! verbs (`SeatBackend`).

use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

use crate::custody::{Custody, IO_BOUND, SHARE_BOUND};

/// Takes the runtime directory for this process and returns the control
/// socket's path, before anything is written there.
///
/// The directory is created 0700 when absent and never re-moded when present:
/// it must already belong to this uid, be a real directory and carry no
/// group/other bits. A pre-created group-writable directory, or one another
/// user planted to bind their own socket for the panel, is refused loudly
/// instead of trusted — or "repaired" into looking trustworthy.
///
/// A live socket at the path is another helper, and this one refuses to be
/// the second: connecting tells a live owner apart from a socket left behind
/// by a crash, which is unlinked. Anything at the path that is not a socket
/// is not this helper's to remove.
pub(crate) fn claim_runtime_dir(runtime: &Path) -> Result<PathBuf, String> {
    use std::os::unix::fs::{DirBuilderExt, FileTypeExt, MetadataExt};
    let dir = runtime.join("oskar");
    match std::fs::symlink_metadata(&dir) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            match std::fs::DirBuilder::new().mode(0o700).create(&dir) {
                Ok(()) => {}
                // Lost a race with another creator: judged below like any
                // directory that was already there.
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(error) => return Err(format!("cannot create {}: {error}", dir.display())),
            }
        }
        Err(error) => return Err(format!("cannot inspect {}: {error}", dir.display())),
        Ok(_) => {}
    }
    let meta = std::fs::symlink_metadata(&dir)
        .map_err(|error| format!("cannot inspect {}: {error}", dir.display()))?;
    if !meta.file_type().is_dir() || meta.uid() != nix_uid() || (meta.mode() & 0o077) != 0 {
        return Err(format!(
            "runtime dir {:?} is {} uid {} mode {:o}; expected a directory of \
             uid {} with no group/other bits — refusing to serve from a \
             directory we do not solely own",
            dir,
            if meta.file_type().is_symlink() {
                "a symlink,"
            } else if meta.file_type().is_dir() {
                "a directory,"
            } else {
                "not a directory,"
            },
            meta.uid(),
            meta.mode() & 0o777,
            nix_uid()
        ));
    }
    let socket = dir.join("control.sock");
    if std::os::unix::net::UnixStream::connect(&socket).is_ok() {
        return Err(format!("another daemon already owns {}", socket.display()));
    }
    match std::fs::symlink_metadata(&socket) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => return Err(format!("cannot inspect {}: {error}", socket.display())),
        Ok(meta) if meta.file_type().is_socket() => {
            std::fs::remove_file(&socket).map_err(|error| {
                format!("cannot remove the stale socket {}: {error}", socket.display())
            })?;
        }
        Ok(_) => {
            return Err(format!(
                "{} exists and is not a socket; refusing to remove it",
                socket.display()
            ))
        }
    }
    Ok(socket)
}

fn nix_uid() -> u32 {
    // SAFETY: getuid takes no arguments and cannot fail.
    unsafe { libc::getuid() }
}

/// The names Hyprland gives kernel input devices that udev identifies as
/// keyboards, excluding any libinput device group that also owns a pointer.
/// A gaming mouse often exposes a full keyboard-shaped HID interface; the
/// shared device group is the positive evidence that it is not a keyboard we
/// may safely advance. Missing metadata produces no candidate, never a guess.
fn physical_keyboard_names(input_root: &Path, udev_root: &Path) -> Vec<String> {
    struct Device {
        name: String,
        group: String,
        keyboard: bool,
        physical: bool,
        typing_keys: bool,
        pointer: bool,
    }

    let has_key = |bitmap: &str, code: usize| {
        bitmap
            .split_whitespace()
            .rev()
            .nth(code / u64::BITS as usize)
            .and_then(|word| u64::from_str_radix(word, 16).ok())
            .is_some_and(|word| word & (1 << (code % u64::BITS as usize)) != 0)
    };

    let Ok(entries) = std::fs::read_dir(input_root) else {
        return Vec::new();
    };
    let mut devices = Vec::new();
    for entry in entries.flatten() {
        let event = entry.file_name();
        if !event.to_string_lossy().starts_with("event") {
            continue;
        }
        let path = entry.path();
        let Ok(name) = std::fs::read_to_string(path.join("device/name")) else {
            continue;
        };
        let Ok(dev) = std::fs::read_to_string(path.join("dev")) else {
            continue;
        };
        let Ok(properties) = std::fs::read_to_string(udev_root.join(format!("c{}", dev.trim())))
        else {
            continue;
        };
        let property = |wanted: &str| {
            properties.lines().find_map(|line| {
                line.strip_prefix("E:")?
                    .split_once('=')
                    .filter(|(key, _)| *key == wanted)
                    .map(|(_, value)| value)
            })
        };
        let group = property("LIBINPUT_DEVICE_GROUP").unwrap_or("").to_string();
        if group.is_empty() {
            continue;
        }
        let keys =
            std::fs::read_to_string(path.join("device/capabilities/key")).unwrap_or_default();
        let typing_positions = (2..=11)
            .chain(16..=25)
            .chain(30..=38)
            .chain(44..=50)
            .chain([28, 57]);
        devices.push(Device {
            name: name.trim().to_string(),
            group,
            keyboard: property("ID_INPUT_KEYBOARD") == Some("1"),
            physical: property("ID_BUS").is_some() && property("ID_PATH").is_some(),
            typing_keys: typing_positions
                .into_iter()
                .all(|code| has_key(&keys, code)),
            pointer: [
                "ID_INPUT_MOUSE",
                "ID_INPUT_TOUCHPAD",
                "ID_INPUT_TOUCHSCREEN",
                "ID_INPUT_TABLET",
            ]
            .iter()
            .any(|key| property(key) == Some("1")),
        });
    }

    let pointer_groups: std::collections::HashSet<&str> = devices
        .iter()
        .filter(|device| device.pointer)
        .map(|device| device.group.as_str())
        .collect();
    let mut names: Vec<String> = devices
        .iter()
        .filter(|device| {
            device.keyboard
                && device.physical
                && device.typing_keys
                && !pointer_groups.contains(device.group.as_str())
        })
        .map(|device| {
            device
                .name
                .chars()
                .flat_map(char::to_lowercase)
                .map(|character| {
                    if character.is_whitespace() {
                        '-'
                    } else {
                        character
                    }
                })
                .collect()
        })
        .filter(|name: &String| {
            ![
                "hl-virtual-keyboard",
                "power-button",
                "sleep-button",
                "lid-switch",
                "video-bus",
                "oskar",
            ]
            .iter()
            .any(|prefix| name.starts_with(prefix))
        })
        .collect();
    names.sort();
    names.dedup();
    names
}

pub(crate) fn startup_keyboard_reply() -> String {
    let names = physical_keyboard_names(Path::new("/sys/class/input"), Path::new("/run/udev/data"));
    if names.is_empty() {
        "keyboards".to_string()
    } else {
        format!("keyboards\t{}", names.join("\t"))
    }
}

/// One keyboard as the compositor reports it: exactly the facts the panel's
/// device tiers (LayoutDevices.js) and its configure path read, written
/// under the compositor's own key names so those decisions consume the
/// helper's answer unchanged.
#[derive(Debug, Clone, PartialEq, Default)]
pub(crate) struct Keyboard {
    pub(crate) name: String,
    /// The seat's current keyboard: the device the next physical key
    /// comes from (the compositor's `main`).
    pub(crate) main: bool,
    pub(crate) active_layout_index: u32,
    pub(crate) layout: String,
    pub(crate) variant: String,
    pub(crate) rules: String,
    pub(crate) model: String,
    pub(crate) options: String,
}

/// Why a seat request has no answer. Each maps to exactly one reply line.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum SeatError {
    /// No compositor this helper knows how to ask. Typing needs none.
    NoBackend,
    /// The compositor's socket could not be reached, or did not answer
    /// inside the bound.
    Unreachable,
    /// The compositor answered with something that is not the document
    /// asked for. Never read as an empty answer: an unreadable kb_file
    /// taken for "unset" would make the panel forget a user's keymap.
    Unreadable,
    /// The compositor refused the request, in its own words.
    Refused(String),
    /// `share` named a relative path. The compositor would resolve it
    /// against its own working directory, not the panel's.
    NotAbsolute,
    /// The compositor accepted the change but reads back something else.
    NotApplied,
    /// `share` as a whole — the gate wait, the capture, the change and
    /// every read-back — ran past `SHARE_BOUND`. The bound does not keep a
    /// held key under the hold cap; the worker the seat verbs run on does
    /// (see the bounds in custody.rs).
    TimedOut,
    /// The request would not fit the compositor's request buffer.
    TooLong,
    /// `share` would take the compositor over from a `kb_file` the helper
    /// could not put back (a relative path): the user's setting stays.
    NotRestorable,
    /// The helper is shutting down; nothing more changes the compositor.
    ShuttingDown,
}

impl SeatError {
    pub(crate) fn reply(&self) -> String {
        match self {
            SeatError::NoBackend => "err no seat backend".to_string(),
            SeatError::Unreachable => "err seat unreachable".to_string(),
            SeatError::Unreadable => "err seat unreadable".to_string(),
            SeatError::Refused(why) => format!("err seat refused {}", one_line(why)),
            SeatError::NotAbsolute => "err share path must be absolute".to_string(),
            SeatError::NotApplied => "err share not applied".to_string(),
            SeatError::TimedOut => "err share timed out".to_string(),
            SeatError::TooLong => "err path too long".to_string(),
            SeatError::NotRestorable => "err user keymap not restorable".to_string(),
            SeatError::ShuttingDown => "err shutting down".to_string(),
        }
    }
}

/// Compositor prose squeezed into one bounded protocol field: control
/// characters (a newline would end the reply early) become spaces.
fn one_line(text: &str) -> String {
    text.trim()
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .take(160)
        .collect()
}

/// What the seat tells subscribed connections without being asked.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum SeatEvent {
    /// A keyboard's active group moved, whoever moved it.
    Layout { device: String, group: u32 },
    /// The device set or its configuration may have changed (hotplug, a
    /// config reload): the listener re-asks `seat`.
    Devices,
}

impl SeatEvent {
    /// The event's protocol line, without its newline. A device name that
    /// could break the framing (a tab or a control byte) degrades to the
    /// `devices` event, which asks the listener to re-read instead.
    pub(crate) fn line(&self) -> String {
        match self {
            SeatEvent::Layout { device, group }
                if !device.is_empty() && !device.chars().any(char::is_control) =>
            {
                format!("event\tlayout\t{device}\t{group}")
            }
            _ => "event\tdevices".to_string(),
        }
    }
}

/// Where a backend's events go. `listening` lets a backend skip resolving
/// an event nobody would read.
pub(crate) trait EventSink: Send + Sync {
    fn listening(&self) -> bool;
    fn send(&self, event: SeatEvent);
}

/// Everything the helper asks of the compositor about the seat. One
/// implementation per compositor; the protocol verbs are written against
/// this and nothing else, so a second host is a second implementation.
///
/// Every method is bounded in time and never runs under the typing lock:
/// a wedged compositor stalls the asking connection, never a keystroke.
pub(crate) trait SeatBackend: Send + Sync {
    fn keyboards(&self) -> Result<Vec<Keyboard>, SeatError>;
    /// The compositor's `kb_file` setting, empty when unset, answered by
    /// `deadline`: a read that runs out of time is `TimedOut`.
    fn kb_file(&self, deadline: Instant) -> Result<String, SeatError>;
    fn switch_group(&self, device: &str, group: u32) -> Result<(), SeatError>;
    /// Sets the compositor's `kb_file` to `value` (empty clears it), without
    /// verifying: `Ok` is the compositor accepting the request.
    fn write_kb_file(&self, value: &str, deadline: Instant) -> Result<(), SeatError>;
    /// Reads `kb_file` back until it is `value` or `deadline` passes, and
    /// stops early with `ShuttingDown` once `stopping` says so.
    fn confirm_kb_file(
        &self,
        value: &str,
        deadline: Instant,
        stopping: &dyn Fn() -> bool,
    ) -> Result<(), SeatError>;
    /// Takes the gate every change to this compositor's `kb_file` runs
    /// under, so a `share` from one connection never interleaves with
    /// another's, or with the restore on shutdown. One per compositor, not
    /// per process. Waits for it until `deadline` (`gate_by`); `None` when
    /// it is still held then.
    fn lock_kb_file(&self, deadline: Instant) -> Option<KbFileGuard<'_>>;
    /// Starts delivering events to `sink` on threads of the backend's own.
    /// Their failure ends the events, never the helper.
    fn watch(self: std::sync::Arc<Self>, sink: std::sync::Arc<dyn EventSink>);
}

/// Held while a change to the compositor's `kb_file` runs.
pub(crate) type KbFileGuard<'a> = MutexGuard<'a, ()>;

/// Waits for `gate` until `deadline`, polling: a backend's `lock_kb_file`.
pub(crate) fn gate_by(gate: &Mutex<()>, deadline: Instant) -> Option<KbFileGuard<'_>> {
    loop {
        match gate.try_lock() {
            Ok(guard) => return Some(guard),
            // A panicked holder changed nothing this waiter relies on: the
            // gate orders writes, it guards no data.
            Err(std::sync::TryLockError::Poisoned(poisoned)) => return Some(poisoned.into_inner()),
            Err(std::sync::TryLockError::WouldBlock) if Instant::now() < deadline => {
                std::thread::sleep(Duration::from_millis(10));
            }
            Err(std::sync::TryLockError::WouldBlock) => return None,
        }
    }
}

/// xkb's human names for layout codes, the table the panel labels with.
const BASE_LST: &str = "/usr/share/X11/xkb/rules/base.lst";
const BASE_LST_CAP: u64 = 2 * 1024 * 1024;

/// The `! layout` section's name for each wanted code, in `wanted` order.
/// Codes the table does not carry are simply absent.
fn layout_titles(base_lst: &str, wanted: &[String]) -> Vec<(String, String)> {
    let mut found = std::collections::HashMap::new();
    let mut in_layouts = false;
    for line in base_lst.lines() {
        if let Some(section) = line.strip_prefix('!') {
            in_layouts = section.trim() == "layout";
            continue;
        }
        if !in_layouts {
            continue;
        }
        let line = line.trim();
        let Some((code, name)) = line.split_once(char::is_whitespace) else {
            continue;
        };
        if wanted.iter().any(|want| want == code) {
            found.entry(code.to_string()).or_insert_with(|| name.trim().to_string());
        }
    }
    wanted
        .iter()
        .filter_map(|code| found.get(code).map(|name| (code.clone(), name.clone())))
        .collect()
}

/// Every distinct layout code any keyboard carries, in first-seen order.
fn layout_codes(keyboards: &[Keyboard]) -> Vec<String> {
    let mut codes: Vec<String> = Vec::new();
    for code in keyboards.iter().flat_map(|k| k.layout.split(',')) {
        let code = code.trim();
        if !code.is_empty() && !codes.iter().any(|seen| seen == code) {
            codes.push(code.to_string());
        }
    }
    codes
}

/// The `seat` reply's JSON: the device inventory under the compositor's own
/// key names, the helper's positively identified physical keyboards (the
/// `keyboards` verb's list), the compositor's `kb_file`, and the human
/// names of every layout code the keyboards carry. One line by
/// construction: every string goes through `json::quote`.
fn seat_json(
    keyboards: &[Keyboard],
    safe: &[String],
    kb_file: &str,
    titles: &[(String, String)],
) -> String {
    use crate::json::quote;
    let devices: Vec<String> = keyboards
        .iter()
        .map(|k| {
            format!(
                "{{\"name\":{},\"main\":{},\"active_layout_index\":{},\"layout\":{},\
                 \"variant\":{},\"rules\":{},\"model\":{},\"options\":{}}}",
                quote(&k.name),
                k.main,
                k.active_layout_index,
                quote(&k.layout),
                quote(&k.variant),
                quote(&k.rules),
                quote(&k.model),
                quote(&k.options)
            )
        })
        .collect();
    let safe: Vec<String> = safe.iter().map(|name| quote(name)).collect();
    let titles: Vec<String> = titles
        .iter()
        .map(|(code, name)| format!("{}:{}", quote(code), quote(name)))
        .collect();
    format!(
        "{{\"keyboards\":[{}],\"safe\":[{}],\"kb_file\":{},\"titles\":{{{}}}}}",
        devices.join(","),
        safe.join(","),
        quote(kb_file),
        titles.join(",")
    )
}

/// `seat`: one line, `seat<TAB><json>`, or the error that kept it from
/// being answered. Both compositor reads must succeed — a failed kb_file
/// read is an error, never an empty value.
pub(crate) fn seat_reply(backend: Option<&dyn SeatBackend>, observe: &dyn Fn(&str)) -> String {
    let Some(backend) = backend else {
        return SeatError::NoBackend.reply();
    };
    let keyboards = match backend.keyboards() {
        Ok(keyboards) => keyboards,
        Err(error) => return error.reply(),
    };
    // The seat verb has no timeout reply of its own (`TimedOut` answers as
    // the share's): a read that ran out of time is a compositor that did
    // not answer.
    let kb_file = match backend.kb_file(Instant::now() + IO_BOUND) {
        Ok(kb_file) => kb_file,
        Err(SeatError::TimedOut) => return SeatError::Unreachable.reply(),
        Err(error) => return error.reply(),
    };
    observe(&kb_file);
    let safe = physical_keyboard_names(Path::new("/sys/class/input"), Path::new("/run/udev/data"));
    let base_lst = std::fs::File::open(BASE_LST)
        .and_then(|file| {
            use std::io::Read;
            let mut text = String::new();
            file.take(BASE_LST_CAP).read_to_string(&mut text)?;
            Ok(text)
        })
        .unwrap_or_default();
    let titles = layout_titles(&base_lst, &layout_codes(&keyboards));
    format!("seat\t{}", seat_json(&keyboards, &safe, &kb_file, &titles))
}

/// `switch`: moves one device to an absolute group.
pub(crate) fn switch_reply(backend: Option<&dyn SeatBackend>, device: &str, group: u32) -> String {
    let Some(backend) = backend else {
        return SeatError::NoBackend.reply();
    };
    match backend.switch_group(device, group) {
        Ok(()) => "ok".to_string(),
        Err(error) => error.reply(),
    }
}

/// `share`: points the compositor at a keymap file, or clears the setting.
///
/// The helper never checks the file itself: it runs in a mount namespace
/// of its own (`PrivateTmp=yes`), so its view of a path is not the
/// compositor's. The path only has to be absolute — a relative one would
/// resolve against the compositor's working directory — and the
/// compositor's read-back is the verification.
pub(crate) fn share_reply(
    backend: Option<&dyn SeatBackend>,
    custody: &Custody,
    path: Option<&str>,
    stopping: &dyn Fn() -> bool,
) -> String {
    let Some(backend) = backend else {
        return SeatError::NoBackend.reply();
    };
    if path.is_some_and(|path| !path.starts_with('/')) {
        return SeatError::NotAbsolute.reply();
    }
    let deadline = Instant::now() + SHARE_BOUND;
    match custody.share(backend, path, deadline, stopping) {
        Ok(()) => "ok".to_string(),
        Err(error) => error.reply(),
    }
}

/// Wakes on event nodes appearing in or vanishing from an input device
/// directory (`/dev/input`): the kernel's own record of hotplug, which
/// needs neither udev's netlink socket nor a subprocess.
pub(crate) struct InputNodeWatch {
    fd: std::os::fd::OwnedFd,
}

impl InputNodeWatch {
    pub(crate) fn open(dir: &Path) -> Option<Self> {
        use std::os::fd::FromRawFd;
        use std::os::unix::ffi::OsStrExt;
        let dir = std::ffi::CString::new(dir.as_os_str().as_bytes()).ok()?;
        // SAFETY: inotify_init1 takes flags only; a non-negative return is a
        // fresh descriptor this frame owns from here on.
        let raw = unsafe { libc::inotify_init1(libc::IN_NONBLOCK | libc::IN_CLOEXEC) };
        if raw < 0 {
            return None;
        }
        // SAFETY: `raw` was just returned by inotify_init1 and nothing else owns it.
        let fd = unsafe { std::os::fd::OwnedFd::from_raw_fd(raw) };
        let mask = libc::IN_CREATE | libc::IN_DELETE | libc::IN_MOVED_TO | libc::IN_MOVED_FROM;
        // SAFETY: the descriptor is live and `dir` is a NUL-terminated path.
        let watch = unsafe {
            libc::inotify_add_watch(std::os::fd::AsRawFd::as_raw_fd(&fd), dir.as_ptr(), mask)
        };
        (watch >= 0).then_some(InputNodeWatch { fd })
    }

    /// Waits up to `timeout` (forever for `None`) and reports whether an
    /// `event*` node came or went. `Ok(false)` covers both a timeout and a
    /// wake for other names (`js0`, `by-id`), so callers loop.
    pub(crate) fn wait(&self, timeout: Option<std::time::Duration>) -> std::io::Result<bool> {
        use std::os::fd::AsRawFd;
        let raw = self.fd.as_raw_fd();
        let mut poll = libc::pollfd {
            fd: raw,
            events: libc::POLLIN,
            revents: 0,
        };
        let ms = timeout.map_or(-1, |t| t.as_millis().min(i32::MAX as u128) as libc::c_int);
        // SAFETY: one pollfd, owned by this frame, for a live descriptor.
        let ready = unsafe { libc::poll(&mut poll, 1, ms) };
        if ready < 0 {
            let error = std::io::Error::last_os_error();
            return if error.kind() == std::io::ErrorKind::Interrupted {
                Ok(false)
            } else {
                Err(error)
            };
        }
        if ready == 0 {
            return Ok(false);
        }
        let mut changed = false;
        // Aligned for the kernel's inotify_event records.
        let mut buf = [0u64; 512];
        loop {
            // SAFETY: the buffer is owned, writable and its byte length is
            // passed; the descriptor is non-blocking so this cannot park.
            let read = unsafe {
                libc::read(raw, buf.as_mut_ptr().cast(), std::mem::size_of_val(&buf))
            };
            if read <= 0 {
                break;
            }
            // SAFETY: the kernel wrote `read` bytes into `buf`.
            let bytes = unsafe {
                std::slice::from_raw_parts(buf.as_ptr().cast::<u8>(), read as usize)
            };
            changed |= event_node_named(bytes);
        }
        Ok(changed)
    }
}

/// Whether a batch of raw inotify records names an `event*` node. A queue
/// overflow counts too: the events it dropped may have been exactly those.
fn event_node_named(mut bytes: &[u8]) -> bool {
    // struct inotify_event: wd (i32), mask, cookie, len (u32), then `len`
    // bytes of NUL-padded name.
    const HEADER: usize = 16;
    let mut named = false;
    while bytes.len() >= HEADER {
        let mask = u32::from_ne_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
        let len = u32::from_ne_bytes([bytes[12], bytes[13], bytes[14], bytes[15]]) as usize;
        let Some(name) = bytes.get(HEADER..HEADER + len) else {
            break;
        };
        named |= mask & libc::IN_Q_OVERFLOW != 0 || name.starts_with(b"event");
        bytes = &bytes[HEADER + len..];
    }
    named
}

/// A `SeatBackend` played from a script rather than a compositor, for the
/// orchestration written against the trait: custody's share and restore,
/// and the seat verbs. It holds one `kb_file` value, answers each write
/// per value, can be slowed per call, and records every call in order.
#[cfg(test)]
pub(crate) mod fake {
    use super::*;

    /// One request the fake answered, in the order it was asked.
    #[derive(Clone, Debug, PartialEq)]
    pub(crate) enum Call {
        Read,
        Write(String),
    }

    /// How a write of one value is answered instead of being applied.
    pub(crate) enum Answer {
        /// Refused in the compositor's words; nothing changes.
        Refuse(&'static str),
        /// Accepted, and the setting is left empty instead.
        Drop,
    }

    type ByValue = Box<dyn Fn(&str) -> Option<Answer> + Send + Sync>;
    type ByCall = Box<dyn Fn(usize, &Call) -> Duration + Send + Sync>;

    pub(crate) struct ScriptedSeat {
        keyboards: Result<Vec<Keyboard>, SeatError>,
        held: Mutex<String>,
        read_error: Option<SeatError>,
        answer: ByValue,
        delay: ByCall,
        stop_after: Option<usize>,
        calls: Mutex<Vec<Call>>,
        /// When each call was answered, in call order.
        answered: Mutex<Vec<Instant>>,
        /// When the compositor is done serving what it was asked last.
        busy_until: Mutex<Option<Instant>>,
        gate: Mutex<()>,
    }

    impl ScriptedSeat {
        /// A compositor whose `kb_file` is `value`, applying every write.
        pub(crate) fn holding(value: &str) -> Self {
            ScriptedSeat {
                keyboards: Ok(Vec::new()),
                held: Mutex::new(value.to_string()),
                read_error: None,
                answer: Box::new(|_| None),
                delay: Box::new(|_, _| Duration::ZERO),
                stop_after: None,
                calls: Mutex::new(Vec::new()),
                answered: Mutex::new(Vec::new()),
                busy_until: Mutex::new(None),
                gate: Mutex::new(()),
            }
        }

        pub(crate) fn with_keyboards(mut self, keyboards: Result<Vec<Keyboard>, SeatError>) -> Self {
            self.keyboards = keyboards;
            self
        }

        /// Every `kb_file` read answers `error`.
        pub(crate) fn failing_reads(mut self, error: SeatError) -> Self {
            self.read_error = Some(error);
            self
        }

        /// Writes `answer` names are answered so; the rest are applied.
        pub(crate) fn answering(
            mut self,
            answer: impl Fn(&str) -> Option<Answer> + Send + Sync + 'static,
        ) -> Self {
            self.answer = Box::new(answer);
            self
        }

        /// The call at each index (counted from zero) takes `delay` to
        /// serve. Calls are served one at a time, each after the one before
        /// it is through; a caller whose deadline passes first is answered
        /// `TimedOut` then, while the compositor goes on serving.
        pub(crate) fn delaying(
            mut self,
            delay: impl Fn(usize, &Call) -> Duration + Send + Sync + 'static,
        ) -> Self {
            self.delay = Box::new(delay);
            self
        }

        /// `stopped` turns true once `calls` calls have been made: a
        /// shutdown that begins right after that call.
        pub(crate) fn stopping_after(mut self, calls: usize) -> Self {
            self.stop_after = Some(calls);
            self
        }

        pub(crate) fn stopped(&self) -> bool {
            self.stop_after
                .is_some_and(|after| self.calls.lock().unwrap().len() >= after)
        }

        /// What the compositor holds now.
        pub(crate) fn held(&self) -> String {
            self.held.lock().unwrap().clone()
        }

        pub(crate) fn calls(&self) -> Vec<Call> {
            self.calls.lock().unwrap().clone()
        }

        /// When each call was answered to its caller, in call order.
        pub(crate) fn answered(&self) -> Vec<Instant> {
            self.answered.lock().unwrap().clone()
        }

        /// Every value written, in order, whether or not it was applied.
        pub(crate) fn writes(&self) -> Vec<String> {
            self.calls()
                .into_iter()
                .filter_map(|call| match call {
                    Call::Write(value) => Some(value),
                    Call::Read => None,
                })
                .collect()
        }

        /// Queues `call` behind whatever the compositor is still serving,
        /// records it, and waits until it is served or `deadline` passes,
        /// whichever is first.
        fn answer_after(&self, call: Call, deadline: Instant) {
            let done = {
                let mut busy = self.busy_until.lock().unwrap();
                let start = busy.map_or_else(Instant::now, |until| until.max(Instant::now()));
                let index = {
                    let mut calls = self.calls.lock().unwrap();
                    calls.push(call.clone());
                    calls.len() - 1
                };
                let done = start + (self.delay)(index, &call);
                *busy = Some(done);
                done
            };
            std::thread::sleep(done.min(deadline).saturating_duration_since(Instant::now()));
            self.answered.lock().unwrap().push(Instant::now());
        }
    }

    impl SeatBackend for ScriptedSeat {
        fn keyboards(&self) -> Result<Vec<Keyboard>, SeatError> {
            self.keyboards.clone()
        }

        fn kb_file(&self, deadline: Instant) -> Result<String, SeatError> {
            self.answer_after(Call::Read, deadline);
            if Instant::now() >= deadline {
                return Err(SeatError::TimedOut);
            }
            match &self.read_error {
                Some(error) => Err(error.clone()),
                None => Ok(self.held()),
            }
        }

        fn switch_group(&self, device: &str, _group: u32) -> Result<(), SeatError> {
            if device == "kbd" {
                Ok(())
            } else {
                Err(SeatError::Refused("device not found".into()))
            }
        }

        /// The write lands even when its answer comes too late, as a
        /// compositor's does.
        fn write_kb_file(&self, value: &str, deadline: Instant) -> Result<(), SeatError> {
            self.answer_after(Call::Write(value.to_string()), deadline);
            let applied = match (self.answer)(value) {
                Some(Answer::Refuse(why)) => Err(SeatError::Refused(why.to_string())),
                Some(Answer::Drop) => {
                    self.held.lock().unwrap().clear();
                    Ok(())
                }
                None => {
                    *self.held.lock().unwrap() = value.to_string();
                    Ok(())
                }
            };
            if Instant::now() >= deadline {
                return Err(SeatError::TimedOut);
            }
            applied
        }

        /// One read-back: the fake applies a write at once.
        fn confirm_kb_file(
            &self,
            value: &str,
            deadline: Instant,
            stopping: &dyn Fn() -> bool,
        ) -> Result<(), SeatError> {
            if stopping() {
                return Err(SeatError::ShuttingDown);
            }
            if self.kb_file(deadline)? == value {
                Ok(())
            } else {
                Err(SeatError::NotApplied)
            }
        }

        fn lock_kb_file(&self, deadline: Instant) -> Option<KbFileGuard<'_>> {
            gate_by(&self.gate, deadline)
        }

        fn watch(self: std::sync::Arc<Self>, _sink: std::sync::Arc<dyn EventSink>) {}
    }
}

#[cfg(test)]
mod tests {
    use super::fake::ScriptedSeat;
    use super::*;

    fn scratch(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("osk-claim-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn mode_of(path: &Path) -> u32 {
        use std::os::unix::fs::MetadataExt;
        std::fs::symlink_metadata(path).unwrap().mode() & 0o777
    }

    /// Startup takes the runtime directory before anything is written into
    /// it: an absent one is created 0700, a stale socket is unlinked, and a
    /// live one means another helper — this one refuses.
    #[test]
    fn claiming_the_runtime_dir_creates_it_private_and_clears_a_stale_socket() {
        let runtime = scratch("fresh");
        let socket = claim_runtime_dir(&runtime).expect("an absent dir is created");
        assert_eq!(socket, runtime.join("oskar/control.sock"));
        assert_eq!(mode_of(&runtime.join("oskar")), 0o700);

        // A socket nobody listens on is a crash's leftover.
        drop(std::os::unix::net::UnixListener::bind(&socket).unwrap());
        assert!(socket.exists());
        claim_runtime_dir(&runtime).expect("a stale socket is cleared");
        assert!(!socket.exists());

        let live = std::os::unix::net::UnixListener::bind(&socket).unwrap();
        let refused = claim_runtime_dir(&runtime).unwrap_err();
        assert!(refused.contains("another daemon"), "{refused}");
        assert!(socket.exists(), "a live helper's socket is left alone");
        drop(live);
        let _ = std::fs::remove_dir_all(runtime);
    }

    /// Anything at the socket path that is not a socket is not the helper's
    /// to remove; an existing directory is judged, never re-moded.
    #[test]
    fn claiming_refuses_a_foreign_file_and_a_loose_dir_and_changes_neither() {
        use std::os::unix::fs::PermissionsExt;
        let runtime = scratch("foreign");
        let dir = runtime.join("oskar");
        std::fs::create_dir(&dir).unwrap();
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700)).unwrap();
        std::fs::write(dir.join("control.sock"), "not a socket").unwrap();
        let refused = claim_runtime_dir(&runtime).unwrap_err();
        assert!(refused.contains("is not a socket"), "{refused}");
        assert_eq!(
            std::fs::read_to_string(dir.join("control.sock")).unwrap(),
            "not a socket"
        );
        std::fs::remove_file(dir.join("control.sock")).unwrap();

        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o750)).unwrap();
        let refused = claim_runtime_dir(&runtime).unwrap_err();
        assert!(refused.contains("mode 750"), "{refused}");
        assert_eq!(mode_of(&dir), 0o750, "an existing directory is never re-moded");

        std::fs::remove_dir(&dir).unwrap();
        let elsewhere = scratch("elsewhere");
        std::fs::set_permissions(&elsewhere, std::fs::Permissions::from_mode(0o700)).unwrap();
        std::os::unix::fs::symlink(&elsewhere, &dir).unwrap();
        let refused = claim_runtime_dir(&runtime).unwrap_err();
        assert!(refused.contains("symlink"), "{refused}");
        let _ = std::fs::remove_dir_all(runtime);
        let _ = std::fs::remove_dir_all(elsewhere);
    }

    #[test]
    fn the_seat_reply_is_one_line_of_json_the_panel_reads_unchanged() {
        let keyboards = vec![
            Keyboard {
                name: "at-translated-set-2-keyboard".into(),
                main: true,
                active_layout_index: 1,
                layout: "us,ua".into(),
                variant: ",".into(),
                rules: "evdev".into(),
                model: "pc105".into(),
                options: "grp:alt_shift_toggle".into(),
            },
            Keyboard {
                name: "odd\"name\nwith\tbreaks".into(),
                ..Keyboard::default()
            },
        ];
        let json = seat_json(
            &keyboards,
            &["at-translated-set-2-keyboard".to_string()],
            "/run/user/1000/oskar/keymap.xkb",
            &[("us".into(), "English (US)".into()), ("ua".into(), "Ukrainian".into())],
        );
        assert!(!json.contains('\n') && !json.contains('\r'));
        let parsed = crate::json::parse(&json).expect("the reply is JSON");
        let first = &parsed.get("keyboards").unwrap().as_array().unwrap()[0];
        // The compositor's own key names, which LayoutDevices.js reads.
        assert_eq!(first.get("name").unwrap().as_str(), Some("at-translated-set-2-keyboard"));
        assert_eq!(first.get("main").unwrap().as_bool(), Some(true));
        assert_eq!(first.get("active_layout_index").unwrap().as_u32(), Some(1));
        for (key, value) in [
            ("layout", "us,ua"),
            ("variant", ","),
            ("rules", "evdev"),
            ("model", "pc105"),
            ("options", "grp:alt_shift_toggle"),
        ] {
            assert_eq!(first.get(key).unwrap().as_str(), Some(value), "{key}");
        }
        let second = &parsed.get("keyboards").unwrap().as_array().unwrap()[1];
        assert_eq!(second.get("name").unwrap().as_str(), Some("odd\"name\nwith\tbreaks"));
        assert_eq!(parsed.get("safe").unwrap().as_array().unwrap().len(), 1);
        assert_eq!(
            parsed.get("kb_file").unwrap().as_str(),
            Some("/run/user/1000/oskar/keymap.xkb")
        );
        assert_eq!(
            parsed.get("titles").unwrap().get("ua").unwrap().as_str(),
            Some("Ukrainian")
        );
    }

    #[test]
    fn the_seat_verbs_answer_one_line_each_way() {
        let never = || false;
        let ignore = |_: &str| {};
        // The helper's own files are named here: a build environment has
        // no user session and no `$XDG_RUNTIME_DIR`.
        let custody = Custody::new(crate::custody::OwnFiles::in_dir(&scratch("verbs")));
        assert_eq!(seat_reply(None, &ignore), "err no seat backend");
        assert_eq!(switch_reply(None, "kbd", 1), "err no seat backend");
        assert_eq!(share_reply(None, &custody, None, &never), "err no seat backend");

        let good = ScriptedSeat::holding("").with_keyboards(Ok(vec![Keyboard {
            name: "kbd".into(),
            layout: "us".into(),
            ..Keyboard::default()
        }]));
        let seen = std::sync::Mutex::new(Vec::new());
        let reply = seat_reply(Some(&good), &|kb: &str| seen.lock().unwrap().push(kb.to_string()));
        assert_eq!(*seen.lock().unwrap(), [String::new()], "the kb_file read is observed");
        assert!(reply.starts_with("seat\t{\"keyboards\":[{\"name\":\"kbd\""), "{reply}");
        assert!(!reply.contains('\n'));
        assert_eq!(switch_reply(Some(&good), "kbd", 1), "ok");
        assert_eq!(
            switch_reply(Some(&good), "other", 1),
            "err seat refused device not found"
        );

        // A failed read of either half is an error, never a partial answer.
        let blind = ScriptedSeat::holding("").with_keyboards(Err(SeatError::Unreadable));
        assert_eq!(seat_reply(Some(&blind), &ignore), "err seat unreadable");
        let no_kb_file = ScriptedSeat::holding("").failing_reads(SeatError::Unreachable);
        assert_eq!(seat_reply(Some(&no_kb_file), &ignore), "err seat unreachable");
        // A kb_file read that ran out of time is a compositor that did not
        // answer, never the share's timeout.
        let silent = ScriptedSeat::holding("").failing_reads(SeatError::TimedOut);
        assert_eq!(seat_reply(Some(&silent), &ignore), "err seat unreachable");

        // share: a relative path is refused before the compositor is asked;
        // an absolute one goes through whether or not the helper's own
        // namespace can see it (the compositor's read-back decides).
        for relative in ["keymap.xkb", "./keymap.xkb", "~/keymap.xkb", " /x"] {
            assert_eq!(
                share_reply(Some(&good), &custody, Some(relative), &never),
                "err share path must be absolute"
            );
        }
        assert_eq!(
            share_reply(Some(&good), &custody, Some("/tmp/only-the-compositor-sees-this.xkb"), &never),
            "ok"
        );
        assert_eq!(share_reply(Some(&good), &custody, None, &never), "ok");
        assert_eq!(
            good.writes(),
            ["/tmp/only-the-compositor-sees-this.xkb".to_string(), String::new()]
        );
        // Once shutdown has begun nothing more changes the compositor.
        assert_eq!(
            share_reply(Some(&good), &custody, None, &|| true),
            "err shutting down"
        );
        assert_eq!(good.writes().len(), 2);
    }

    #[test]
    fn every_seat_error_is_one_err_line() {
        for error in [
            SeatError::NoBackend,
            SeatError::Unreachable,
            SeatError::Unreadable,
            SeatError::Refused("error: bad\nsecond line\r".into()),
            SeatError::NotAbsolute,
            SeatError::NotApplied,
            SeatError::TimedOut,
            SeatError::TooLong,
            SeatError::NotRestorable,
            SeatError::ShuttingDown,
        ] {
            let reply = error.reply();
            assert!(reply.starts_with("err "), "{reply}");
            assert!(!reply.chars().any(char::is_control), "{reply:?}");
        }
    }

    #[test]
    fn event_lines_carry_the_device_and_group_or_degrade_to_a_reread() {
        assert_eq!(
            SeatEvent::Layout {
                device: "kbd-1".into(),
                group: 2
            }
            .line(),
            "event\tlayout\tkbd-1\t2"
        );
        assert_eq!(SeatEvent::Devices.line(), "event\tdevices");
        for device in ["", "a\tb", "a\nb"] {
            assert_eq!(
                SeatEvent::Layout {
                    device: device.into(),
                    group: 0
                }
                .line(),
                "event\tdevices"
            );
        }
    }

    #[test]
    fn layout_titles_come_from_the_layout_section_only() {
        let base_lst = "! model\n  us    Not a layout\n\n! layout\n  us              English (US)\n  \
                        ua              Ukrainian\n  de              German\n\n! variant\n  \
                        intl            us: English (US, intl.)\n";
        let wanted = ["ua".to_string(), "us".to_string(), "xx".to_string()];
        assert_eq!(
            layout_titles(base_lst, &wanted),
            [
                ("ua".to_string(), "Ukrainian".to_string()),
                ("us".to_string(), "English (US)".to_string()),
            ]
        );
        let keyboards = [
            Keyboard {
                layout: "us,ua".into(),
                ..Keyboard::default()
            },
            Keyboard {
                layout: "ua, de,".into(),
                ..Keyboard::default()
            },
        ];
        assert_eq!(layout_codes(&keyboards), ["us", "ua", "de"]);
    }

    #[test]
    fn a_queue_overflow_reads_as_a_change() {
        let record = |mask: u32, name: &[u8]| {
            let mut bytes = Vec::new();
            bytes.extend_from_slice(&(-1i32).to_ne_bytes());
            bytes.extend_from_slice(&mask.to_ne_bytes());
            bytes.extend_from_slice(&0u32.to_ne_bytes());
            bytes.extend_from_slice(&(name.len() as u32).to_ne_bytes());
            bytes.extend_from_slice(name);
            bytes
        };
        assert!(event_node_named(&record(libc::IN_Q_OVERFLOW, b"")));
        assert!(!event_node_named(&record(libc::IN_CREATE, b"js0\0\0\0\0\0")));
        let mut both = record(libc::IN_CREATE, b"js0\0\0\0\0\0");
        both.extend(record(libc::IN_DELETE, b"event3\0\0"));
        assert!(event_node_named(&both));
    }

    #[test]
    fn the_input_node_watch_wakes_for_event_nodes_only() {
        let dir = std::env::temp_dir().join(format!("osk-input-watch-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let watch = InputNodeWatch::open(&dir).expect("inotify on a temp dir");
        let short = Some(std::time::Duration::from_millis(100));
        assert!(!watch.wait(short).unwrap(), "nothing happened yet");
        std::fs::write(dir.join("js0"), "").unwrap();
        assert!(!watch.wait(short).unwrap(), "not an event node");
        std::fs::write(dir.join("event42"), "").unwrap();
        assert!(watch.wait(short).unwrap(), "an event node appeared");
        std::fs::remove_file(dir.join("event42")).unwrap();
        assert!(watch.wait(short).unwrap(), "an event node vanished");
        assert!(InputNodeWatch::open(&dir.join("absent")).is_none());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn startup_inventory_rejects_a_mouse_keyboard_interface() {
        let root =
            std::env::temp_dir().join(format!("oskar-device-test-{}", std::process::id()));
        let input = root.join("input");
        let udev = root.join("udev");
        std::fs::create_dir_all(&udev).unwrap();

        let device = |event: &str, dev: &str, name: &str, properties: &str, keys: &str| {
            let path = input.join(event);
            std::fs::create_dir_all(path.join("device/capabilities")).unwrap();
            std::fs::write(path.join("device/name"), name).unwrap();
            std::fs::write(path.join("device/capabilities/key"), keys).unwrap();
            std::fs::write(path.join("dev"), dev).unwrap();
            std::fs::write(udev.join(format!("c{dev}")), properties).unwrap();
        };
        device(
            "event1",
            "13:1",
            "QEMU USB Keyboard",
            "E:ID_INPUT_KEYBOARD=1\nE:ID_BUS=usb\nE:ID_PATH=pci-keyboard\nE:LIBINPUT_DEVICE_GROUP=keyboard\n",
            "ffffffffffffffff",
        );
        device(
            "event2",
            "13:2",
            "Gaming Mouse Keyboard",
            "E:ID_INPUT_KEYBOARD=1\nE:ID_BUS=usb\nE:ID_PATH=pci-mouse\nE:LIBINPUT_DEVICE_GROUP=mouse\n",
            "ffffffffffffffff",
        );
        device(
            "event3",
            "13:3",
            "Gaming Mouse",
            "E:ID_INPUT_MOUSE=1\nE:ID_BUS=usb\nE:ID_PATH=pci-mouse\nE:LIBINPUT_DEVICE_GROUP=mouse\n",
            "0",
        );
        device(
            "event4",
            "13:4",
            "Power Button",
            "E:ID_INPUT_KEY=1\nE:LIBINPUT_DEVICE_GROUP=power\n",
            "ffffffffffffffff",
        );
        device(
            "event5",
            "13:5",
            "uinput pseudo keyboard",
            "E:ID_INPUT_KEYBOARD=1\nE:LIBINPUT_DEVICE_GROUP=pseudo\n",
            "ffffffffffffffff",
        );
        device(
            "event6",
            "13:6",
            "Laptop Hotkeys Keyboard",
            "E:ID_INPUT_KEYBOARD=1\nE:ID_BUS=platform\nE:ID_PATH=platform-hotkeys\nE:LIBINPUT_DEVICE_GROUP=hotkeys\n",
            "8000",
        );

        assert_eq!(
            physical_keyboard_names(&input, &udev),
            vec!["qemu-usb-keyboard"]
        );
        std::fs::remove_dir_all(root).unwrap();
    }
}
