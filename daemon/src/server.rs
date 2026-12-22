//! The control socket: accepting clients, framing lines, and the handshake
//! and write bounds every connection lives under.

use std::io::{BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Instant;

use crate::apply::TypingCore;
use crate::custody::{share_reply, Custody};
use crate::deadlines::{wait_until, Deadlines, Site, Verdict, WRITE_BOUND};
use crate::events::{Outbox, Subscribers};
use crate::protocol::{negotiate, parse_wire, SeatCommand, WireLine};
use crate::seat::{seat_reply, startup_keyboard_reply, switch_reply, SeatBackend, SeatError};

/// The compositor seat backend, if this session has one. Shared by every
/// connection; its calls never take the typing lock.
pub(crate) type Seat = Option<Arc<dyn SeatBackend>>;

const MAX_CLIENTS: usize = 4;
const MAX_LINE: usize = 4096;

/// Everything a control-socket connection needs from the rest of the helper.
/// Production builds it once at startup; tests inject scratch/fake adapters
/// and drive `handle_client` or `serve` directly over local Unix sockets.
#[derive(Clone)]
pub(crate) struct ServerEnv {
    pub(crate) typing: Arc<TypingCore>,
    pub(crate) custody: Arc<Custody>,
    pub(crate) seat: Seat,
    pub(crate) subscribers: Arc<Subscribers>,
    keyboards_reply: Arc<dyn Fn() -> String + Send + Sync>,
}

impl ServerEnv {
    pub(crate) fn production(
        typing: Arc<TypingCore>,
        custody: Arc<Custody>,
        seat: Seat,
        subscribers: Arc<Subscribers>,
    ) -> Self {
        Self {
            typing,
            custody,
            seat,
            subscribers,
            keyboards_reply: Arc::new(startup_keyboard_reply),
        }
    }

    #[cfg(test)]
    fn with_keyboards(mut self, reply: impl Fn() -> String + Send + Sync + 'static) -> Self {
        self.keyboards_reply = Arc::new(reply);
        self
    }
}

pub(crate) fn serve(listener: UnixListener, env: ServerEnv) {
    let clients = Arc::new(AtomicUsize::new(0));
    for stream in listener.incoming().flatten() {
        if clients.fetch_add(1, Ordering::AcqRel) >= MAX_CLIENTS {
            clients.fetch_sub(1, Ordering::AcqRel);
            // Refuse loudly: a silent drop leaves the panel believing the
            // helper healthy while it cannot get in. The panel's rebuild
            // path treats any error line alike.
            let _ = writeln!(&mut { stream }, "err too many clients");
            continue;
        }
        let env = env.clone();
        let spawned = {
            let clients = Arc::clone(&clients);
            thread::Builder::new()
                .name("osk-client".into())
                .spawn(move || {
                    handle_client(stream, env);
                    clients.fetch_sub(1, Ordering::AcqRel);
                })
                .is_err()
        };
        if spawned {
            // The client is dropped, never the helper: exiting would skip
            // the release paths live connections' keys depend on. The slot
            // must be returned, or four failed spawns lock everyone out.
            eprintln!("cannot spawn socket client worker; dropping the client");
            clients.fetch_sub(1, Ordering::AcqRel);
        }
    }
}

fn handle_client(stream: UnixStream, env: ServerEnv) {
    // A client that stops reading while its pipe is full would park a
    // reply forever: every write on this connection is bounded, and one
    // that times out drops the connection — its read side would only ever
    // notice at an EOF that client never sends. Replies and pushed events
    // share this one writer, so a line is never torn by the other.
    let Ok(out) = stream.try_clone() else {
        return;
    };
    let out = Outbox::new(out);
    static CONNECTION: AtomicU64 = AtomicU64::new(1);
    let conn_id = CONNECTION.fetch_add(1, Ordering::Relaxed);

    let mut reader = BufReader::with_capacity(
        8 * 1024,
        match stream.try_clone() {
            Ok(handle) => handle,
            Err(_) => return,
        },
    );
    // Bytes of the line in flight. A raw byte buffer, not a String: the
    // manual chunk loop below enforces the frame cap per read, because
    // read_line accumulates without bound inside one call while a sender
    // streams newline-free bytes.
    let mut pending: Vec<u8> = Vec::new();
    // The version this connection negotiated; `None` until a hello names a
    // supported one. Every later decision about what a line may do reads it.
    let mut version: Option<u32> = None;
    // The handshake window, the idle limit and every reply bound are
    // measured from here; `negotiated` and `traffic` keep it current.
    let mut deadlines = Deadlines::new(Instant::now());
    let hold = || env.typing.hold_deadline(conn_id);
    let expire = || env.typing.expire_stuck_keys(conn_id);
    loop {
        // The only thing this connection ever waits on is its own next line.
        // Arming that wait with the cap's deadline is what enforces the cap
        // without a timer thread: no hold means no deadline and the read
        // blocks, and a hold means exactly one wakeup, at the moment the key
        // is due to be lifted.
        // The pre-handshake window is absolute: 5 s from connect to a
        // completed `hello`, never renewed per read, so idle connections
        // cannot hold the four slots forever. Before `hello` a connection can
        // hold no keys, so we skip the typing-lock hold lookup entirely.
        let hold_now = || {
            if version.is_some() {
                hold()
            } else {
                None
            }
        };
        let timeout = deadlines.read_timeout(Instant::now, hold_now);
        if stream.set_read_timeout(timeout).is_err() {
            break;
        }
        // Deadline enforcement must not depend on the traffic going quiet:
        // a client that streams frames keeps the read succeeding forever,
        // so the deadlines are evaluated here every turn, not only in the
        // timeout arm.
        if deadlines.enforce(Site::Turn, Instant::now, hold_now, expire) == Verdict::Drop {
            break;
        }
        // The frame cap, enforced per chunk: a newline-free stream must not
        // grow `pending` without bound (under MemoryMax that becomes a
        // restart loop and then a lockout). 4 KiB is generous — the longest
        // real line, a configure with a kb_file path, is a few hundred
        // bytes. One chunk is one buffer fill, so `pending` is bounded by
        // cap + 8 KiB whatever the sender's pace. Overflow answers once and
        // closes.
        let mut chunk = [0u8; 8192];
        let read = match reader.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => n,
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                if deadlines.enforce(Site::Woken, Instant::now, hold_now, expire) == Verdict::Drop {
                    break;
                }
                continue;
            }
            Err(_) => break,
        };
        deadlines.traffic(Instant::now());
        pending.extend_from_slice(&chunk[..read]);
        // Dispatch every complete line the buffer now holds; the tail
        // without its newline stays for the next chunk.
        let mut poisoned = false;
        let mut write_dead = false;
        while let Some(nl) = pending.iter().position(|byte| *byte == b'\n') {
            // A complete line is capped here, before it is parsed. Breaking
            // without draining leaves the oversized bytes in `pending` for
            // the tail check below, which answers and closes.
            if nl + 1 > MAX_LINE {
                break;
            }
            // Deadlines between commands, not only between reads: one chunk
            // can carry a whole burst, paced slow enough to cross the window,
            // and its late hello must not complete.
            let line_hold = || {
                if version.is_some() {
                    hold()
                } else {
                    None
                }
            };
            if deadlines.enforce(Site::BetweenLines, Instant::now, line_hold, expire)
                == Verdict::Drop
            {
                break;
            }
            let mut line_bytes = pending.drain(..=nl).collect::<Vec<u8>>();
            line_bytes.pop(); // the newline itself
            let Ok(line_str) = String::from_utf8(line_bytes) else {
                // Invalid UTF-8 disconnects rather than guesses, through
                // the release path: a bare `return` would skip release_all
                // and strand every key this client holds.
                poisoned = true;
                break;
            };
            let mut next_version = version;
            let reply = match parse_wire(&line_str, version) {
                WireLine::Empty => "err empty".to_string(),
                WireLine::Hello(hello) => {
                    let ready = env.typing.is_ready();
                    let (reply, negotiated) = negotiate(version, hello, ready);
                    next_version = negotiated;
                    reply
                }
                WireLine::NeedsHello => "err hello first".to_string(),
                WireLine::Ping => "pong".to_string(),
                WireLine::Keyboards => (env.keyboards_reply)(),
                WireLine::Seat(_) if env.typing.is_shutting_down() => {
                    SeatError::ShuttingDown.reply()
                }
                WireLine::Seat(SeatCommand::Events(on)) => {
                    if on {
                        env.subscribers.subscribe(conn_id, &out);
                    } else {
                        env.subscribers.unsubscribe(conn_id);
                    }
                    "ok".to_string()
                }
                // A seat verb can wait on the compositor for seconds (a
                // share and its put-back: up to 11 s). It runs on a worker
                // while this thread keeps the hold cap: a key this
                // connection holds is lifted when the cap comes due, not
                // after the compositor answers. No further line is read
                // meanwhile, so replies stay one per command, in order.
                WireLine::Seat(command) => {
                    let work = seat_work(
                        command,
                        env.seat.clone(),
                        Arc::clone(&env.typing),
                        Arc::clone(&env.custody),
                    );
                    let (tx, rx) = std::sync::mpsc::channel();
                    let spawned = thread::Builder::new()
                        .name("osk-seat-verb".into())
                        .spawn(move || {
                            let _ = tx.send(work());
                        })
                        .is_ok();
                    if spawned {
                        wait_serving_holds(&rx, hold, expire)
                    } else {
                        SeatError::Unreachable.reply()
                    }
                }
                WireLine::Typing(command) => env.typing.apply(&env.custody, command, conn_id),
                WireLine::Unknown => "err unknown command".to_string(),
            };
            // Write the hello reply under the pre-negotiation handshake bound
            // before flipping `deadlines.negotiated()`, so a stalled or late
            // hello cannot stretch past `HANDSHAKE_WINDOW`.
            if !out.write_line(&reply, deadlines.reply_bound(Instant::now())) {
                write_dead = true;
                break;
            }
            if next_version != version {
                version = next_version;
                if version.is_some() {
                    deadlines.negotiated();
                }
            }
        }
        if poisoned || write_dead {
            break;
        }
        // The frame cap is per line, not per batch: coalesced complete
        // commands share this chunk legally, so the cap is measured on what
        // remains — the tail without its newline, the one line still
        // growing.
        if pending.len() > MAX_LINE {
            let _ = out.write_line("err line too long", WRITE_BOUND);
            break;
        }
    }

    env.subscribers.unsubscribe(conn_id);
    // Whatever this connection still holds goes up with it. If the shell
    // restarts mid-chord the compositor would otherwise keep Ctrl logically
    // down for the rest of the session, which looks like a broken machine
    // rather than a broken plugin.
    env.typing.release_all(conn_id);
}

