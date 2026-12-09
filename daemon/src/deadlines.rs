//! The deadlines one connection lives under: the pre-handshake window, the
//! negotiated idle limit, the hold cap's wakeup and the reply-write bound.
//!
//! Pure: every answer is for an explicit `now` and the hold deadline the
//! caller reads from the claims, so which deadline wins is decided here and
//! tested with explicit instants. The socket waits stay on the real clock.

use std::time::{Duration, Instant};

/// The pre-handshake window and the write bound are both absolute: neither
/// a client that streams frames without pausing nor one that stops reading
/// may extend them.
pub(crate) const HANDSHAKE_WINDOW: Duration = Duration::from_secs(5);
pub(crate) const WRITE_BOUND: Duration = Duration::from_secs(5);

/// A negotiated client also owes traffic: otherwise a client that hello'd
/// and went silent would park one of the four slots for the process
/// lifetime. 60 s of post-handshake silence drops the connection through
/// the ordinary release path. The real panel's health probe speaks every
/// 15 s, and a held key arms its own tighter deadline.
const NEGOTIATED_IDLE: Duration = Duration::from_secs(60);

/// The shortest wait ever armed. A deadline already past wakes at once
/// rather than blocking, and a zero read timeout is an error, not a poll.
const MIN_WAIT: Duration = Duration::from_millis(1);

/// How long to wait from `now` for a wakeup at `at`: never zero.
pub(crate) fn wait_until(at: Instant, now: Instant) -> Duration {
    at.saturating_duration_since(now).max(MIN_WAIT)
}

/// What one connection's deadlines are measured from.
pub(crate) struct Deadlines {
    connected_at: Instant,
    last_activity: Instant,
    negotiated: bool,
}

/// What is due at one instant for hold/idle checks (after the handshake window):
/// a due hold is lifted before silence is judged; silence drops only a
/// negotiated connection that holds nothing capped.
#[derive(Debug, PartialEq, Eq)]
enum Due {
    Nothing,
    LiftHolds,
    DropIdle,
}

/// Where in the connection loop the deadlines are enforced. The three
/// places differ, and the differences are load-bearing:
/// - `Turn`, the top of every read turn: a due hold is lifted, then silence
///   is judged against the hold as it stands after the lift.
/// - `Woken`, a read whose timeout fired: the timeout was armed before the
///   turn's lift, so a claim that vanished in between (the cap, or another
///   client's install draining it) leaves a stale, past-due wakeup. Only a
///   real expiry drops the connection; otherwise whatever is due is lifted
///   and the line keeps being read.
/// - `BetweenLines`, before each command of a chunk: one chunk can carry a
///   whole burst paced across the window, so the window and the cap are
///   checked per command. Silence is not judged — the chunk is traffic.
#[derive(Clone, Copy, Debug)]
pub(crate) enum Site {
    Turn,
    Woken,
    BetweenLines,
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Verdict {
    Keep,
    Drop,
}

impl Deadlines {
    pub(crate) fn new(connected_at: Instant) -> Self {
        Self {
            connected_at,
            last_activity: connected_at,
            negotiated: false,
        }
    }

    /// A `hello` negotiated a version: the window closes for good and the
    /// idle limit starts to count.
    pub(crate) fn negotiated(&mut self) {
        self.negotiated = true;
    }

    /// Bytes arrived. Renews the idle limit only; the pre-handshake window
    /// is measured from the connect, so traffic cannot extend it.
    pub(crate) fn traffic(&mut self, now: Instant) {
        self.last_activity = now;
    }

    /// The end of the pre-handshake window, while it is open. A deadline
    /// beyond the clock's range is treated as due now.
    fn handshake_at(&self, now: Instant) -> Option<Instant> {
        (!self.negotiated).then(|| {
            self.connected_at
                .checked_add(HANDSHAKE_WINDOW)
                .unwrap_or(now)
        })
    }

    /// The end of the idle limit, armed only for a negotiated connection
    /// holding nothing capped: while a hold exists its own wakeup comes
    /// first.
    fn idle_at(&self, now: Instant, hold: Option<Instant>) -> Option<Instant> {
        (self.negotiated && hold.is_none()).then(|| {
            self.last_activity
                .checked_add(NEGOTIATED_IDLE)
                .unwrap_or(now)
        })
    }

