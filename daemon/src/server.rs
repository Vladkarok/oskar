//! The control socket: accepting clients, framing lines, and the handshake
//! and write bounds every connection lives under.

use std::io::{BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Instant;

use wayland_client::Connection;

use crate::apply::{apply, expire_stuck_keys, hold_deadline, release_all};
use crate::events::{Outbox, SUBSCRIBERS};
use crate::protocol::{negotiate, parse, parse_hello, parse_seat, SeatCommand, SEAT_VERSION};
use crate::custody::Custody;
use crate::deadlines::{wait_until, Deadlines, Site, Verdict, WRITE_BOUND};
use crate::seat::{
    seat_reply, share_reply, startup_keyboard_reply, switch_reply, SeatBackend, SeatError,
};
use crate::state::SharedRef;

/// The compositor seat backend, if this session has one. Shared by every
/// connection; its calls never take the typing lock.
pub(crate) type Seat = Option<Arc<dyn SeatBackend>>;

pub(crate) fn serve(
    listener: UnixListener,
    shared: SharedRef,
    custody: Arc<Custody>,
    connection: Connection,
    seat: Seat,
) {
    const MAX_CLIENTS: usize = 4;
    let clients = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    for stream in listener.incoming().flatten() {
        if clients.fetch_add(1, Ordering::AcqRel) >= MAX_CLIENTS {
            clients.fetch_sub(1, Ordering::AcqRel);
            // Refuse loudly: a silent drop leaves the panel believing the
            // helper healthy while it cannot get in. The panel's rebuild
            // path treats any error line alike.
            let _ = writeln!(&mut { stream }, "err too many clients");
            continue;
        }
        let shared = Arc::clone(&shared);
        let connection = connection.clone();
        let seat = seat.clone();
        let custody = Arc::clone(&custody);
        let spawned = {
            let clients = Arc::clone(&clients);
            thread::Builder::new()
                .name("osk-client".into())
                .spawn(move || {
                    handle_client(stream, shared, custody, connection, seat);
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

fn handle_client(
    stream: UnixStream,
    shared: SharedRef,
    custody: Arc<Custody>,
    connection: Connection,
    seat: Seat,
) {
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

    let mut reader = BufReader::with_capacity(8 * 1024, match stream.try_clone() {
        Ok(handle) => handle,
        Err(_) => return,
    });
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
    let hold = || hold_deadline(&shared, conn_id);
    let expire = || expire_stuck_keys(&shared, &connection, conn_id);
    loop {
        // The only thing this connection ever waits on is its own next line.
        // Arming that wait with the cap's deadline is what enforces the cap
        // without a timer thread: no hold means no deadline and the read
        // blocks, and a hold means exactly one wakeup, at the moment the key
        // is due to be lifted.
        // The pre-handshake window is absolute: 5 s from connect to a
        // completed `hello`, never renewed per read, so idle connections
        // cannot hold the four slots forever. A hold's deadline still wins when it is sooner.
        let now = Instant::now();
        let timeout = deadlines
            .next_wake(now, hold())
            .map(|at| wait_until(at, now));
        if stream.set_read_timeout(timeout).is_err() {
            break;
        }
        // Deadline enforcement must not depend on the traffic going quiet:
        // a client that streams frames keeps the read succeeding forever,
        // so the deadlines are evaluated here every turn, not only in the
        // timeout arm. The idle window is traffic-gated like the others (a
        // client streaming frames keeps the reads succeeding; only silence
        // closes it).
        if deadlines.enforce(Site::Turn, Instant::now(), hold, expire) == Verdict::Drop {
            break;
        }
        // The frame cap, enforced per chunk: a newline-free stream must not
        // grow `pending` without bound (under MemoryMax that becomes a
        // restart loop and then a lockout). 4 KiB is generous — the longest
        // real line, a configure with a kb_file path, is a few hundred
        // bytes. One chunk is one buffer fill, so `pending` is bounded by
        // cap + 8 KiB whatever the sender's pace. Overflow answers once and
        // closes.
        const MAX_LINE: usize = 4096;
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
                // The deadline came due. Pre-handshake past the window:
                // this connection never said hello — drop it, freeing
                // the slot. Post-handshake with no hold, it may be the
                // negotiated-idle window closing — same release path.
                // Otherwise this is the hold cap's wakeup: lift what is
                // due and keep waiting for the rest of the line.
                if deadlines.enforce(Site::Woken, Instant::now(), hold, expire) == Verdict::Drop {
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
            let handshaked = version.is_some();
            // A complete line is capped here, before it is parsed. Breaking
            // without draining leaves the oversized bytes in `pending` for
            // the tail check below, which answers and closes.
            if nl + 1 > MAX_LINE {
                break;
            }
            // Deadlines between commands, not only between reads: one chunk
            // can carry a whole burst,
            // paced slow enough to cross the window, and its late hello
            // must not complete. Breaking here drops the rest of the
            // buffer; the loop-top check finishes dropping the connection.
            if deadlines.enforce(Site::BetweenLines, Instant::now(), hold, expire) == Verdict::Drop {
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
            let line = line_str.trim();
            if line.is_empty() {
                // Even this answers one line: the reply-per-command
                // invariant has no silent case, and the panel's correlation
                // queue pops on it.
                if !out.write_line("err empty", deadlines.reply_bound(Instant::now())) {
                    write_dead = true;
                    break;
                }
                continue;
            }
            // `hello` reports more than "the process is up": a keyboard without a
            // keymap accepts commands and drops every key, so the client must not
            // enable keys until one is loaded. `ping` stays a plain liveness check.
            // The grammar is exactly `hello <u32>`: the handshake is a
            // version gate, not a default, so an old or broken client fails
            // closed instead of negotiating the current version by omission.
            if let Some(hello) = parse_hello(line) {
                let ready = shared.lock().unwrap().is_ready();
                // Set once, never cleared: a later hello naming another
                // version is a protocol confusion, not a re-negotiation.
                let (reply, negotiated) = negotiate(version, hello, ready);
                if !out.write_line(&reply, deadlines.reply_bound(Instant::now())) {
                    write_dead = true;
                    break;
                }
                version = negotiated;
                if version.is_some() {
                    deadlines.negotiated();
                }
                continue;
            }
            // Protocol negotiation is a gate, not a suggestion: until this
            // connection has completed a `hello` the
            // version it speaks for is unknown, and nothing — not ping,
            // not keyboards, and above all not a command that moves keys
            // or keymaps — executes. A client that never negotiates gets
            // its slot's five seconds and one refusal per line.
            if !handshaked {
                if !out.write_line("err hello first", deadlines.reply_bound(Instant::now())) {
                    write_dead = true;
                    break;
                }
                continue;
            }
            if line == "ping" {
                if !out.write_line("pong", deadlines.reply_bound(Instant::now())) {
                    write_dead = true;
                    break;
                }
                continue;
            }
            if line == "keyboards" {
                if !out.write_line(&startup_keyboard_reply(), deadlines.reply_bound(Instant::now())) {
                    write_dead = true;
                    break;
                }
                continue;
            }
            // The seat verbs exist only for a connection that negotiated
            // them; below that version they fall through to the v6 parser,
            // which answers `err unknown command` like any unknown verb.
            // They run without the typing lock: a slow compositor stalls
            // this connection, never another's keys.
            let seat_command = if version.is_some_and(|v| v >= SEAT_VERSION) {
                parse_seat(line)
            } else {
                None
            };
            let reply = match seat_command {
                // Once shutdown has begun the seat verbs are refused, so
                // nothing a connection asks can interleave with the restore
                // the shutdown makes.
                Some(_) if shared.lock().unwrap().shutting_down => {
                    SeatError::ShuttingDown.reply()
                }
                Some(SeatCommand::Events(on)) => {
                    if on {
                        SUBSCRIBERS.subscribe(conn_id, &out);
                    } else {
                        SUBSCRIBERS.unsubscribe(conn_id);
                    }
                    "ok".to_string()
                }
                // A seat verb can wait on the compositor for seconds (a
                // share and its put-back: up to 11 s). It runs on a worker
                // while this thread keeps the hold cap: a key this
                // connection holds is lifted when the cap comes due, not
                // after the compositor answers. No further line is read
                // meanwhile, so replies stay one per command, in order.
                Some(command) => {
                    let work = seat_work(
                        command,
                        seat.clone(),
                        Arc::clone(&shared),
                        Arc::clone(&custody),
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
                None => match parse(line) {
                    Some(command) => apply(&shared, &custody, &connection, command, conn_id),
                    None => "err unknown command".to_string(),
                },
            };
            if !out.write_line(&reply, deadlines.reply_bound(Instant::now())) {
                write_dead = true;
                break;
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

    SUBSCRIBERS.unsubscribe(conn_id);
    // Whatever this connection still holds goes up with it. If the shell
    // restarts mid-chord the compositor would otherwise keep Ctrl logically
    // down for the rest of the session, which looks like a broken machine
    // rather than a broken plugin.
    release_all(&shared, &connection, conn_id);
}

/// A seat verb as work a worker thread can run: everything it needs is
/// owned, and its answer is the reply line.
fn seat_work(
    command: SeatCommand,
    seat: Seat,
    shared: SharedRef,
    custody: Arc<Custody>,
) -> impl FnOnce() -> String + Send + 'static {
    move || {
        let stopping = || shared.lock().unwrap().shutting_down;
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
            Some(at) => reply.recv_timeout(
                wait_until(at, Instant::now()),
            ),
        };
        match answer {
            Ok(line) => return line,
            Err(RecvTimeoutError::Timeout) => expire(),
            // The worker died without answering (a panic): a reply is
            // still owed, and it is a refusal.
            Err(RecvTimeoutError::Disconnected) => return SeatError::Unreachable.reply(),
        }
    }
}
