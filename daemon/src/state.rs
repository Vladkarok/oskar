//! The state shared between the Wayland queue and the socket threads.

use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use wayland_client::protocol::{wl_registry, wl_seat};
use wayland_client::{Connection, Dispatch, QueueHandle};
use wayland_protocols_misc::zwp_virtual_keyboard_v1::client::{
    zwp_virtual_keyboard_manager_v1::ZwpVirtualKeyboardManagerV1,
    zwp_virtual_keyboard_v1::ZwpVirtualKeyboardV1,
};

use crate::keymap::{hash_bytes, upload_keymap, InstalledKeymap, XkbConfig};
use crate::seat::publish_keymap;

pub(crate) fn stamp() -> u32 {
    static COUNTER: AtomicU32 = AtomicU32::new(1);
    COUNTER.fetch_add(1, Ordering::Relaxed)
}

/// One logical press: who is claiming it, and when the device first saw it go
/// down. The instant belongs to the press rather than to any one claim, since
/// the device only holds the key once however many connections want it.
pub(crate) struct Hold {
    pub(crate) claimants: std::collections::HashSet<u64>,
    pub(crate) since: Instant,
}

/// What the socket threads need. Wayland proxies are Send + Sync and the
/// connection serialises requests internally, so client threads drive the
/// keyboard directly. That leaves the main thread free to sit in poll.
#[derive(Default)]
pub(crate) struct Shared {
    pub(crate) keyboard: Option<ZwpVirtualKeyboardV1>,
    /// Set before shutdown releases the device. Socket threads may still have
    /// buffered commands, but none may mutate the keyboard after this point.
    pub(crate) shutting_down: bool,
    /// The keymap the device was last given, with every fact read off it.
    /// A virtual keyboard drops key events until it has been given one, so
    /// `None` is a device that cannot type yet. Replaced whole by `install`,
    /// so its text, codes, masks and caps records always describe one keymap.
    pub(crate) installed: Option<InstalledKeymap>,
    /// The generation stamped on every keycap-facts reply: the number of
    /// keymap installs this process has performed. A same-keymap reconfigure
    /// keeps it (the installed keymap did not change), a changed one bumps it
    /// together with `installed`.
    pub(crate) caps_gen: u64,
    /// Which compiled layout is active.
    pub(crate) group: u32,
    /// Evdev codes held at the device, with the connections claiming each.
    /// The device is shared, so a code is one logical press with many
    /// claimants: it goes down with the first claim and up with the last
    /// release, and a claim is what authorizes a release.
    pub(crate) held: std::collections::HashMap<u32, Hold>,
    pub(crate) uploads: std::collections::VecDeque<Instant>,
    /// The compositor's `kb_file` as last seen by a `seat` read or a
    /// `share`. The configure path reads it without asking the compositor
    /// under this lock.
    pub(crate) compositor_kb_file: crate::seat::LastSeen,
}

impl Shared {
    /// Everything that must be true before a key can actually land.
    pub(crate) fn is_ready(&self) -> bool {
        self.keyboard.is_some() && self.has_keymap()
    }

    /// Whether the device holds a keymap with keys in it.
    pub(crate) fn has_keymap(&self) -> bool {
        self.installed.as_ref().is_some_and(|keymap| !keymap.codes.is_empty())
    }

    /// The installed keymap's group count; zero with nothing installed.
    pub(crate) fn groups(&self) -> usize {
        self.installed.as_ref().map_or(0, |keymap| keymap.groups)
    }

    /// Whether `code` is a position the installed keymap calls a modifier.
    pub(crate) fn is_modifier(&self, code: u32) -> bool {
        self.installed
            .as_ref()
            .is_some_and(|keymap| keymap.modifier_masks.contains_key(&code))
    }

    /// Whether a configure asks for the keymap already installed: the
    /// same fields and, for a kb_file, the same bytes behind them.
    pub(crate) fn keeps_keymap(&self, config: &XkbConfig, kb_file_mark: Option<u64>) -> bool {
        self.installed
            .as_ref()
            .is_some_and(|keymap| keymap.is_same(config, kb_file_mark))
    }

    /// The modifier mask the device should be reporting: every bit carried by
    /// a code some connection currently holds, read at the group the device is
    /// typing in — the same position can mean different modifiers per group.
    /// Derived from `held` rather than accumulated, so it cannot drift out of
    /// step with what is pressed.
    pub(crate) fn modifier_mask(&self) -> u32 {
        let Some(keymap) = self.installed.as_ref() else {
            return 0;
        };
        self.held
            .keys()
            .filter_map(|code| match keymap.modifier_masks.get(code) {
                // A group beyond the keymap's own count wraps in xkb; the
                // first group's bit is the honest answer for it.
                Some(per_group) => per_group
                    .get(self.group as usize)
                    .or_else(|| per_group.first())
                    .copied(),
                None => None,
            })
            .fold(0, |mask, bit| mask | bit)
    }