    /// Whether an unnegotiated connection has worn its window out.
    fn window_closed(&self, now: Instant) -> bool {
        !self.negotiated && now.saturating_duration_since(self.connected_at) >= HANDSHAKE_WINDOW
    }

    /// What the hold and the silence make due at `now`, the window aside.
    fn due_held(&self, now: Instant, hold: Option<Instant>) -> Due {
        if hold.is_some_and(|deadline| deadline <= now) {
            return Due::LiftHolds;
        }
        if self.negotiated
            && hold.is_none()
            && now.saturating_duration_since(self.last_activity) >= NEGOTIATED_IDLE
        {
            return Due::DropIdle;
        }
        Due::Nothing
    }

    /// Enforces the deadlines at one `site` of the connection loop. `hold`
    /// reads the connection's earliest hold deadline afresh (other clients
    /// can end its claims at any time); `expire` lifts every hold that is
    /// due. The same closures serve `wait_serving_holds`.
    ///
    /// Reading the hold can wait for the typing lock, so every judgement of
    /// the hold, and of the silence it gates, is made at a `clock` read
    /// taken after that read. The window does not depend on the hold and is
    /// judged first.
    pub(crate) fn enforce(
        &self,
        site: Site,
        clock: impl Fn() -> Instant,
        mut hold: impl FnMut() -> Option<Instant>,
        mut expire: impl FnMut(),
    ) -> Verdict {
        if self.window_closed(clock()) {
            return Verdict::Drop;
        }
        let mut due = || {
            let hold = hold();
            self.due_held(clock(), hold)
        };
        match site {
            Site::Turn => match due() {
                Due::LiftHolds => {
                    expire();
                    // Re-check silence against the hold as it stands after the lift.
                    if due() == Due::DropIdle {
                        Verdict::Drop
                    } else {
                        Verdict::Keep
                    }
                }
                Due::DropIdle => Verdict::Drop,
                Due::Nothing => Verdict::Keep,
            },
            Site::Woken => match due() {
                Due::DropIdle => Verdict::Drop,
                _ => {
                    expire();
                    Verdict::Keep
                }
            },
            Site::BetweenLines => {
                if due() == Due::LiftHolds {
                    expire();
                }
                Verdict::Keep
            }
        }
    }

    /// The read timeout for the next turn: until the earliest wake, or
    /// `None` to block until the client speaks. Every deadline (handshake,
    /// hold, idle) is measured from a `clock` read taken after `hold()`, so a
    /// wait on the typing lock never extends the handshake window or a hold.
    pub(crate) fn read_timeout(
        &self,
        clock: impl Fn() -> Instant,
        hold: impl FnOnce() -> Option<Instant>,
    ) -> Option<Duration> {
        let hold = hold();
        let now = clock();
        let handshake = self.handshake_at(now).map(|at| wait_until(at, now));
        let held = hold.map(|at| wait_until(at, now));
        let idle = self.idle_at(now, hold).map(|at| wait_until(at, now));
        [handshake, held, idle].into_iter().flatten().min()
    }

