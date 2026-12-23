//! The session around the helper: the physical keyboards the seat carries,
//! and the compositor-neutral half of the seat verbs (`SeatBackend`).

use std::path::Path;
use std::time::{Duration, Instant};

/// Per-request bound on compositor IPC calls (custody.rs states the
/// composite share/restore bounds built on top of this).
pub(crate) const IO_BOUND: Duration = Duration::from_secs(2);

/// The `LIBINPUT_DEVICE_GROUP` udev gives an event node, derived from sysfs
/// alone: bus, vendor and product in bare hex, then `phys` without its
/// `/inputN` tail. Vendor and product are part of the identity because every
/// Bluetooth device reports its adapter's `phys`.
fn kernel_device_group(event: &Path) -> Option<String> {
    let id = |field: &str| {
        let text = std::fs::read_to_string(event.join("device/id").join(field)).ok()?;
        u16::from_str_radix(text.trim(), 16).ok()
    };
    let phys = std::fs::read_to_string(event.join("device/phys")).ok()?;
    let phys = phys.trim();
    let phys = phys.split_once("/input").map_or(phys, |(device, _)| device);
    if phys.is_empty() {
        return None;
    }
    let (bus, vendor, product) = (id("bustype")?, id("vendor")?, id("product")?);
    Some(format!("{bus:x}/{vendor:x}/{product:x}:{phys}"))
}

/// The names Hyprland gives kernel input devices that udev identifies as
/// keyboards, excluding any libinput device group that also owns a pointer.
/// A gaming mouse often exposes a full keyboard-shaped HID interface; the
/// shared device group is the positive evidence that it is not a keyboard we
/// may safely advance. A node udev has not described yet may be that pointer,
/// so it rejects its whole device until its record appears. Missing metadata
/// produces no candidate, never a guess.
fn physical_keyboard_names(input_root: &Path, udev_root: &Path) -> Vec<String> {
    keyboard_inventory(input_root, udev_root).names
}

/// One look at the kernel's input devices and udev's records of them.
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct KeyboardInventory {
    /// See `physical_keyboard_names`.
    pub(crate) names: Vec<String>,
    /// A device with a keyboard in it is being held back only because udev
    /// has yet to describe one of its nodes, the keyboard's own included:
    /// `names` may grow with no further change in `/dev/input`.
    pub(crate) awaiting_udev: bool,
}

/// The inventory of the running system.
pub(crate) fn current_keyboard_inventory() -> KeyboardInventory {
    keyboard_inventory(Path::new("/sys/class/input"), Path::new("/run/udev/data"))
}

