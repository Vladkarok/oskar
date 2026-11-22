//! Custody of the compositor's `input:kb_file`: whose value it is, what the
//! user had before the helper pointed it at the published keymap, what is
//! put back, and what the user is told to set by hand when nothing could be.
//!
//! One `Custody` per process, built from the helper's own files once at
//! startup and handed to every path that asks those questions: the
//! configure (the record), the seat verbs (what the compositor was seen to
//! hold, the share) and the shutdown (the restore and its advice).

use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use crate::seat::{SeatBackend, SeatError};

/// Where the helper publishes the keymap it installed, for the compositor to
/// compile the very same one.
///
/// Two keymaps on a seat is not a cosmetic difference. The compositor hands a
/// focused client whichever keyboard is active, so if ours differs a client
/// gets a keymap swap on every focus change, and every swap resets the group
/// it resolves keys in. Applications that do not re-read the group after a
/// swap then type the previous alphabet until a modifier key arrives.
///
/// Under `$XDG_RUNTIME_DIR` beside the socket: the unit sets `PrivateTmp` so
/// `/tmp` is the helper's own, and `ProtectHome=read-only` rules out `$HOME`.
/// It also means the file dies with the session, which is what keeps a stale
/// `kb_file` from outliving the panel that pointed at it.
///
/// A path only: the directory is created and checked once, at startup
/// (`claim_runtime_dir`), before anything is written into it.
pub(crate) fn published_keymap_path() -> Option<PathBuf> {
    let dir = std::env::var("XDG_RUNTIME_DIR").ok()?;
    Some(PathBuf::from(dir).join("oskar").join("keymap.xkb"))
}

/// Whether a `kb_file` names the file this helper publishes.
pub(crate) fn is_published_keymap(path: &str) -> bool {
    OwnFiles::session().is_some_and(|own| own.is_published(path))
}

/// Writes the installed keymap where the compositor can be pointed at it.
///
/// Renamed into place rather than written in place: the compositor may be
/// reading the path at any moment, and half a keymap compiles into nothing.
pub(crate) fn publish_keymap(text: &str) {
    let Some(own) = OwnFiles::session() else {
        return;
    };
    let path = &own.published;
    let staging = path.with_extension("xkb.new");
    if std::fs::write(&staging, text).is_err() {
        eprintln!("cannot stage the keymap for the compositor");
        return;
    }
    if std::fs::rename(&staging, path).is_err() {
        eprintln!("cannot publish the keymap for the compositor");
        let _ = std::fs::remove_file(&staging);
    }
}

/// The recovery record's file name, beside the published keymap in the
/// runtime directory this helper owns — the one place `ProtectSystem=strict`
/// leaves writable. The unit preserves that directory across service stops
/// (`RuntimeDirectoryPreserve=yes`) so the record survives helper restarts
/// (`oskar upgrade` restarts it) while systemd still removes it when the
/// session ends. The helper outlives a shell crash; the panel does not, and
/// without this record a crashed shell would lose the user's custom keymap
/// source while the compositor keeps compiling the published keymap.
const SOURCE_SIDECAR: &str = "user-keymap-source";

/// The helper's own files: the published keymap and the recovery record
/// beside it. Everything that asks "is this ours?" or "what did the user
/// have?" asks this, so the suites can point it at a scratch directory
/// instead of the live session's.
#[derive(Clone)]
pub(crate) struct OwnFiles {
    published: PathBuf,
}

impl OwnFiles {
    /// The live session's files, resolved from `$XDG_RUNTIME_DIR` once for
    /// the life of the process; `None` without a user session.
    pub(crate) fn session() -> Option<&'static OwnFiles> {
        static SESSION: OnceLock<Option<OwnFiles>> = OnceLock::new();
        SESSION
            .get_or_init(|| published_keymap_path().map(|published| OwnFiles { published }))
            .as_ref()
    }

    #[cfg(test)]
    pub(crate) fn in_dir(dir: &Path) -> Self {
        OwnFiles {
            published: dir.join("keymap.xkb"),
        }
    }

    pub(crate) fn dir(&self) -> &Path {
        self.published.parent().unwrap_or(Path::new("."))
    }

    /// Compared after canonicalising, because the panel builds this path from
    /// `$XDG_RUNTIME_DIR` and the two spellings need not be byte-identical — a
    /// doubled separator or a symlinked runtime directory would otherwise let
    /// our own output back in as an input.
    pub(crate) fn is_published(&self, path: &str) -> bool {
        let theirs = Path::new(path);
        if path.is_empty() {
            return false;
        }
        self.published == theirs
            || match (self.published.canonicalize(), theirs.canonicalize()) {
                (Ok(a), Ok(b)) => a == b,
                _ => false,
            }
    }

    /// The user's own `kb_file` as the last configure recorded it, or empty
    /// when none is recorded.
    fn recorded_source(&self) -> String {
        std::fs::read_to_string(self.dir().join(SOURCE_SIDECAR))
            .map(|text| text.trim().to_string())
            .unwrap_or_default()
    }
}

/// Whether the helper can put a `kb_file` value back faithfully: empty, or an
/// absolute path. A relative one would be resolved against whatever the
/// compositor resolves it against, which the helper cannot know.
fn restorable(value: &str) -> bool {
    value.is_empty() || value.starts_with('/')
}