    /// The bound on the NEXT reply write: never more than `WRITE_BOUND`,
    /// and while the handshake window is open, never past its end.
    pub(crate) fn reply_bound(&self, now: Instant) -> Duration {
        if self.negotiated {
            WRITE_BOUND
        } else {
            HANDSHAKE_WINDOW
                .saturating_sub(now.saturating_duration_since(self.connected_at))
                .min(WRITE_BOUND)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    fn secs(base: Instant, s: u64) -> Instant {
        base + Duration::from_secs(s)
    }

    fn ms(base: Instant, ms: u64) -> Instant {
        base + Duration::from_millis(ms)
    }

    fn negotiated(base: Instant) -> Deadlines {
        let mut deadlines = Deadlines::new(base);
        deadlines.negotiated();
        deadlines
    }

    /// Runs `enforce` with a scripted hold: `hold` answers until the first
    /// lift, `after_lift` from then on. Returns the verdict and the lifts.
    fn enforce(
        deadlines: &Deadlines,
        site: Site,
        now: Instant,
        hold: Option<Instant>,
        after_lift: Option<Instant>,
    ) -> (Verdict, u32) {
        let lifts = Cell::new(0);
        let verdict = deadlines.enforce(
            site,
            || now,
            || if lifts.get() == 0 { hold } else { after_lift },
            || lifts.set(lifts.get() + 1),
        );
        (verdict, lifts.get())
    }

    #[test]
    fn an_unnegotiated_connection_wakes_at_the_window_unless_a_hold_is_sooner() {
        let base = Instant::now();
        let deadlines = Deadlines::new(base);
        assert_eq!(deadlines.read_timeout(|| base, || None), Some(Duration::from_secs(5)));
        assert_eq!(
            deadlines.read_timeout(|| base, || Some(secs(base, 2))),
            Some(Duration::from_secs(2))
        );
        assert_eq!(
            deadlines.read_timeout(|| base, || Some(secs(base, 10))),
            Some(Duration::from_secs(5))
        );
    }

    #[test]
    fn a_negotiated_connection_wakes_at_its_idle_limit_or_its_hold() {
        let base = Instant::now();
        let mut deadlines = negotiated(base);
        assert_eq!(deadlines.read_timeout(|| base, || None), Some(Duration::from_secs(60)));
        // While a hold exists the idle limit is not armed, even when the
        // hold falls later than the silence would.
        assert_eq!(
            deadlines.read_timeout(|| base, || Some(secs(base, 90))),
            Some(Duration::from_secs(90))
        );
        assert_eq!(
            deadlines.read_timeout(|| base, || Some(secs(base, 15))),
            Some(Duration::from_secs(15))
        );
        deadlines.traffic(secs(base, 30));
        assert_eq!(
            deadlines.read_timeout(|| secs(base, 30), || None),
            Some(Duration::from_secs(60))
        );
    }

    #[test]
    fn the_handshake_window_is_absolute_under_traffic() {
        // Continuous frames never pause the read, so the window is judged
        // per iteration and from the connect: traffic does not move it.
        let base = Instant::now();
        let mut deadlines = Deadlines::new(base);
        deadlines.traffic(ms(base, 4_900));
        assert_eq!(
            deadlines.read_timeout(|| ms(base, 4_900), || None),
            Some(Duration::from_millis(100))
        );
        assert_eq!(
            enforce(&deadlines, Site::Turn, ms(base, 4_999), None, None),
            (Verdict::Keep, 0)
        );
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 5), None, None),
            (Verdict::Drop, 0)
        );
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 600), None, None),
            (Verdict::Drop, 0)
        );
        // The window outranks a due hold: the connection goes, and its
        // departure releases what it holds.
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 5), Some(secs(base, 1)), None),
            (Verdict::Drop, 0)
        );
        assert_eq!(
            enforce(&negotiated(base), Site::Turn, secs(base, 30), None, None),
            (Verdict::Keep, 0)
        );
    }

    #[test]
    fn idle_is_measured_from_the_last_traffic() {
        let base = Instant::now();
        let mut deadlines = negotiated(base);
        assert_eq!(
            enforce(&deadlines, Site::Turn, ms(base, 59_999), None, None),
            (Verdict::Keep, 0)
        );
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 60), None, None),
            (Verdict::Drop, 0)
        );
        deadlines.traffic(secs(base, 30));
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 89), None, None),
            (Verdict::Keep, 0)
        );
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 90), None, None),
            (Verdict::Drop, 0)
        );
    }

    #[test]
    fn a_due_hold_is_lifted_before_silence_is_judged() {
        let base = Instant::now();
        let deadlines = negotiated(base);
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 15), Some(secs(base, 15)), None),
            (Verdict::Keep, 1)
        );
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 14), Some(secs(base, 15)), None),
            (Verdict::Keep, 0)
        );
        // A hold not yet due keeps silence from counting.
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 600), Some(secs(base, 601)), None),
            (Verdict::Keep, 0)
        );
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 600), Some(secs(base, 15)), Some(secs(base, 601))),
            (Verdict::Keep, 1)
        );
        assert_eq!(
            enforce(&Deadlines::new(base), Site::Turn, secs(base, 2), Some(secs(base, 1)), None),
            (Verdict::Keep, 1)
        );
    }

    #[test]
    fn turn_reads_hold_once_when_nothing_needs_lifting() {
        let base = Instant::now();
        let deadlines = negotiated(base);
        for (now, expected) in [(secs(base, 10), Verdict::Keep), (secs(base, 60), Verdict::Drop)] {
            let reads = Cell::new(0);
            let verdict = deadlines.enforce(
                Site::Turn,
                || now,
                || {
                    reads.set(reads.get() + 1);
                    None
                },
                || {},
            );
            assert_eq!(verdict, expected);
            assert_eq!(reads.get(), 1, "Site::Turn should only acquire the typing lock once");
        }
    }

    #[test]
    fn the_hold_cap_is_enforced_on_every_turn_and_between_lines() {
        let base = Instant::now();
        for deadlines in [Deadlines::new(base), negotiated(base)] {
            for site in [Site::Turn, Site::BetweenLines] {
                assert_eq!(
                    enforce(&deadlines, site, secs(base, 2), Some(secs(base, 1)), None),
                    (Verdict::Keep, 1),
                    "{site:?}"
                );
                assert_eq!(
                    enforce(&deadlines, site, secs(base, 2), Some(secs(base, 3)), None),
                    (Verdict::Keep, 0),
                    "{site:?}: nothing due, nothing lifted"
                );
            }
        }
    }

    #[test]
    fn a_turn_judges_silence_against_the_hold_left_after_the_lift() {
        let base = Instant::now();
        let deadlines = negotiated(base);
        // The lift ended the last claim and the client has been silent past
        // the limit: the same turn drops it.
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 61), Some(secs(base, 15)), None),
            (Verdict::Drop, 1)
        );
        // A claim still held after the lift keeps the connection.
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 61), Some(secs(base, 15)), Some(secs(base, 70))),
            (Verdict::Keep, 1)
        );
        // A lift that could not end the claim is not retried in the same
        // turn: the next wakeup comes back for it.
        assert_eq!(
            enforce(&deadlines, Site::Turn, secs(base, 20), Some(secs(base, 15)), Some(secs(base, 15))),
            (Verdict::Keep, 1)
        );
        assert_eq!(enforce(&deadlines, Site::Turn, secs(base, 60), None, None), (Verdict::Drop, 0));
        assert_eq!(enforce(&deadlines, Site::Turn, secs(base, 59), None, None), (Verdict::Keep, 0));
    }

    #[test]
    fn an_unnegotiated_connection_is_dropped_at_every_site_without_a_lift() {
        let base = Instant::now();
        let deadlines = Deadlines::new(base);
        for site in [Site::Turn, Site::Woken, Site::BetweenLines] {
            assert_eq!(
                enforce(&deadlines, site, secs(base, 5), Some(secs(base, 1)), None),
                (Verdict::Drop, 0),
                "{site:?}"
            );
        }
    }

    #[test]
    fn a_stale_wakeup_after_a_claim_vanished_does_not_drop_the_connection() {
        // The read timeout was armed for a hold; before it fired, the claim
        // vanished. Handshaked and holdless is not enough: only real
        // silence past the limit closes the connection.
        let base = Instant::now();
        let mut deadlines = negotiated(base);
        deadlines.traffic(secs(base, 10));
        assert_eq!(enforce(&deadlines, Site::Woken, secs(base, 25), None, None), (Verdict::Keep, 1));
        assert_eq!(enforce(&deadlines, Site::Woken, secs(base, 70), None, None), (Verdict::Drop, 0));
        // A wakeup while a hold still stands lifts, whatever the silence.
        assert_eq!(
            enforce(&deadlines, Site::Woken, secs(base, 600), Some(secs(base, 600)), None),
            (Verdict::Keep, 1)
        );
        assert_eq!(
            enforce(&deadlines, Site::Woken, secs(base, 600), Some(secs(base, 700)), None),
            (Verdict::Keep, 1)
        );
    }

    #[test]
    fn silence_is_not_judged_between_the_lines_of_a_chunk() {
        let base = Instant::now();
        let deadlines = negotiated(base);
        assert_eq!(
            enforce(&deadlines, Site::BetweenLines, secs(base, 600), None, None),
            (Verdict::Keep, 0)
        );
    }

    #[test]
    fn reply_writes_are_bounded_by_the_remaining_handshake_window() {
        // Negotiated, the fixed write bound stands. Inside the window the
        // write gets only what is left of it; past the window, nothing —
        // a parked write must not carry a late hello home.
        let base = Instant::now();
        let deadlines = Deadlines::new(base);
        assert_eq!(negotiated(base).reply_bound(secs(base, 600)), WRITE_BOUND);
        assert_eq!(deadlines.reply_bound(secs(base, 1)), Duration::from_secs(4));
        assert!(deadlines.reply_bound(secs(base, 6)).is_zero());
        assert_eq!(deadlines.reply_bound(base), HANDSHAKE_WINDOW);
    }

    /// Reading the hold waits for the typing lock, which another client's
    /// command can hold for a while: every judgement of the hold, and of
    /// the silence the hold gates, is made at a clock read taken after that
    /// wait. Here the wait carries the clock from 14 s to 16 s past a hold
    /// due at 15 s.
    #[test]
    fn the_hold_is_judged_at_a_clock_read_after_it_was_read() {
        let base = Instant::now();
        let deadlines = negotiated(base);
        for site in [Site::Turn, Site::BetweenLines] {
            let clock = Cell::new(secs(base, 14));
            let lifts = Cell::new(0);
            let verdict = deadlines.enforce(
                site,
                || clock.get(),
                || {
                    clock.set(secs(base, 16));
                    (lifts.get() == 0).then(|| secs(base, 15))
                },
                || lifts.set(lifts.get() + 1),
            );
            assert_eq!((verdict, lifts.get()), (Verdict::Keep, 1), "{site:?}: the due hold is lifted");
        }
        // Silence judged after the wait: 59 s before it, 61 s after.
        for site in [Site::Turn, Site::Woken] {
            let clock = Cell::new(secs(base, 59));
            let verdict = deadlines.enforce(
                site,
                || clock.get(),
                || {
                    clock.set(secs(base, 61));
                    None
                },
                || {},
            );
            assert_eq!(verdict, Verdict::Drop, "{site:?}: the idle limit has passed");
        }
        // The read timeout is measured from after the wait too, so it
        // never runs past the hold's own deadline.
        let clock = Cell::new(base);
        let timeout = deadlines.read_timeout(
            || clock.get(),
            || {
                clock.set(secs(base, 10));
                Some(secs(base, 15))
            },
        );
        assert_eq!(timeout, Some(Duration::from_secs(5)));
        // A lock wait during an unnegotiated read_timeout must not extend the
        // 5 s handshake window past connect + 5 s.
        let fresh = Deadlines::new(base);
        let clock = Cell::new(base);
        let hs_timeout = fresh.read_timeout(
            || clock.get(),
            || {
                clock.set(secs(base, 4));
                None
            },
        );
        assert_eq!(hs_timeout, Some(Duration::from_secs(1)));
        // In enforce(), the handshake window is judged on the clock read taken
        // before hold() (the real server skips hold() before negotiation).
        let clock = Cell::new(ms(base, 4_999));
        let verdict = fresh.enforce(
            Site::BetweenLines,
            || clock.get(),
            || {
                clock.set(secs(base, 6));
                None
            },
            || {},
        );
        assert_eq!(verdict, Verdict::Keep);
    }

    #[test]
    fn a_wait_is_never_zero() {
        let base = Instant::now();
        // A due deadline still arms a positive wait: the socket refuses a
        // zero read timeout.
        for due in [wait_until(base, secs(base, 1)), wait_until(base, base)] {
            assert!(!due.is_zero());
            assert_eq!(due, MIN_WAIT);
            let (socket, _peer) = std::os::unix::net::UnixStream::pair().unwrap();
            assert!(socket.set_read_timeout(Some(due)).is_ok());
        }
        assert_eq!(wait_until(secs(base, 2), base), Duration::from_secs(2));
    }
}