fn keyboard_inventory(input_root: &Path, udev_root: &Path) -> KeyboardInventory {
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
        return KeyboardInventory { names: Vec::new(), awaiting_udev: false };
    };
    let mut devices = Vec::new();
    // Whether one of the group's undescribed nodes has a keyboard's keys.
    let mut undescribed_groups = std::collections::HashMap::<String, bool>::new();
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
        let keys =
            std::fs::read_to_string(path.join("device/capabilities/key")).unwrap_or_default();
        let typing_keys = (2..=11)
            .chain(16..=25)
            .chain(30..=38)
            .chain(44..=50)
            .chain([28, 57])
            .all(|code| has_key(&keys, code));
        let Ok(properties) = std::fs::read_to_string(udev_root.join(format!("c{}", dev.trim())))
        else {
            if let Some(group) = kernel_device_group(&path) {
                *undescribed_groups.entry(group).or_insert(false) |= typing_keys;
            }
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
        devices.push(Device {
            name: name.trim().to_string(),
            group,
            keyboard: property("ID_INPUT_KEYBOARD") == Some("1"),
            physical: property("ID_BUS").is_some() && property("ID_PATH").is_some(),
            typing_keys,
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
    let candidates: Vec<&Device> = devices
        .iter()
        .filter(|device| {
            device.keyboard
                && device.physical
                && device.typing_keys
                && !pointer_groups.contains(device.group.as_str())
        })
        .collect();
    let awaiting_udev = undescribed_groups.iter().any(|(group, typing_keys)| {
        !pointer_groups.contains(group.as_str())
            && (*typing_keys || candidates.iter().any(|device| device.group == *group))
    });
    let mut names: Vec<String> = candidates
        .iter()
        .filter(|device| !undescribed_groups.contains_key(&device.group))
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
    KeyboardInventory { names, awaiting_udev }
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
    /// Starts delivering events to `sink` on threads of the backend's own.
    /// Their failure ends the events, never the helper.
    fn watch(self: std::sync::Arc<Self>, sink: std::sync::Arc<dyn EventSink>);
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
    seat_reply_with_paths(
        backend,
        observe,
        Path::new("/sys/class/input"),
        Path::new("/run/udev/data"),
        Path::new(BASE_LST),
    )
}

fn seat_reply_with_paths(
    backend: Option<&dyn SeatBackend>,
    observe: &dyn Fn(&str),
    input_root: &Path,
    udev_root: &Path,
    base_lst_path: &Path,
) -> String {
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
    let safe = physical_keyboard_names(input_root, udev_root);
    let base_lst = std::fs::File::open(base_lst_path)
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

/// A `SeatBackend` played from a script rather than a compositor, for the
/// orchestration written against the trait: custody's share and restore,
/// and the seat verbs. It holds one `kb_file` value, answers each write
/// per value, can be slowed per call, and records every call in order.
#[cfg(test)]
pub(crate) mod fake {
    use std::sync::Mutex;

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
        /// Accepted, and the setting takes effect only after `reads` reads.
        Lag(usize),
    }

    type ByValue = Box<dyn Fn(&str) -> Option<Answer> + Send + Sync>;
    type ByCall = Box<dyn Fn(usize, &Call) -> Duration + Send + Sync>;

    pub(crate) struct ScriptedSeat {
        keyboards: Result<Vec<Keyboard>, SeatError>,
        held: Mutex<String>,
        pending_apply: Mutex<Option<(usize, String)>>,
        read_error: Option<SeatError>,
        answer: ByValue,
        delay: ByCall,
        stop_after: Option<usize>,
        calls: Mutex<Vec<Call>>,
        /// When each call was answered, in call order.
        answered: Mutex<Vec<Instant>>,
        /// When the compositor is done serving what it was asked last.
        busy_until: Mutex<Option<Instant>>,
    }

    impl ScriptedSeat {
        /// A compositor whose `kb_file` is `value`, applying every write.
        pub(crate) fn holding(value: &str) -> Self {
            ScriptedSeat {
                keyboards: Ok(Vec::new()),
                held: Mutex::new(value.to_string()),
                pending_apply: Mutex::new(None),
                read_error: None,
                answer: Box::new(|_| None),
                delay: Box::new(|_, _| Duration::ZERO),
                stop_after: None,
                calls: Mutex::new(Vec::new()),
                answered: Mutex::new(Vec::new()),
                busy_until: Mutex::new(None),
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
            let mut pending = self.pending_apply.lock().unwrap();
            if let Some((remaining, value)) = pending.as_mut() {
                if *remaining == 0 {
                    *self.held.lock().unwrap() = std::mem::take(value);
                    *pending = None;
                } else {
                    *remaining -= 1;
                }
            }
            drop(pending);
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
                    *self.pending_apply.lock().unwrap() = None;
                    self.held.lock().unwrap().clear();
                    Ok(())
                }
                Some(Answer::Lag(reads)) => {
                    *self.pending_apply.lock().unwrap() = Some((reads, value.to_string()));
                    Ok(())
                }
                None => {
                    *self.pending_apply.lock().unwrap() = None;
                    *self.held.lock().unwrap() = value.to_string();
                    Ok(())
                }
            };
            if Instant::now() >= deadline {
                return Err(SeatError::TimedOut);
            }
            applied
        }

        fn watch(self: std::sync::Arc<Self>, _sink: std::sync::Arc<dyn EventSink>) {}
    }
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;
    use crate::custody::{share_reply, Custody};
    use super::fake::ScriptedSeat;
    use super::*;

    fn scratch(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("osk-seat-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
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

        // Deterministic `seat_reply` over scratch sysfs, udev, and base.lst.
        let base_lst = root.join("base.lst");
        std::fs::write(
            &base_lst,
            "! layout\n  us  English (US)\n  ua  Ukrainian\n",
        )
        .unwrap();
        let seat = ScriptedSeat::holding("/home/u/custom.xkb").with_keyboards(Ok(vec![Keyboard {
            name: "qemu-usb-keyboard".into(),
            main: true,
            active_layout_index: 1,
            layout: "us,ua".into(),
            ..Keyboard::default()
        }]));
        let observed = std::cell::RefCell::new(String::new());
        let reply = seat_reply_with_paths(
            Some(&seat),
            &|kb| *observed.borrow_mut() = kb.to_string(),
            &input,
            &udev,
            &base_lst,
        );
        assert_eq!(*observed.borrow(), "/home/u/custom.xkb");
        assert!(reply.contains("\"safe\":[\"qemu-usb-keyboard\"]"), "{reply}");
        assert!(reply.contains("\"titles\":{\"us\":\"English (US)\",\"ua\":\"Ukrainian\"}"), "{reply}");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_node_udev_has_not_described_yet_rejects_its_whole_device() {
        let dir = tempfile::tempdir().unwrap();
        let (input, udev) = (dir.path().join("input"), dir.path().join("udev"));
        std::fs::create_dir_all(&udev).unwrap();
        let node = |event: &str, dev: &str, name: &str, vendor: &str, product: &str, phys: &str| {
            let device = input.join(event).join("device");
            std::fs::create_dir_all(device.join("capabilities")).unwrap();
            std::fs::create_dir_all(device.join("id")).unwrap();
            std::fs::write(device.join("name"), name).unwrap();
            std::fs::write(device.join("capabilities/key"), "ffffffffffffffff").unwrap();
            std::fs::write(device.join("id/bustype"), "0003\n").unwrap();
            std::fs::write(device.join("id/vendor"), format!("{vendor}\n")).unwrap();
            std::fs::write(device.join("id/product"), format!("{product}\n")).unwrap();
            std::fs::write(device.join("phys"), format!("{phys}\n")).unwrap();
            std::fs::write(input.join(event).join("dev"), format!("{dev}\n")).unwrap();
        };
        let record = |dev: &str, kind: &str, group: &str| {
            std::fs::write(
                udev.join(format!("c{dev}")),
                format!("E:{kind}=1\nE:ID_BUS=usb\nE:ID_PATH=pci\n{group}"),
            )
            .unwrap();
        };
        let keyboard_group = "E:LIBINPUT_DEVICE_GROUP=3/46d/c31c:usb-0000:00:14.0-4\n";
        let mouse_group = "E:LIBINPUT_DEVICE_GROUP=3/1532/b2:usb-0000:00:14.0-5\n";

        node("event1", "13:1", "Real Keyboard", "046d", "c31c", "usb-0000:00:14.0-4/input0");
        record("13:1", "ID_INPUT_KEYBOARD", keyboard_group);
        node("event2", "13:2", "Mouse Keyboard", "1532", "00b2", "usb-0000:00:14.0-5/input1");
        record("13:2", "ID_INPUT_KEYBOARD", mouse_group);
        node("event3", "13:3", "Mouse", "1532", "00b2", "usb-0000:00:14.0-5/input0");
        // Peers on the real keyboard's own phys, as Bluetooth devices behind
        // one adapter are: another vendor, then another product.
        node("event4", "13:4", "Other Vendor", "1111", "c31c", "usb-0000:00:14.0-4/input0");
        node("event5", "13:5", "Other Product", "046d", "2222", "usb-0000:00:14.0-4/input0");
        // Described, but in no group: no evidence about its neighbours.
        node("event6", "13:6", "Groupless", "046d", "c31c", "usb-0000:00:14.0-4/input1");
        record("13:6", "ID_INPUT_KEYBOARD", "");
        assert_eq!(physical_keyboard_names(&input, &udev), ["real-keyboard"]);

        // The pointer's own record keeps the device out from here on.
        record("13:3", "ID_INPUT_MOUSE", mouse_group);
        assert_eq!(physical_keyboard_names(&input, &udev), ["real-keyboard"]);

        // That mouse is settled; only the peers nobody described are left,
        // and no keyboard shares a device with them.
        std::fs::write(input.join("event4/device/capabilities/key"), "0").unwrap();
        std::fs::write(input.join("event5/device/capabilities/key"), "0").unwrap();
        assert!(!keyboard_inventory(&input, &udev).awaiting_udev);

        // A keyboard is held back only until its last node is described.
        node("event7", "13:7", "Real Keyboard Keys", "046d", "c31c", "usb-0000:00:14.0-4/input2");
        std::fs::write(input.join("event7/device/capabilities/key"), "0").unwrap();
        assert_eq!(
            keyboard_inventory(&input, &udev),
            KeyboardInventory { names: Vec::new(), awaiting_udev: true }
        );
        record("13:7", "ID_INPUT_KEY", keyboard_group);
        assert_eq!(
            keyboard_inventory(&input, &udev),
            KeyboardInventory { names: vec!["real-keyboard".into()], awaiting_udev: false }
        );

        // Nor is its own record any less awaited than a sibling's.
        std::fs::remove_file(udev.join("c13:1")).unwrap();
        assert!(keyboard_inventory(&input, &udev).awaiting_udev);
        std::fs::remove_file(udev.join("c13:7")).unwrap();
        assert!(keyboard_inventory(&input, &udev).awaiting_udev);
        record("13:7", "ID_INPUT_KEY", keyboard_group);
        record("13:1", "ID_INPUT_KEYBOARD", keyboard_group);
        assert!(!keyboard_inventory(&input, &udev).awaiting_udev);

        // A device already known to be a pointer has nothing left to await.
        node("event8", "13:8", "Mouse Extra Keys", "1532", "00b2", "usb-0000:00:14.0-5/input2");
        assert!(!keyboard_inventory(&input, &udev).awaiting_udev);
        // Until it is known, it may yet be a keyboard.
        std::fs::remove_file(udev.join("c13:3")).unwrap();
        assert!(keyboard_inventory(&input, &udev).awaiting_udev);
    }
}