/// A seat verb as work a worker thread can run: everything it needs is
/// owned, and its answer is the reply line.
fn seat_work(
    command: SeatCommand,
    seat: Seat,
    typing: Arc<TypingCore>,
    custody: Arc<Custody>,
) -> impl FnOnce() -> String + Send + 'static {
    move || {
        let stopping = || typing.is_shutting_down();
        match command {
            // What the compositor's kb_file was seen to be goes to custody,
            // for the configure's record decision.
            SeatCommand::Seat => seat_reply(seat.as_deref(), &|kb_file| custody.observe(kb_file)),
            SeatCommand::Switch { device, group } => switch_reply(seat.as_deref(), &device, group),
            SeatCommand::Share(path) => {
                share_reply(seat.as_deref(), &custody, path.as_deref(), &stopping)
            }
            SeatCommand::Events(_) => "ok".to_string(),
        }
    }
}

/// Waits for a seat verb's reply while keeping this connection's hold cap:
/// each time the earliest hold comes due (`deadline`), `expire` lifts what
/// is due, then the wait resumes. With nothing held the wait is plain.
pub(crate) fn wait_serving_holds(
    reply: &std::sync::mpsc::Receiver<String>,
    mut deadline: impl FnMut() -> Option<Instant>,
    mut expire: impl FnMut(),
) -> String {
    use std::sync::mpsc::RecvTimeoutError;
    loop {
        let answer = match deadline() {
            None => reply.recv().map_err(|_| RecvTimeoutError::Disconnected),
            Some(at) => reply.recv_timeout(wait_until(at, Instant::now())),
        };
        match answer {
            Ok(line) => return line,
            Err(RecvTimeoutError::Timeout) => expire(),
            // The worker went away without answering: a reply is still
            // owed, and it is a refusal.
            Err(RecvTimeoutError::Disconnected) => return SeatError::Unreachable.reply(),
        }
    }
}