/// What a configure's `kb_file` says about the user's own keymap source.
#[derive(Debug, PartialEq)]
pub(crate) enum SourceDecision {
    /// The user's own file: remember it verbatim for shell-crash recovery
    /// and for the restore on shutdown.
    Remember(String),
    /// No custom source: the recovery record must not outlive the setting.
    Clear,
    /// Our own published path, or an empty one while the compositor still
    /// compiles the published keymap: keep whatever is recorded. The record
    /// is then the only memory of what the user had, and the restore on
    /// shutdown reads it.
    Leave,
}

/// The compositor's `kb_file` as the helper last saw it — a `seat` read, a
/// share's capture, a confirmed share.
#[derive(Debug, Clone, PartialEq, Default)]
pub(crate) enum LastSeen {
    #[default]
    Unknown,
    Empty,
    Published,
    /// The user's own value, verbatim, whether or not the file exists.
    User(String),
}

impl LastSeen {
    fn of(kb_file: &str, own: &OwnFiles) -> Self {
        let value = kb_file.trim();
        if value.is_empty() {
            LastSeen::Empty
        } else if own.is_published(value) {
            LastSeen::Published
        } else {
            LastSeen::User(value.to_string())
        }
    }
}

/// Writes (or removes) the user's own `kb_file` record atomically: a temp
/// file in the same directory renamed over the target, so a reader sees
/// the old complete value, the new complete value, or nothing — never a
/// partial path.
pub(crate) fn persist_user_source(dir: &Path, source: Option<&str>) -> std::io::Result<()> {
    let target = dir.join(SOURCE_SIDECAR);
    let Some(path) = source else {
        // Removing a missing file is the settled state, not an error: a
        // fresh runtime directory has nothing to clear.
        return match std::fs::remove_file(&target) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(error) => Err(error),
        };
    };
    let tmp = dir.join(format!("{SOURCE_SIDECAR}.tmp-{}", std::process::id()));
    std::fs::write(&tmp, format!("{path}\n"))?;
    std::fs::rename(&tmp, &target)
}

/// The custody of the compositor's `kb_file`: the helper's own files and
/// what the compositor was last seen to hold.
///
/// Lock order: the typing lock (`Shared`), then `seen`, never the reverse.
/// `seen` guards only the last-seen value and is held for one assignment or
/// one clone — never across a filesystem call or a compositor request — so
/// nothing that waits on it can be held up by a stuck mount or a silent
/// compositor. The recovery record itself is the sidecar file, renamed
/// into place whole, and its readers take no lock. That gives three
/// orderings:
///
/// - The record is persisted before the published keymap it belongs to can
///   reach the compositor: `note_configure` runs inside the configure's
///   typing-lock acquisition, before the compile and publish, and the
///   compositor is only ever pointed at the published keymap by a `share`
///   the panel sends after the configure's reply.
/// - Two configures never interleave their records and installs, and a
///   configure that recorded is never refused by the shutdown gate: the
///   gate check, the record and the install are one typing-lock
///   acquisition.
/// - Once shutdown has begun no record is written after the restore reads
///   it: the gate is closed under the typing lock before the restore
///   starts, so a configure in flight finishes its record first and every
///   later one is refused before recording.
pub(crate) struct Custody {
    own: OwnFiles,
    seen: Mutex<LastSeen>,
}

impl Custody {
    pub(crate) fn new(own: OwnFiles) -> Self {
        Custody {
            own,
            seen: Mutex::new(LastSeen::Unknown),
        }
    }

    /// A poisoned lock still guards a whole value: every write under it is
    /// one assignment.
    fn record(&self) -> MutexGuard<'_, LastSeen> {
        self.seen.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The helper's own files, for the suites.
    #[cfg(test)]
    pub(crate) fn own(&self) -> &OwnFiles {
        &self.own
    }

    /// Hears a value the compositor was seen to hold. Judged before the lock
    /// is taken: the judgement reads the filesystem.
    pub(crate) fn observe(&self, kb_file: &str) {
        let seen = LastSeen::of(kb_file, &self.own);
        *self.record() = seen;
    }

    /// A configure's `kb_file` decides the record, read together with what
    /// the compositor was last seen to hold. An empty configure is not
    /// always "the user has none": the panel configures without a `kb_file`
    /// that names a missing file (it cannot be compiled), and while the
    /// compositor is on the published keymap the record is the only memory
    /// of the user's value. The user's setting is theirs either way, so it
    /// is remembered literally — the record holds a path, never the keymap,
    /// and nothing here reads it.
    fn decide(&self, kb_file: &str, last_seen: &LastSeen) -> SourceDecision {
        let trimmed = kb_file.trim();
        if trimmed.is_empty() {
            return match last_seen {
                LastSeen::Published => SourceDecision::Leave,
                LastSeen::User(value) => SourceDecision::Remember(value.clone()),
                LastSeen::Empty | LastSeen::Unknown => SourceDecision::Clear,
            };
        }
        if self.own.is_published(trimmed) {
            return SourceDecision::Leave;
        }
        SourceDecision::Remember(trimmed.to_string())
    }

    /// Records the user's own `kb_file` source from a configure, before
    /// anything else happens to it. Recorded from what the panel sends — the
    /// intent — and not from whether the compile succeeds: even a refused
    /// configure is evidence of what the user had configured, and the
    /// recovery read happens on a shell that no longer has the value
    /// anywhere else. Called under the typing lock, after the configure's
    /// shutdown gate check (the type states why). Returns the decision taken.
    pub(crate) fn note_configure(&self, kb_file: &str) -> SourceDecision {
        let seen = self.record().clone();
        let decision = self.decide(kb_file, &seen);
        let dir = self.own.dir();
        let outcome = match &decision {
            SourceDecision::Remember(path) => persist_user_source(dir, Some(path)),
            SourceDecision::Clear => persist_user_source(dir, None),
            SourceDecision::Leave => Ok(()),
        };
        if let Err(error) = outcome {
            eprintln!("[oskar] could not record the user keymap source: {error}");
        }
        decision
    }

