//! The Wayland adapter: binds the seat and virtual-keyboard manager globals
//! and implements `VirtualKeyboard` over `zwp_virtual_keyboard_v1`.

use std::io::{Seek, SeekFrom, Write};
use std::os::fd::AsFd;
use std::sync::Arc;

use wayland_client::protocol::{wl_registry, wl_seat};
use wayland_client::{Connection, Dispatch, QueueHandle};
use wayland_protocols_misc::zwp_virtual_keyboard_v1::client::{
    zwp_virtual_keyboard_manager_v1::ZwpVirtualKeyboardManagerV1,
    zwp_virtual_keyboard_v1::ZwpVirtualKeyboardV1,
};

use crate::apply::{TypingCore, VirtualKeyboard};
use crate::custody::Custody;

/// Production `VirtualKeyboard` adapter wrapping one Wayland proxy and the
/// connection that flushes and round-trips its requests.
pub(crate) struct WaylandKeyboard {
    proxy: ZwpVirtualKeyboardV1,
    connection: Connection,
}

impl WaylandKeyboard {
    fn new(proxy: ZwpVirtualKeyboardV1, connection: Connection) -> Self {
        Self { proxy, connection }
    }
}

impl VirtualKeyboard for WaylandKeyboard {
    fn key(&self, time: u32, code: u32, state: u32) {
        self.proxy.key(time, code, state);
    }

    fn modifiers(&self, depressed: u32, latched: u32, locked: u32, group: u32) {
        self.proxy.modifiers(depressed, latched, locked, group);
    }

    /// Hands a compiled keymap to the virtual keyboard through a file
    /// descriptor, which is how the protocol expects to receive one.
    fn upload_keymap(&self, text: &str) -> std::io::Result<()> {
        let mut file = tempfile::tempfile()?;
        file.write_all(text.as_bytes())?;
        file.write_all(&[0])?;
        file.seek(SeekFrom::Start(0))?;
        self.proxy.keymap(1, file.as_fd(), text.len() as u32 + 1);
        Ok(())
    }

    fn flush(&self) {
        let _ = self.connection.flush();
    }

    fn roundtrip(&self) {
        let _ = self.connection.roundtrip();
    }
}

pub(crate) struct State {
    pub(crate) seat: Option<wl_seat::WlSeat>,
    pub(crate) manager: Option<ZwpVirtualKeyboardManagerV1>,
    pub(crate) connection: Connection,
    pub(crate) typing: Arc<TypingCore>,
    pub(crate) custody: Arc<Custody>,
    created: bool,
}

impl State {
    pub(crate) fn new(
        connection: Connection,
        typing: Arc<TypingCore>,
        custody: Arc<Custody>,
    ) -> Self {
        Self {
            seat: None,
            manager: None,
            connection,
            typing,
            custody,
            created: false,
        }
    }

    fn ensure_keyboard(&mut self, qh: &QueueHandle<Self>) {
        if self.created {
            return;
        }
        let (Some(manager), Some(seat)) = (self.manager.as_ref(), self.seat.as_ref()) else {
            return;
        };
        let proxy = manager.create_virtual_keyboard(seat, qh, ());
        self.created = true;
        let keyboard = Arc::new(WaylandKeyboard::new(proxy, self.connection.clone()));
        self.typing.attach_keyboard(keyboard, &self.custody);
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
        // couples this helper to the seat (decisions §3).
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