    /// Compiles a configure and installs the result, unless it asks for the
    /// keymap already installed. Held by the caller's lock so a keystroke can
    /// never observe a half-swapped keymap.
    pub(crate) fn install_config(&mut self, config: &XkbConfig, kb_file_bytes: Option<&[u8]>) -> bool {
        // Same fields and, for a kb_file, the same bytes behind them. The
        // bytes arrive from the caller so one read both validates the group
        // ceiling and installs the map; two reads would let a swap between
        // them validate one file and install another.
        // The `group` command reaches none of this and never reads the file.
        if self.keeps_keymap(config, kb_file_bytes.map(hash_bytes)) {
            self.regroup(config);
            return true;
        }
        match InstalledKeymap::compile(config, kb_file_bytes) {
            Some(keymap) => self.install(keymap),
            None => {
                eprintln!("cannot compile requested XKB configuration");
                false
            }
        }
    }

    /// The same-keymap reconfigure: nothing is compiled and the generation
    /// is kept (decisions §3).
    pub(crate) fn regroup(&mut self, config: &XkbConfig) {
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
    pub(crate) fn install(&mut self, keymap: InstalledKeymap) -> bool {
        // The churn budget is paid by apply's configure gate, before any
        // compile attempt — counting it here again would double-bill every
        // changed configure.
        let Some(keyboard) = self.keyboard.as_ref() else {
            return false;
        };
        if self.has_keymap() {
            for (code, _) in self.held.drain() {
                keyboard.key(stamp(), code, 0);
            }
            keyboard.modifiers(0, 0, 0, self.group);
        }
        if let Err(error) = upload_keymap(keyboard, &keymap.text) {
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
        publish_keymap(&keymap.text);
        eprintln!(
            "keymap compiled for '{}' ({} bytes)",
            keymap.config.layouts,
            keymap.text.len()
        );
        self.installed = Some(keymap);
        self.has_keymap()
    }
}

pub(crate) type SharedRef = Arc<Mutex<Shared>>;

pub(crate) struct State {
    pub(crate) seat: Option<wl_seat::WlSeat>,
    pub(crate) manager: Option<ZwpVirtualKeyboardManagerV1>,
    pub(crate) shared: SharedRef,
}

impl State {
    fn ensure_keyboard(&mut self, qh: &QueueHandle<Self>) {
        let (Some(manager), Some(seat)) = (self.manager.as_ref(), self.seat.as_ref()) else {
            return;
        };
        let mut shared = self.shared.lock().unwrap();
        if shared.keyboard.is_some() {
            return;
        }
        shared.keyboard = Some(manager.create_virtual_keyboard(seat, qh, ()));
        shared.install_config(&XkbConfig::default(), None);
    }
}

impl Dispatch<wl_registry::WlRegistry, ()> for State {
    fn event(
        state: &mut Self,
        registry: &wl_registry::WlRegistry,
        event: wl_registry::Event,
        _: &(),
        _: &Connection,
        qh: &QueueHandle<Self>,
    ) {
        let wl_registry::Event::Global {
            name,
            interface,
            version,
        } = event
        else {
            return;
        };
        match interface.as_str() {
            "wl_seat" => state.seat = Some(registry.bind(name, version.min(7), qh, ())),
            "zwp_virtual_keyboard_manager_v1" => {
                state.manager = Some(registry.bind(name, 1, qh, ()))
            }
            _ => {}
        }
        state.ensure_keyboard(qh);
    }
}

impl Dispatch<wl_seat::WlSeat, ()> for State {
    fn event(
        _: &mut Self,
        _: &wl_seat::WlSeat,
        _: wl_seat::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        // The seat keyboard is deliberately not bound: reading its keymap
        // couples this helper to the seat (see the module header).
    }
}

impl Dispatch<ZwpVirtualKeyboardManagerV1, ()> for State {
    fn event(
        _: &mut Self,
        _: &ZwpVirtualKeyboardManagerV1,
        _: <ZwpVirtualKeyboardManagerV1 as wayland_client::Proxy>::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<ZwpVirtualKeyboardV1, ()> for State {
    fn event(
        _: &mut Self,
        _: &ZwpVirtualKeyboardV1,
        _: <ZwpVirtualKeyboardV1 as wayland_client::Proxy>::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}