#[cfg(test)]
mod tests {
    use std::io::BufRead;
    use std::time::Duration;

    use super::*;
    use crate::apply::fake::{Event, RecordingKeyboard};
    use crate::apply::VirtualKeyboard;
    use crate::custody::OwnFiles;
    use crate::seat::fake::ScriptedSeat;
    use crate::seat::{EventSink, SeatEvent};

    fn test_env(
        tag: &str,
        seat: Seat,
    ) -> (
        ServerEnv,
        Arc<RecordingKeyboard>,
        std::path::PathBuf,
    ) {
        let dir = std::env::temp_dir().join(format!("osk-server-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let custody = Arc::new(Custody::new(OwnFiles::in_dir(&dir)));
        let typing = Arc::new(TypingCore::new());
        let kb = Arc::new(RecordingKeyboard::new());
        typing.attach_keyboard(Arc::clone(&kb) as Arc<dyn VirtualKeyboard>, &custody);
        let subscribers = Arc::new(Subscribers::new(Duration::from_secs(2)));
        let env = ServerEnv::production(typing, custody, seat, subscribers)
            .with_keyboards(|| "keyboards\tusb-kbd".to_string());
        (env, kb, dir)
    }

    struct Client {
        writer: UnixStream,
        reader: BufReader<UnixStream>,
    }

    impl Client {
        fn new(stream: UnixStream) -> Self {
            stream
                .set_read_timeout(Some(Duration::from_secs(2)))
                .unwrap();
            let writer = stream.try_clone().unwrap();
            Self {
                writer,
                reader: BufReader::new(stream),
            }
        }

        fn send(&mut self, line: &str) {
            writeln!(self.writer, "{line}").unwrap();
            self.writer.flush().unwrap();
        }

        fn recv(&mut self) -> String {
            let mut line = String::new();
            let n = self.reader.read_line(&mut line).unwrap();
            assert!(n > 0, "expected a line before EOF");
            line.trim_end_matches('\n').to_string()
        }

        fn recv_eof(&mut self) {
            let mut line = String::new();
            assert_eq!(self.reader.read_line(&mut line).unwrap(), 0);
        }
    }

    #[test]
    fn handshake_gating_v6_vs_v7_and_disconnect_releases_holds() {
        let seat: Seat = Some(Arc::new(ScriptedSeat::holding("")));
        let (env, kb, dir) = test_env("v6-v7", seat);
        kb.take_events();

        // Connection 1: pre-handshake gating, then v6 refuses seat verbs.
        let (srv1, cli1) = UnixStream::pair().unwrap();
        let env1 = env.clone();
        let t1 = thread::spawn(move || handle_client(srv1, env1));
        let mut c1 = Client::new(cli1);
        c1.send("");
        assert_eq!(c1.recv(), "err empty");
        c1.send("ping");
        assert_eq!(c1.recv(), "err hello first");
        c1.send("hello 6");
        assert_eq!(c1.recv(), "hello 6");
        c1.send("ping");
        assert_eq!(c1.recv(), "pong");
        c1.send("keyboards");
        assert_eq!(c1.recv(), "keyboards\tusb-kbd");
        c1.send("events on");
        assert_eq!(c1.recv(), "err unknown command", "v6 hides seat verbs");
        c1.send("down AD01");
        assert_eq!(c1.recv(), "ok");
        drop(c1);
        t1.join().unwrap();

        let events = kb.take_events();
        assert!(
            events.contains(&Event::Key { code: 16, state: 0 }),
            "disconnect must release held key: {events:?}"
        );

        // Connection 2: v7 accepts events on/off, receives pushed events, and unsubscribes on EOF.
        let (srv2, cli2) = UnixStream::pair().unwrap();
        let env2 = env.clone();
        let t2 = thread::spawn(move || handle_client(srv2, env2));
        let mut c2 = Client::new(cli2);
        c2.send("hello 7");
        assert_eq!(c2.recv(), "hello 7");
        c2.send("events on");
        assert_eq!(c2.recv(), "ok");
        assert!(env.subscribers.listening());
        env.subscribers.send(SeatEvent::Devices);
        assert_eq!(c2.recv(), "event\tdevices");
        c2.send("switch\tkbd\t1");
        assert_eq!(c2.recv(), "ok");
        c2.send("events off");
        assert_eq!(c2.recv(), "ok");
        assert!(!env.subscribers.listening());
        drop(c2);
        t2.join().unwrap();
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn invalid_utf8_and_line_overflow_disconnect_through_release_path() {
        let (env, kb, dir) = test_env("framing", None);
        kb.take_events();

        // Invalid UTF-8 disconnects and lifts held keys.
        let (srv, cli) = UnixStream::pair().unwrap();
        let env1 = env.clone();
        let t1 = thread::spawn(move || handle_client(srv, env1));
        let mut c = Client::new(cli);
        c.send("hello 7");
        assert_eq!(c.recv(), "hello 7");
        c.send("down AD01");
        assert_eq!(c.recv(), "ok");
        kb.take_events();
        c.writer.write_all(&[0xff, 0xfe, b'\n']).unwrap();
        c.writer.flush().unwrap();
        c.recv_eof();
        t1.join().unwrap();
        assert!(kb.take_events().contains(&Event::Key { code: 16, state: 0 }));

        // Oversized line answers once with `err line too long` and closes.
        let (srv2, cli2) = UnixStream::pair().unwrap();
        let env2 = env.clone();
        let t2 = thread::spawn(move || handle_client(srv2, env2));
        let mut c2 = Client::new(cli2);
        c2.send("hello 7");
        assert_eq!(c2.recv(), "hello 7");
        let huge = format!("tap {}\n", "A".repeat(MAX_LINE + 64));
        c2.writer.write_all(huge.as_bytes()).unwrap();
        c2.writer.flush().unwrap();
        assert_eq!(c2.recv(), "err line too long");
        c2.recv_eof();
        t2.join().unwrap();
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn shutdown_refuses_seat_and_typing_verbs_over_the_socket() {
        let seat: Seat = Some(Arc::new(ScriptedSeat::holding("")));
        let (env, _kb, dir) = test_env("shutdown", seat);
        let (srv, cli) = UnixStream::pair().unwrap();
        let env1 = env.clone();
        let t = thread::spawn(move || handle_client(srv, env1));
        let mut c = Client::new(cli);
        c.send("hello 7");
        assert_eq!(c.recv(), "hello 7");
        env.typing.release_everything();
        c.send("events on");
        assert_eq!(c.recv(), "err shutting down");
        c.send("switch\tkbd\t0");
        assert_eq!(c.recv(), "err shutting down");
        c.send("tap AD01");
        assert_eq!(c.recv(), "err shutting down");
        drop(c);
        t.join().unwrap();
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn serve_caps_clients_at_four_and_reclaims_slots_on_disconnect() {
        let (env, _kb, dir) = test_env("slots", None);
        let sock = dir.join("control.sock");
        let listener = UnixListener::bind(&sock).unwrap();
        thread::spawn(move || serve(listener, env));

        let mut clients = Vec::new();
        for _ in 0..MAX_CLIENTS {
            let mut c = Client::new(UnixStream::connect(&sock).unwrap());
            c.send("hello 7");
            assert_eq!(c.recv(), "hello 7");
            clients.push(c);
        }
        // Fifth client is refused loudly.
        let mut fifth = Client::new(UnixStream::connect(&sock).unwrap());
        assert_eq!(fifth.recv(), "err too many clients");
        fifth.recv_eof();

        // Dropping one client frees a slot for a new connection.
        clients.pop();
        let mut sixth = None;
        for _ in 0..40 {
            let mut c = Client::new(UnixStream::connect(&sock).unwrap());
            // A server still at capacity refuses and closes without reading,
            // so the write or the read may meet a closed socket: not yet.
            let mut line = String::new();
            let answered = writeln!(c.writer, "hello 7")
                .and_then(|()| c.reader.read_line(&mut line));
            if answered.is_ok() && line == "hello 7\n" {
                sixth = Some(c);
                break;
            }
            thread::sleep(Duration::from_millis(20));
        }
        assert!(sixth.is_some(), "slot must be reclaimed after a client disconnects");
        drop(clients);
        drop(sixth);
        let _ = std::fs::remove_dir_all(dir);
    }
}
