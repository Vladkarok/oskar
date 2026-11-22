//! Who is holding which key code (decisions §7).
//!
//! The device is shared, so a code is one logical press however many
//! connections claim it: the press belongs to the first claim and the release
//! to the last, and a claim is what authorizes a release. This module only
//! decides. Every answer names the device writes the caller owes, and the
//! caller performs exactly those, in the order given; nothing here touches
//! Wayland.

use std::collections::{HashMap, HashSet};
use std::time::{Duration, Instant};

/// Modifier bits per held code, one entry per compiled group: the
/// installed keymap's `modifier_masks`. A code absent from it is an ordinary
/// key.
pub(crate) type ModifierMasks = HashMap<u32, Vec<u32>>;

/// One logical press: who is claiming it, and when the device first saw it go
/// down. The instant belongs to the press rather than to any one claim, since
/// the device only holds the key once however many connections want it.
struct Hold {
    claimants: HashSet<u64>,
    since: Instant,
}

/// What a `down` owes the device.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Press {
    /// The first claim: the device sees the key go down.
    Pressed,
    /// Someone already holds the code, this connection perhaps; the claim is
    /// recorded and the device is left alone.
    AlreadyHeld,
}

/// What an `up` owes the device.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Release {
    /// The last claim went: the device sees the key go up.
    Released,
    /// Other connections still claim the code; the device is left alone.
    StillHeld,
    /// The code is held, but not by this connection: refused, nothing changes.
    NotHolding,
    /// Nothing holds the code. The release is still forwarded — the
    /// compositor drops releases for keys it does not consider held, and
    /// refusing would strand a client's view of its own state after a
    /// mid-hold keymap swap released everything behind its back.
    Unclaimed,
}

impl Release {
    /// Whether the device must see a key release for this outcome.
    pub(crate) fn sends_release(self) -> bool {
        matches!(self, Release::Released | Release::Unclaimed)
    }
}

/// One step of a departing connection's cleanup, in the order it runs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Lift {
    pub(crate) code: u32,
    /// Whether the device sees `code` go up.
    pub(crate) release: bool,
    /// For a modifier code, the mask to re-assert right after: the one the
    /// remaining claims imply at that step.
    pub(crate) mask: Option<u32>,
}

/// Everything a departing connection's cleanup owes the device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Departure {
    pub(crate) lifts: Vec<Lift>,
    /// Zero the modifier mask after the lifts. Only when the departure lifted
    /// a claimed code and nothing is held any more: a manual `mods <mask>`
    /// carries no claim, and a connection that held nothing must not wipe a
    /// survivor's mask.
    pub(crate) zero_mask: bool,
}

/// The claim set, and each connection's own list of the codes it pressed.
///
/// The two can disagree, deliberately. A keymap-changing configure drains
/// the claims but not the lists, so a connection that departs after such a
/// drain still sends releases for the codes it believes it holds, and a
/// connection that re-presses one makes a genuinely new device press.
#[derive(Default)]
pub(crate) struct Claims {
    held: HashMap<u32, Hold>,
    pressed: HashMap<u64, Vec<u32>>,
}

impl Claims {
    /// `conn` claims `code`. The claim set is the authority, not the
    /// connection's own list: a duplicate `down` neither re-presses nor
    /// re-claims, and a connection whose claim a drain took can claim again
    /// and press anew.
    pub(crate) fn down(&mut self, conn: u64, code: u32, now: Instant) -> Press {
        let hold = self.held.entry(code).or_insert_with(|| Hold {
            claimants: HashSet::new(),
            since: now,
        });
        let first = hold.claimants.is_empty();
        hold.claimants.insert(conn);
        if first {
            // The stuck-key cap measures the device press, so a re-press
            // after the last claim went restarts the clock.
            hold.since = now;
        }
        let list = self.pressed.entry(conn).or_default();
        if !list.contains(&code) {
            list.push(code);
        }
        if first {
            Press::Pressed
        } else {
            Press::AlreadyHeld
        }
    }