    /// What the compositor's current `kb_file` would have to be put back to
    /// if a change failed: the value itself, or — when the compositor is
    /// already on the published keymap — the user's own recorded source.
    fn capture(&self, current: &str) -> String {
        if self.own.is_published(current) {
            self.own.recorded_source()
        } else {
            current.to_string()
        }
    }

    /// `share` as one transaction: the compositor's `kb_file` is captured
    /// before anything changes, changed and read back, and on any failure
    /// put back to what was captured, inside the put-back's own bound. The
    /// compositor is never left empty unless it was empty, or the put-back
    /// itself failed — which is logged with the value, so the user can set
    /// it by hand.
    ///
    /// Taking the compositor over — pointing it at the published keymap — is
    /// refused while it carries a `kb_file` the helper could not put back.
    /// `stopping` is asked between every two steps: once shutdown has begun,
    /// a share in flight puts the capture back (if it changed anything) and
    /// releases the gate for the shutdown restore. Every value the
    /// compositor was seen to hold is observed.
    pub(crate) fn share(
        &self,
        backend: &dyn SeatBackend,
        path: Option<&str>,
        deadline: Instant,
        stopping: &dyn Fn() -> bool,
    ) -> Result<(), SeatError> {
        let Some(_gate) = backend.lock_kb_file(deadline) else {
            return Err(SeatError::TimedOut);
        };
        if stopping() {
            return Err(SeatError::ShuttingDown);
        }
        let wanted = path.unwrap_or("");
        let current = backend.kb_file(deadline)?;
        self.observe(&current);
        let captured = self.capture(&current);
        let taking_over = self.own.is_published(wanted);
        if !restorable(&captured) && taking_over {
            eprintln!(
                "[oskar] not sharing the keymap: the compositor's kb_file {captured:?} is not an \
                 absolute path, so it could not be put back"
            );
            return Err(SeatError::NotRestorable);
        }
        let step = || {
            if stopping() {
                Err(SeatError::ShuttingDown)
            } else {
                Ok(())
            }
        };
        step()?;
        let changed = (|| {
            // Cleared first only when the setting already names the target:
            // assigning the value it holds is a no-op, and a keymap republished
            // under the same name has to be re-read or the compositor keeps
            // compiling the one before it. Any other change is one write, so
            // there is no moment at which the compositor holds nothing.
            if !wanted.is_empty() && current == wanted {
                backend.write_kb_file("", deadline)?;
                step()?;
            }
            backend.write_kb_file(wanted, deadline)?;
            step()?;
            backend.confirm_kb_file(wanted, deadline, stopping)
        })();
        match changed {
            Ok(()) => {
                self.observe(wanted);
                Ok(())
            }
            Err(error) => {
                if !restorable(&captured) {
                    eprintln!(
                        "{}",
                        Advice::ShareNotRestorable {
                            error: &error,
                            captured: &captured
                        }
                        .render()
                    );
                    return Err(error);
                }
                match put_back(backend, &captured) {
                    Ok(()) => self.observe(&captured),
                    Err(restore) => eprintln!(
                        "{}",
                        Advice::PutBackFailed {
                            error: &error,
                            restore: &restore,
                            captured: &captured
                        }
                        .render()
                    ),
                }
                Err(error)
            }
        }
    }

    /// What the user's `kb_file` should be once the helper is gone: the
    /// recorded source, or empty (unset) when none is recorded or it cannot
    /// be put back. Takes no lock, so the exit watchdog can always ask it.
    pub(crate) fn shutdown_value(&self) -> String {
        let value = self.own.recorded_source();
        if restorable(&value) {
            value
        } else {
            eprintln!("[oskar] the recorded kb_file {value:?} is not absolute; clearing instead");
            String::new()
        }
    }

    /// On the helper's own shutdown, after its keys are released: a
    /// compositor still compiling the published keymap is put back to the
    /// user's recorded source, or cleared when none is recorded. The
    /// published file dies with the runtime directory, and a `kb_file`
    /// naming it must not outlive the process that keeps it current.
    /// Bounded as the invariant below states: the gate wait, one read and
    /// the put-back, each on its own budget.
    pub(crate) fn restore_on_shutdown(&self, backend: &dyn SeatBackend) -> ShutdownRestore {
        let Some(_gate) = backend.lock_kb_file(Instant::now() + SHUTDOWN_GATE_WAIT) else {
            return ShutdownRestore::Failed(SeatError::TimedOut);
        };
        let current = match backend.kb_file(Instant::now() + IO_BOUND) {
            Ok(current) => current,
            Err(error) => return ShutdownRestore::Failed(error),
        };
        if !self.own.is_published(&current) {
            return ShutdownRestore::NotOurs;
        }
        let value = self.shutdown_value();
        match put_back(backend, &value) {
            Ok(()) => ShutdownRestore::Restored(value),
            Err(error) => ShutdownRestore::Failed(error),
        }
    }
}