    /// `conn` releases `code`. A connection that never claimed a held code
    /// cannot end another connection's hold.
    pub(crate) fn up(&mut self, conn: u64, code: u32) -> Release {
        let outcome = self.drop_claim(conn, code);
        if outcome != Release::NotHolding {
            if let Some(list) = self.pressed.get_mut(&conn) {
                list.retain(|entry| *entry != code);
            }
        }
        outcome
    }

    fn drop_claim(&mut self, conn: u64, code: u32) -> Release {
        let Some(hold) = self.held.get_mut(&code) else {
            return Release::Unclaimed;
        };
        if !hold.claimants.remove(&conn) {
            return Release::NotHolding;
        }
        if hold.claimants.is_empty() {
            self.held.remove(&code);
            Release::Released
        } else {
            Release::StillHeld
        }
    }

    /// Whether any connection holds `code`. A tap on a held code is refused:
    /// the compositor would drop the duplicate press, and the tap's release
    /// would lift someone else's hold.
    pub(crate) fn is_held(&self, code: u32) -> bool {
        self.held.contains_key(&code)
    }

    #[cfg(test)]
    fn is_empty(&self) -> bool {
        self.held.is_empty()
    }

    /// A departing connection's cleanup: every code on its own list, in the
    /// order it pressed them, released as an `up` from it would be. A code
    /// another connection took over after a drain is left to that connection.
    pub(crate) fn drop_connection(&mut self, conn: u64, masks: &ModifierMasks, group: u32) -> Departure {
        let list = self.pressed.remove(&conn).unwrap_or_default();
        let mut lifts = Vec::new();
        let mut lifted_a_claim = false;
        for code in list {
            let outcome = self.drop_claim(conn, code);
            lifted_a_claim |= outcome != Release::Unclaimed;
            if outcome == Release::NotHolding {
                continue;
            }
            lifts.push(Lift {
                code,
                release: outcome.sends_release(),
                mask: masks
                    .contains_key(&code)
                    .then(|| self.modifier_mask(masks, group)),
            });
        }
        Departure {
            lifts,
            zero_mask: lifted_a_claim && self.held.is_empty(),
        }
    }

    /// Forgets a departing connection's list without releasing anything, for
    /// a device that can no longer be written to; its claims stay for the
    /// shutdown release to lift.
    pub(crate) fn forget(&mut self, conn: u64) {
        self.pressed.remove(&conn);
    }

    /// When `conn` must next wake to enforce the cap: the earliest expiry
    /// among the ordinary codes it claims, or `None` when it claims nothing
    /// capped. Modifiers are exempt: a locked Shift is meant to stay down.
    pub(crate) fn next_deadline(&self, conn: u64, cap: Duration, masks: &ModifierMasks) -> Option<Instant> {
        self.held
            .iter()
            .filter(|(code, hold)| hold.claimants.contains(&conn) && !masks.contains_key(*code))
            .map(|(_, hold)| hold.since + cap)
            .min()
    }

    /// Drops every claim on an ordinary code held `cap` or longer, whoever
    /// claims it — the device holds the key once, so lifting it ends every
    /// claim — and returns the codes the device must see go up. Only the
    /// list of `conn`, the connection enforcing the cap, forgets them.
    pub(crate) fn expire(&mut self, conn: u64, now: Instant, cap: Duration, masks: &ModifierMasks) -> Vec<u32> {
        let expired: Vec<u32> = self
            .held
            .iter()
            .filter(|(code, hold)| !masks.contains_key(*code) && now.duration_since(hold.since) >= cap)
            .map(|(code, _)| *code)
            .collect();
        for code in &expired {
            self.held.remove(code);
        }
        // A set, so the prune stays linear however many expire together:
        // this runs under the typing lock.
        let gone: HashSet<u32> = expired.iter().copied().collect();
        if let Some(list) = self.pressed.get_mut(&conn) {
            list.retain(|entry| !gone.contains(entry));
        }
        expired
    }

    /// Drops every claim and returns the codes the device must see go up,
    /// for a keymap swap or shutdown. The connections' own lists are kept
    /// (see the type).
    pub(crate) fn drain(&mut self) -> Vec<u32> {
        self.held.drain().map(|(code, _)| code).collect()
    }