/// What the restore on shutdown did.
#[derive(Debug, PartialEq)]
pub(crate) enum ShutdownRestore {
    /// The compositor is not on the published keymap: its setting is
    /// someone else's (the user's, a reload's) and stays.
    NotOurs,
    /// The compositor was on the published keymap and now holds this.
    Restored(String),
    /// It could not be read or changed in time.
    Failed(SeatError),
}

/// Why the user has to set `input:kb_file` by hand: every case in which the
/// helper could not leave it as it should be. One renderer, so each case
/// names the value and the way out the same way wherever it arises.
pub(crate) enum Advice<'a> {
    /// The shutdown ran past the exit watchdog; `value` is what the user's
    /// `kb_file` should be.
    Watchdog { after: Duration, value: &'a str },
    /// The restore on shutdown failed.
    RestoreFailed {
        error: &'a SeatError,
        value: &'a str,
    },
    /// A share failed and its capture is a value the helper cannot put back.
    ShareNotRestorable {
        error: &'a SeatError,
        captured: &'a str,
    },
    /// A share failed and so did putting its capture back.
    PutBackFailed {
        error: &'a SeatError,
        restore: &'a SeatError,
        captured: &'a str,
    },
}

impl Advice<'_> {
    /// The log line, without its newline.
    pub(crate) fn render(&self) -> String {
        match self {
            Advice::Watchdog { after, value } => format!(
                "shutdown did not finish in {}s; leaving anyway. If input:kb_file still names \
                 the published keymap, set it to {value:?} by hand or reload Hyprland",
                after.as_secs()
            ),
            Advice::RestoreFailed { error, value } => format!(
                "could not restore kb_file on shutdown ({}); if input:kb_file still names \
                 the published keymap, set it to {value:?} by hand or reload Hyprland",
                error.reply()
            ),
            Advice::ShareNotRestorable { error, captured } => format!(
                "[oskar] share failed ({}); the previous kb_file {captured:?} cannot be put \
                 back; set input:kb_file to it by hand",
                error.reply()
            ),
            Advice::PutBackFailed {
                error,
                restore,
                captured,
            } => format!(
                "[oskar] share failed ({}) and putting kb_file back failed too ({}); set \
                 input:kb_file to {captured:?} by hand, or reload Hyprland",
                error.reply(),
                restore.reply()
            ),
        }
    }
}

// The time bounds, as one invariant. Every compositor request is bounded by
// IO_BOUND on its own.
//
// - SHARE_BOUND covers a whole `share` — the gate wait, the capture, the
//   change and its read-backs.
// - PUT_BACK_BOUND is the put-back's OWN budget, started fresh when it
//   begins, whatever the failed change consumed: one write and one
//   read-back of IO_BOUND each, plus a second for re-reads while the
//   compositor applies the value. Nothing the failed operation did can
//   starve it.
// - On the share's connection (the panel's typing connection) the two add
//   up to 11 s. That is NOT bounded by the 15 s hold cap — the cap counts
//   from the press, and a key pressed shortly before the share would
//   outlast it — so the seat verbs run on a worker while the connection
//   keeps lifting keys as the cap comes due (server.rs,
//   wait_serving_holds).
// - At shutdown the restore waits for the gate at most SHUTDOWN_GATE_WAIT:
//   a share in flight sees the stop at its next step boundary (at most one
//   request, IO_BOUND) and then runs its own put-back (PUT_BACK_BOUND).
//   The restore itself then reads the setting (IO_BOUND) and puts it back
//   (PUT_BACK_BOUND): 14 s in all, inside the 20 s exit watchdog
//   (main.rs) and systemd's 90 s default stop timeout (the unit sets no
//   TimeoutStopSec). A compositor that answers takes milliseconds; the
//   bounds only matter for one that does not.
pub(crate) const IO_BOUND: Duration = Duration::from_secs(2);
pub(crate) const SHARE_BOUND: Duration = Duration::from_secs(6);
pub(crate) const PUT_BACK_BOUND: Duration = Duration::from_secs(5);
pub(crate) const SHUTDOWN_GATE_WAIT: Duration = Duration::from_secs(7);