    /// The modifier mask the claims imply: every bit carried by a held code,
    /// read at `group` — the same position can mean different modifiers per
    /// group. Derived from the claims rather than accumulated, so it cannot
    /// drift out of step with what is pressed.
    pub(crate) fn modifier_mask(&self, masks: &ModifierMasks, group: u32) -> u32 {
        self.held
            .keys()
            .filter_map(|code| match masks.get(code) {
                // A group beyond the keymap's own count wraps in xkb; the
                // first group's bit is the honest answer for it.
                Some(per_group) => per_group
                    .get(group as usize)
                    .or_else(|| per_group.first())
                    .copied(),
                None => None,
            })
            .fold(0, |mask, bit| mask | bit)
    }

    /// The codes `conn` pressed and has not released, in press order.
    #[cfg(test)]
    fn pressed_by(&self, conn: u64) -> &[u32] {
        self.pressed.get(&conn).map_or(&[], Vec::as_slice)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const A: u64 = 1;
    const B: u64 = 2;
    const Q: u32 = 16;
    const W: u32 = 17;
    const SHIFT: u32 = 42;
    const CTRL: u32 = 29;
    const RALT: u32 = 100;
    const CAP: Duration = Duration::from_secs(15);

    /// Shift is bit 0 in both groups; Ctrl is bit 2 in group 0 only; the
    /// right Alt is Mod1 in group 0 and Mod5 in group 1.
    fn masks() -> ModifierMasks {
        HashMap::from([
            (SHIFT, vec![0b1, 0b1]),
            (CTRL, vec![0b100]),
            (RALT, vec![0b1000, 0b1000_0000]),
        ])
    }

    fn at(base: Instant, ms: u64) -> Instant {
        base + Duration::from_millis(ms)
    }

    #[test]
    fn the_first_claim_presses_and_a_second_only_joins() {
        let mut claims = Claims::default();
        let now = Instant::now();
        assert_eq!(claims.down(A, Q, now), Press::Pressed);
        assert_eq!(claims.down(B, Q, now), Press::AlreadyHeld);
        assert_eq!(claims.down(A, Q, now), Press::AlreadyHeld, "a duplicate down re-presses nothing");
        assert_eq!(claims.pressed_by(A), &[Q], "nor lists the code twice");
    }

    #[test]
    fn the_release_belongs_to_the_last_claim() {
        let mut claims = Claims::default();
        let now = Instant::now();
        claims.down(A, Q, now);
        claims.down(B, Q, now);
        assert_eq!(claims.up(A, Q), Release::StillHeld);
        assert!(!Release::StillHeld.sends_release());
        assert!(claims.is_held(Q));
        assert_eq!(claims.up(B, Q), Release::Released);
        assert!(Release::Released.sends_release());
        assert!(claims.is_empty());
        assert_eq!(claims.pressed_by(A), &[] as &[u32]);
        assert_eq!(claims.pressed_by(B), &[] as &[u32]);
    }

    #[test]
    fn a_foreign_up_is_refused_and_changes_nothing() {
        let mut claims = Claims::default();
        claims.down(A, Q, Instant::now());
        assert_eq!(claims.up(B, Q), Release::NotHolding);
        assert!(!Release::NotHolding.sends_release());
        assert!(claims.is_held(Q), "B cannot end A's hold");
        assert_eq!(claims.up(A, Q), Release::Released);
    }

    #[test]
    fn an_up_for_an_unheld_code_is_forwarded() {
        let mut claims = Claims::default();
        assert_eq!(claims.up(A, Q), Release::Unclaimed);
        assert!(Release::Unclaimed.sends_release());
    }

    #[test]
    fn a_tap_is_refused_while_anyone_holds_the_code() {
        let mut claims = Claims::default();
        assert!(!claims.is_held(Q));
        claims.down(B, Q, Instant::now());
        assert!(claims.is_held(Q));
        assert!(!claims.is_held(W));
    }

    #[test]
    fn a_disconnect_releases_only_its_own_claims() {
        let mut claims = Claims::default();
        let now = Instant::now();
        claims.down(A, Q, now);
        claims.down(A, W, now);
        claims.down(B, W, now);
        let departure = claims.drop_connection(A, &masks(), 0);
        assert_eq!(
            departure.lifts,
            vec![
                Lift { code: Q, release: true, mask: None },
                Lift { code: W, release: false, mask: None },
            ],
            "in press order; the shared code stays down for B"
        );
        assert!(!departure.zero_mask, "B still holds something");
        assert!(claims.is_held(W));
        assert!(!claims.is_held(Q));
    }

    #[test]
    fn a_departure_reasserts_the_mask_after_each_modifier_and_zeroes_it_last() {
        let mut claims = Claims::default();
        let now = Instant::now();
        claims.down(A, SHIFT, now);
        claims.down(A, CTRL, now);
        let departure = claims.drop_connection(A, &masks(), 0);
        assert_eq!(
            departure.lifts,
            vec![
                Lift { code: SHIFT, release: true, mask: Some(0b100) },
                Lift { code: CTRL, release: true, mask: Some(0) },
            ],
            "each mask is the one the claims left at that step"
        );
        assert!(departure.zero_mask);
    }

    #[test]
    fn a_connection_that_lifted_no_claim_leaves_the_mask_alone() {
        let mut claims = Claims::default();
        let departure = claims.drop_connection(A, &masks(), 0);
        assert!(departure.lifts.is_empty());
        assert!(!departure.zero_mask, "a manual mask carries no claim to zero");

        // Only forwarded releases (its claims were drained) also lift no claim.
        claims.down(A, Q, Instant::now());
        assert_eq!(claims.drain(), vec![Q]);
        let departure = claims.drop_connection(A, &masks(), 0);
        assert_eq!(departure.lifts, vec![Lift { code: Q, release: true, mask: None }]);
        assert!(!departure.zero_mask);
    }

    #[test]
    fn a_departure_skips_a_code_another_connection_reclaimed() {
        // After a drain A's list still names Q; B then claims it. A's
        // departure must not lift B's hold, yet it counts as a held code for
        // the mask decision.
        let mut claims = Claims::default();
        let now = Instant::now();
        claims.down(A, Q, now);
        claims.drain();
        claims.down(B, Q, now);
        let departure = claims.drop_connection(A, &masks(), 0);
        assert!(departure.lifts.is_empty());
        assert!(!departure.zero_mask);
        assert!(claims.is_held(Q));
    }

    #[test]
    fn a_departure_is_final() {
        let mut claims = Claims::default();
        claims.down(A, Q, Instant::now());
        claims.drop_connection(A, &masks(), 0);
        assert!(claims.drop_connection(A, &masks(), 0).lifts.is_empty());
    }

    #[test]
    fn forgetting_a_connection_keeps_its_claims() {
        let mut claims = Claims::default();
        claims.down(A, Q, Instant::now());
        claims.forget(A);
        assert!(claims.is_held(Q), "the shutdown release still lifts it");
        assert_eq!(claims.pressed_by(A), &[] as &[u32]);
    }

    #[test]
    fn a_drain_lifts_every_claim_but_keeps_the_lists() {
        let mut claims = Claims::default();
        let now = Instant::now();
        claims.down(A, Q, now);
        claims.down(B, W, now);
        let mut drained = claims.drain();
        drained.sort();
        assert_eq!(drained, vec![Q, W]);
        assert!(claims.is_empty());
        assert_eq!(claims.pressed_by(A), &[Q]);
        // The claim set is the authority: a re-claim is a new device press.
        assert_eq!(claims.down(A, Q, now), Press::Pressed);
    }

    #[test]
    fn the_mask_is_every_held_modifier_at_the_active_group() {
        let mut claims = Claims::default();
        let now = Instant::now();
        assert_eq!(claims.modifier_mask(&masks(), 0), 0);
        claims.down(A, Q, now);
        claims.down(A, SHIFT, now);
        claims.down(B, CTRL, now);
        assert_eq!(claims.modifier_mask(&masks(), 0), 0b101);
        // Past Ctrl's own group count its first group's bit stands.
        assert_eq!(claims.modifier_mask(&masks(), 1), 0b101);
        claims.up(A, SHIFT);
        assert_eq!(claims.modifier_mask(&masks(), 0), 0b100);
        // One position, two meanings: the active group picks the bit.
        claims.down(A, RALT, now);
        assert_eq!(claims.modifier_mask(&masks(), 0), 0b1100);
        assert_eq!(claims.modifier_mask(&masks(), 1), 0b1000_0100);
    }

    #[test]
    fn the_deadline_is_this_connections_earliest_ordinary_press() {
        let mut claims = Claims::default();
        let base = Instant::now();
        assert_eq!(claims.next_deadline(A, CAP, &masks()), None, "nothing held, no wakeup");
        claims.down(A, SHIFT, base);
        assert_eq!(claims.next_deadline(A, CAP, &masks()), None, "modifiers are not capped");
        claims.down(B, Q, base);
        assert_eq!(claims.next_deadline(A, CAP, &masks()), None, "another connection's hold is not ours");
        claims.down(A, W, at(base, 500));
        claims.down(A, Q, at(base, 900));
        assert_eq!(
            claims.next_deadline(A, CAP, &masks()),
            Some(base + CAP),
            "joining a press does not restart its clock"
        );
    }

    #[test]
    fn the_cap_lifts_ordinary_codes_from_the_device_press() {
        let mut claims = Claims::default();
        let base = Instant::now();
        claims.down(A, Q, base);
        claims.down(A, SHIFT, base);
        claims.down(B, Q, at(base, 1000));
        assert!(claims.expire(A, at(base, 14_999), CAP, &masks()).is_empty());
        assert_eq!(claims.expire(A, base + CAP, CAP, &masks()), vec![Q], "exactly at the cap");
        assert!(!claims.is_held(Q), "every claim on it ends");
        assert!(claims.is_held(SHIFT), "a held modifier outlives the cap");
        assert_eq!(claims.pressed_by(A), &[SHIFT]);
        assert_eq!(claims.pressed_by(B), &[Q], "only the enforcing connection's list forgets it");
    }

    #[test]
    fn a_press_after_the_last_release_restarts_the_clock() {
        let mut claims = Claims::default();
        let base = Instant::now();
        claims.down(A, Q, base);
        claims.up(A, Q);
        claims.down(A, Q, at(base, 10_000));
        assert_eq!(claims.next_deadline(A, CAP, &masks()), Some(at(base, 10_000) + CAP));
        assert!(claims.expire(A, base + CAP, CAP, &masks()).is_empty());
    }

    #[test]
    fn the_cap_is_whatever_the_caller_passes() {
        let mut claims = Claims::default();
        let base = Instant::now();
        let short = Duration::from_millis(200);
        claims.down(A, Q, base);
        assert_eq!(claims.next_deadline(A, short, &masks()), Some(base + short));
        assert_eq!(claims.expire(A, at(base, 200), short, &masks()), vec![Q]);
        assert_eq!(claims.next_deadline(A, short, &masks()), None);
    }

    /// Expiry runs under the typing lock, so its cost is every other
    /// client's wait: it is linear in the claims, however many expire at
    /// once.
    #[test]
    fn a_bulk_expiry_is_linear() {
        const MANY: u32 = 60_000;
        let base = Instant::now();
        let mut claims = Claims::default();
        for code in 0..MANY {
            claims.held.insert(code, Hold { claimants: HashSet::from([A]), since: base });
        }
        claims.pressed.insert(A, (0..MANY).collect());
        let started = Instant::now();
        let expired = claims.expire(A, at(base, 15_000), CAP, &HashMap::new());
        let took = started.elapsed();
        assert_eq!(expired.len(), MANY as usize);
        assert!(claims.pressed_by(A).is_empty() && claims.is_empty());
        assert!(took < Duration::from_secs(1), "expiring {MANY} claims took {took:?}");
    }
}