/// Puts `value` back as the compositor's `kb_file`, verified, inside its
/// own `PUT_BACK_BOUND` from now. No clear first: the value differs from
/// what the compositor holds, or setting it is a no-op that leaves it in
/// place either way. Never interrupted by shutdown: this is the step the
/// shutdown exists to complete.
fn put_back(backend: &dyn SeatBackend, value: &str) -> Result<(), SeatError> {
    let deadline = Instant::now() + PUT_BACK_BOUND;
    backend.write_kb_file(value, deadline)?;
    backend.confirm_kb_file(value, deadline, &|| false)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::seat::fake::{Answer, Call, ScriptedSeat};

    /// A custody over a scratch directory, never the live session's, with
    /// the recovery record as given.
    fn scratch(tag: &str, record: Option<&str>) -> (Custody, PathBuf) {
        let dir = std::env::temp_dir().join(format!("osk-custody-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        persist_user_source(&dir, record).unwrap();
        (Custody::new(OwnFiles::in_dir(&dir)), dir)
    }

    fn recorded(dir: &Path) -> Option<String> {
        std::fs::read_to_string(dir.join(SOURCE_SIDECAR)).ok()
    }

    fn published(custody: &Custody) -> String {
        custody
            .own()
            .dir()
            .join("keymap.xkb")
            .to_string_lossy()
            .to_string()
    }

    /// The helper's own published keymap is never an input.
    ///
    /// The compositor is pointed at that file so the seat has one keymap,
    /// and the path comes back on the next configure. Reading it would
    /// freeze whichever version wrote it: the old keymap would outlive the
    /// code that made it.
    ///
    /// Asked of the decision and not of the filesystem: the real published
    /// path is the live session's keymap, and the suite must not touch it.
    #[test]
    fn the_helpers_own_published_keymap_is_never_read_back() {
        let Some(ours) = published_keymap_path() else {
            // No XDG_RUNTIME_DIR: the helper cannot run at all, and
            // `socket_path` says so at startup.
            return;
        };
        let spelling = ours.to_string_lossy().to_string();
        assert!(is_published_keymap(&spelling), "our own path is ours");
        // The panel builds this path by concatenation, so the spelling it
        // sends need not be the one `published_keymap_path` produces.
        assert!(
            is_published_keymap(&spelling.replace("/oskar/", "//oskar/")),
            "a doubled separator is still our own file"
        );
        assert!(
            !is_published_keymap("/home/someone/my-own.xkb"),
            "a user's keymap is not ours"
        );
        assert!(!is_published_keymap(""), "an RMLVO configure names no file");
        assert!(
            !is_published_keymap(&format!("{spelling}.backup")),
            "a neighbour of ours is not ours"
        );
    }

    /// The sidecar sits beside the published keymap — the one
    /// directory `ProtectSystem=strict` leaves the helper writable, and
    /// the one the unit preserves across service stops so a routine
    /// `oskar upgrade` cannot wipe the record.
    #[test]
    fn the_source_sidecar_lives_beside_the_published_keymap() {
        let Some(published) = published_keymap_path() else {
            return;
        };
        let dir = published
            .parent()
            .expect("the published keymap always has a parent directory");
        let sidecar = dir.join(SOURCE_SIDECAR);
        assert!(sidecar.starts_with(dir));
        assert_ne!(sidecar, published, "the record is not the keymap itself");
    }

    /// The sidecar itself. Written atomically (temp + rename),
    /// re-written in place, and removed on clear — a reader either sees the
    /// old complete value, the new complete value, or nothing.
    #[test]
    fn the_source_sidecar_writes_rewrites_and_clears() {
        let dir = std::env::temp_dir().join(format!("osk-sidecar-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        persist_user_source(&dir, Some("/home/u/custom.xkb")).unwrap();
        assert_eq!(
            std::fs::read_to_string(dir.join(SOURCE_SIDECAR))
                .unwrap()
                .trim(),
            "/home/u/custom.xkb"
        );
        // An edited custom file at the same path is the same record shape:
        // the sidecar holds the path; content is read fresh each compile.
        persist_user_source(&dir, Some("/home/u/custom.xkb")).unwrap();
        persist_user_source(&dir, Some("/home/u/two.xkb")).unwrap();
        assert_eq!(
            std::fs::read_to_string(dir.join(SOURCE_SIDECAR))
                .unwrap()
                .trim(),
            "/home/u/two.xkb"
        );
        persist_user_source(&dir, None).unwrap();
        assert!(!dir.join(SOURCE_SIDECAR).exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The record's three-way decision, as a configure takes it. A user's
    /// own `kb_file` is remembered verbatim — including a path that merely
    /// contains our suffix, which is a user's file by exact identity, not
    /// ours by substring. An RMLVO configure (no file) clears the record:
    /// the recovery value must not outlive the user's own setting. Our
    /// published path is neither remembered nor forgotten — feeding our own
    /// output back is refused elsewhere, and an ambiguous spelling must not
    /// destroy the record.
    #[test]
    fn a_configure_remembers_a_user_source_leaves_ours_and_clears_on_empty() {
        let (custody, dir) = scratch("decide", None);
        assert_eq!(
            custody.note_configure("/home/u/custom.xkb"),
            SourceDecision::Remember("/home/u/custom.xkb".into())
        );
        assert_eq!(recorded(&dir).as_deref(), Some("/home/u/custom.xkb\n"));
        // An unrelated custom path whose suffix resembles the published path
        // is still the user's.
        let lookalike = "/home/u/backups/oskar/keymap.xkb";
        assert_eq!(
            custody.note_configure(lookalike),
            SourceDecision::Remember(lookalike.into())
        );
        let ours = published(&custody);
        assert_eq!(
            custody.note_configure(&ours),
            SourceDecision::Leave
        );
        assert_eq!(
            custody.note_configure(&ours.replace("/keymap.xkb", "//keymap.xkb")),
            SourceDecision::Leave,
            "another spelling of our own file is still ours"
        );
        assert_eq!(
            recorded(&dir).as_deref(),
            Some("/home/u/backups/oskar/keymap.xkb\n")
        );
        assert_eq!(
            custody.note_configure("  "),
            SourceDecision::Clear
        );
        assert_eq!(recorded(&dir), None);
        custody.observe("");
        assert_eq!(
            custody.note_configure(""),
            SourceDecision::Clear
        );
        let _ = std::fs::remove_dir_all(dir);
    }

    /// While the compositor compiles the published keymap, the record is
    /// the only memory of the user's own kb_file — the restore on shutdown
    /// reads it — so an empty configure in that state leaves it standing.
    /// A user path still replaces it: that is new knowledge, not a loss.
    #[test]
    fn the_record_survives_an_empty_configure_while_the_compositor_is_ours() {
        let (custody, dir) = scratch("survives", Some("/home/u/custom.xkb"));
        custody.observe(&published(&custody));
        assert_eq!(
            custody.note_configure(""),
            SourceDecision::Leave
        );
        assert_eq!(
            custody.note_configure(" "),
            SourceDecision::Leave
        );
        assert_eq!(custody.shutdown_value(), "/home/u/custom.xkb");
        assert_eq!(
            custody.note_configure("/home/u/new.xkb"),
            SourceDecision::Remember("/home/u/new.xkb".into())
        );
        assert_eq!(custody.shutdown_value(), "/home/u/new.xkb");
        let _ = std::fs::remove_dir_all(dir);
    }

    /// A user kb_file naming a missing file: the panel configures without
    /// it (it cannot compile), and the record still keeps the user's
    /// literal value, so the restore on shutdown puts back what they set.
    #[test]
    fn a_missing_user_file_is_remembered_literally() {
        let (custody, dir) = scratch("missing", None);
        custody.observe("  /home/u/on-unplugged-media.xkb ");
        assert_eq!(
            custody.note_configure(""),
            SourceDecision::Remember(
                "/home/u/on-unplugged-media.xkb".into()
            )
        );
        assert_eq!(custody.shutdown_value(), "/home/u/on-unplugged-media.xkb");
        let _ = std::fs::remove_dir_all(dir);
    }

    /// A recorded value the helper could not put back faithfully (relative)
    /// is never what the shutdown restores: it clears instead.
    #[test]
    fn a_relative_record_restores_as_a_clear() {
        let (custody, dir) = scratch("relative", Some("keymaps/mine.xkb"));
        assert_eq!(custody.shutdown_value(), "");
        let _ = std::fs::remove_dir_all(dir);
    }

    /// The bounds' invariant above: the put-back fits a write and a
    /// read-back; the shutdown waits out a share's last step and put-back,
    /// and the whole restore fits the exit watchdog, which fits systemd's
    /// default stop timeout (the unit sets none). The hold cap is not in
    /// this sum: the connection keeps it while a seat verb runs (see
    /// hyprland.rs, a_held_key_is_lifted_at_the_cap_while_a_share_hangs).
    #[test]
    fn the_restore_bounds_fit_inside_each_other() {
        assert!(PUT_BACK_BOUND >= IO_BOUND * 2);
        assert!(SHUTDOWN_GATE_WAIT >= IO_BOUND + PUT_BACK_BOUND);
        assert!(SHUTDOWN_GATE_WAIT + IO_BOUND + PUT_BACK_BOUND < crate::EXIT_WATCHDOG);
        assert!(crate::EXIT_WATCHDOG < Duration::from_secs(90));
        let unit = include_str!("../../systemd/oskar.service");
        assert!(!unit.contains("TimeoutStopSec"), "a stop timeout in the unit must be checked here");
    }

    const CUSTOM: &str = "/home/u/custom.xkb";

    fn share(seat: &ScriptedSeat, custody: &Custody, path: Option<&str>) -> Result<(), SeatError> {
        custody.share(seat, path, Instant::now() + SHARE_BOUND, &|| false)
    }

    fn gate_is_free(seat: &ScriptedSeat) -> bool {
        seat.lock_kb_file(Instant::now()).is_some()
    }

    /// A share captures, sets and reads back; a change to a different
    /// value never passes through an empty kb_file, and the same value
    /// again (a republish) is cleared first so the compositor re-reads it.
    #[test]
    fn a_share_captures_then_sets_and_reads_back() {
        let (custody, dir) = scratch("share-ok", None);
        let ours = published(&custody);
        let seat = ScriptedSeat::holding(CUSTOM);
        assert_eq!(share(&seat, &custody, Some(&ours)), Ok(()));
        assert_eq!(seat.held(), ours);
        assert_eq!(seat.calls(), [Call::Read, Call::Write(ours.clone()), Call::Read]);

        let seat = ScriptedSeat::holding(&ours);
        assert_eq!(share(&seat, &custody, Some(&ours)), Ok(()));
        assert_eq!(seat.writes(), ["", ours.as_str()]);

        assert_eq!(share(&seat, &custody, None), Ok(()));
        assert_eq!(seat.held(), "");
        assert_eq!(seat.writes(), ["", ours.as_str(), ""]);
        assert!(gate_is_free(&seat));
        let _ = std::fs::remove_dir_all(dir);
    }

    /// A share whose change does not land puts the captured value back,
    /// and answers with the share's error, not the put-back's.
    #[test]
    fn a_failed_share_puts_the_captured_value_back() {
        let (custody, dir) = scratch("share-fail", None);
        let ours = published(&custody);
        let target = ours.clone();
        // Accepted but never held: the read-back decides.
        let seat = ScriptedSeat::holding(CUSTOM)
            .answering(move |value| (value == target).then_some(Answer::Drop));
        assert_eq!(share(&seat, &custody, Some(&ours)), Err(SeatError::NotApplied));
        assert_eq!(seat.held(), CUSTOM);
        assert_eq!(seat.writes(), [ours.as_str(), CUSTOM]);

        // A republish whose set is refused after the clear landed: the
        // capture of the published keymap is the recorded user source, and
        // that is what the compositor holds afterwards, never the empty
        // value the clear left.
        persist_user_source(custody.own().dir(), Some(CUSTOM)).unwrap();
        let target = ours.clone();
        let seat = ScriptedSeat::holding(&ours)
            .answering(move |value| (value == target).then_some(Answer::Refuse("error: busy")));
        assert_eq!(
            share(&seat, &custody, Some(&ours)),
            Err(SeatError::Refused("error: busy".into()))
        );
        assert_eq!(seat.held(), CUSTOM);
        assert_eq!(seat.writes(), ["", ours.as_str(), CUSTOM]);

        // The put-back refused too: the share's own error is the answer,
        // never the put-back's.
        let target = ours.clone();
        let seat = ScriptedSeat::holding(CUSTOM).answering(move |value| {
            Some(Answer::Refuse(if value == target { "error: share" } else { "error: put-back" }))
        });
        assert_eq!(
            share(&seat, &custody, Some(&ours)),
            Err(SeatError::Refused("error: share".into()))
        );
        assert_eq!(seat.writes(), [ours.as_str(), CUSTOM]);
        assert!(gate_is_free(&seat));
        let _ = std::fs::remove_dir_all(dir);
    }

    /// Shutdown beginning after any one call of a republish (read, clear,
    /// set) ends the share there: nothing changed is left alone, anything
    /// changed is put back to the capture, and the gate is free for the
    /// restore. A stop after the read-back is too late to matter.
    #[test]
    fn a_share_sees_shutdown_between_every_step() {
        let (custody, dir) = scratch("share-stop", Some(CUSTOM));
        let ours = published(&custody);
        let o = ours.as_str();
        // (stop after this many calls, the answer, what is held, the writes)
        type Case<'a> = (usize, Result<(), SeatError>, &'a str, Vec<&'a str>);
        let cases: [Case; 5] = [
            (0, Err(SeatError::ShuttingDown), o, vec![]),
            (1, Err(SeatError::ShuttingDown), o, vec![]),
            (2, Err(SeatError::ShuttingDown), CUSTOM, vec!["", CUSTOM]),
            (3, Err(SeatError::ShuttingDown), CUSTOM, vec!["", o, CUSTOM]),
            (4, Ok(()), o, vec!["", o]),
        ];
        for (after, answer, held, writes) in cases {
            let seat = ScriptedSeat::holding(&ours).stopping_after(after);
            assert_eq!(
                custody.share(&seat, Some(&ours), Instant::now() + SHARE_BOUND, &|| seat.stopped()),
                answer,
                "stop after call {after}"
            );
            assert_eq!(seat.held(), held, "stop after call {after}");
            assert_eq!(seat.writes(), writes, "stop after call {after}");
            assert!(gate_is_free(&seat), "stop after call {after}");
        }
        // A stop seen before anything was asked asks nothing.
        let seat = ScriptedSeat::holding(&ours).stopping_after(0);
        let _ = custody.share(&seat, Some(&ours), Instant::now() + SHARE_BOUND, &|| seat.stopped());
        assert_eq!(seat.calls(), []);
        let _ = std::fs::remove_dir_all(dir);
    }

    /// A relative kb_file cannot be put back faithfully, so the helper does
    /// not take the compositor over from it: nothing is written. A share of
    /// some other path still goes ahead, and when it fails nothing is put
    /// back (the by-hand advice names the value instead).
    #[test]
    fn a_share_does_not_take_over_from_a_relative_kb_file() {
        let (custody, dir) = scratch("share-relative", None);
        let ours = published(&custody);
        let seat = ScriptedSeat::holding("keymaps/mine.xkb");
        assert_eq!(share(&seat, &custody, Some(&ours)), Err(SeatError::NotRestorable));
        assert_eq!(seat.held(), "keymaps/mine.xkb");
        assert_eq!(seat.calls(), [Call::Read]);
        // The panel matches this reply literally.
        let seat = ScriptedSeat::holding("keymaps/mine.xkb");
        assert_eq!(
            crate::seat::share_reply(Some(&seat), &custody, Some(&ours), &|| false),
            "err user keymap not restorable"
        );

        let seat = ScriptedSeat::holding("keymaps/mine.xkb")
            .answering(|value| (value == "/x").then_some(Answer::Drop));
        assert_eq!(share(&seat, &custody, Some("/x")), Err(SeatError::NotApplied));
        assert_eq!(seat.writes(), ["/x"]);
        let _ = std::fs::remove_dir_all(dir);
    }

    /// On shutdown a compositor on the published keymap is put back to the
    /// recorded source, or cleared without one; a kb_file that is not ours
    /// is left as it is; a failed read is the restore failing.
    #[test]
    fn the_shutdown_restore_puts_back_only_our_kb_file() {
        let (custody, dir) = scratch("down", Some(CUSTOM));
        let ours = published(&custody);
        let seat = ScriptedSeat::holding(&ours);
        assert_eq!(custody.restore_on_shutdown(&seat), ShutdownRestore::Restored(CUSTOM.into()));
        assert_eq!(seat.held(), CUSTOM);
        assert_eq!(seat.calls(), [Call::Read, Call::Write(CUSTOM.into()), Call::Read]);

        persist_user_source(custody.own().dir(), None).unwrap();
        let seat = ScriptedSeat::holding(&ours);
        assert_eq!(custody.restore_on_shutdown(&seat), ShutdownRestore::Restored(String::new()));
        assert_eq!(seat.held(), "");

        persist_user_source(custody.own().dir(), Some("keymaps/mine.xkb")).unwrap();
        let seat = ScriptedSeat::holding(&ours);
        assert_eq!(custody.restore_on_shutdown(&seat), ShutdownRestore::Restored(String::new()));

        let seat = ScriptedSeat::holding("/home/u/other.xkb");
        assert_eq!(custody.restore_on_shutdown(&seat), ShutdownRestore::NotOurs);
        assert_eq!(seat.calls(), [Call::Read]);

        let seat = ScriptedSeat::holding(&ours).failing_reads(SeatError::Unreachable);
        assert_eq!(
            custody.restore_on_shutdown(&seat),
            ShutdownRestore::Failed(SeatError::Unreachable)
        );
        assert!(seat.writes().is_empty());

        // The put-back refused: the restore failed, with the compositor's words.
        let seat = ScriptedSeat::holding(&ours).answering(|_| Some(Answer::Refuse("error: no")));
        assert_eq!(
            custody.restore_on_shutdown(&seat),
            ShutdownRestore::Failed(SeatError::Refused("error: no".into()))
        );
        assert!(gate_is_free(&seat));
        let _ = std::fs::remove_dir_all(dir);
    }

    /// One deadline covers the whole share, the gate wait included; the
    /// put-back runs on its own budget whatever the share left of its own.
    #[test]
    fn a_share_out_of_time_answers_timed_out_and_still_puts_back() {
        let (custody, dir) = scratch("share-time", None);
        let ours = published(&custody);
        let short = Duration::from_millis(100);

        // Another change holds the gate past the deadline: nothing is asked.
        let seat = ScriptedSeat::holding(CUSTOM);
        let held = seat.lock_kb_file(Instant::now()).unwrap();
        let started = Instant::now();
        assert_eq!(
            custody.share(&seat, Some(&ours), started + short, &|| false),
            Err(SeatError::TimedOut)
        );
        assert!(started.elapsed() >= short);
        assert!(started.elapsed() < short + Duration::from_millis(500));
        assert!(seat.calls().is_empty());
        drop(held);

        // The capture answers too late: nothing has changed, nothing is written.
        let seat = ScriptedSeat::holding(CUSTOM).delaying(move |_, _| short * 2);
        assert_eq!(
            custody.share(&seat, Some(&ours), Instant::now() + short, &|| false),
            Err(SeatError::TimedOut)
        );
        assert!(seat.writes().is_empty());

        // The read-back answers past the share's deadline: the share is
        // out of time, and the put-back after it is not.
        let seat = ScriptedSeat::holding(CUSTOM)
            .delaying(move |index, _| if index == 2 { short * 2 } else { Duration::ZERO });
        assert_eq!(
            custody.share(&seat, Some(&ours), Instant::now() + short, &|| false),
            Err(SeatError::TimedOut)
        );
        assert_eq!(seat.held(), CUSTOM);
        assert_eq!(seat.calls(), [
            Call::Read,
            Call::Write(ours.clone()),
            Call::Read,
            Call::Write(CUSTOM.into()),
            Call::Read,
        ]);
        let _ = std::fs::remove_dir_all(dir);
    }

    /// A compositor serves one request at a time, and a request timed out
    /// on the helper's side is still being served: the put-back's write
    /// queues behind the stuck read-back, lands once it is through, and
    /// the user's value is what the compositor holds afterwards.
    #[test]
    fn the_put_back_queues_behind_a_read_the_compositor_is_still_serving() {
        let (custody, dir) = scratch("share-queue", None);
        let ours = published(&custody);
        let short = Duration::from_millis(300);
        let hang = Duration::from_millis(1000);
        let seat = ScriptedSeat::holding(CUSTOM)
            .delaying(move |index, _| if index == 2 { hang } else { Duration::ZERO });
        let started = Instant::now();
        assert_eq!(
            custody.share(&seat, Some(&ours), started + short, &|| false),
            Err(SeatError::TimedOut)
        );
        assert_eq!(seat.held(), CUSTOM);
        assert_eq!(seat.writes(), [ours.as_str(), CUSTOM]);
        let answered = seat.answered();
        assert!(
            answered[2] - started < hang - Duration::from_millis(200),
            "the read-back answers at the share's deadline, not when the compositor is done"
        );
        assert!(answered[3] - started >= hang, "the put-back waited behind the stuck read");
        let _ = std::fs::remove_dir_all(dir);
    }

    /// Every by-hand advice line, byte for byte: the value is quoted as the
    /// user has to type it, and each names its way out.
    #[test]
    fn the_advice_names_the_value_and_the_way_out() {
        assert_eq!(
            Advice::Watchdog {
                after: Duration::from_secs(20),
                value: "/home/u/custom.xkb"
            }
            .render(),
            "shutdown did not finish in 20s; leaving anyway. If input:kb_file still names \
             the published keymap, set it to \"/home/u/custom.xkb\" by hand or reload Hyprland"
        );
        assert_eq!(
            Advice::RestoreFailed {
                error: &SeatError::TimedOut,
                value: ""
            }
            .render(),
            "could not restore kb_file on shutdown (err share timed out); if input:kb_file \
             still names the published keymap, set it to \"\" by hand or reload Hyprland"
        );
        assert_eq!(
            Advice::ShareNotRestorable {
                error: &SeatError::NotApplied,
                captured: "keymaps/mine.xkb"
            }
            .render(),
            "[oskar] share failed (err share not applied); the previous kb_file \
             \"keymaps/mine.xkb\" cannot be put back; set input:kb_file to it by hand"
        );
        assert_eq!(
            Advice::PutBackFailed {
                error: &SeatError::NotApplied,
                restore: &SeatError::Unreachable,
                captured: "/home/u/it's.xkb"
            }
            .render(),
            "[oskar] share failed (err share not applied) and putting kb_file back failed too \
             (err seat unreachable); set input:kb_file to \"/home/u/it's.xkb\" by hand, or \
             reload Hyprland"
        );
    }
}
