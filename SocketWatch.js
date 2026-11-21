.pragma library

// The socket reconnect decision, split out of Keyboard.qml's reconnect
// timer as a pure seam.
//
// Why this exists. Quickshell 0.3.1's Socket can fail to report a peer
// close: the daemon stops, the transport dies, and the `connected`
// property still reads true. Left unguarded this wedges the panel: it
// re-helloes a dead object forever, nothing ever answers, the typing gate
// stays shut, and every key click is a silent no-op — only a restart
// escapes. The one escape the code had — the path check that rebuilds the
// socket — is guarded by `!connected`, so a socket that lies true never
// reaches it.
//
// The watchdog here closes that hole from the other side: the caller
// marks a hello as outstanding the moment it is written and clears the
// mark the moment ANY line arrives from the helper. A daemon that is
// alive answers hello in well under a second, so a hello still
// outstanding past HELLO_STALE_MS means the socket cannot deliver —
// whatever `connected` claims — and the only honest move is rebuilding
// the object. The window is deliberately generous: the helper serves
// each connection in order, so a configure compiling ahead of the hello
// delays its answer, and that ordinary round trip must never earn a
// rebuild (measured in the lab: a 4-layout compile plus the reply lands
// inside 1.5s; the window keeps multiples of that in hand).

/// How long an unanswered hello is believed before the socket is torn
/// down anyway. One reconnect tick (2s) to notice, this window, one tick
/// to act: a wedge recovers inside ~7s.
var HELLO_STALE_MS = 5000

/// One tick's decision.
///
/// state.connected — whether the socket object claims to be open. May lie
///   true on a dead transport (see above); the decision never trusts it
///   alone.
/// state.helloInFlight — a probe (hello or ping) was written and nothing
///   has arrived since. The caller sets it on write and clears it on any
///   read, so any reply — not just the probe's — proves the pipe alive
///   end to end.
/// state.helloAgeMs — milliseconds since that probe was written.
/// state.idle — the panel is healthy and settled: the tick is the slow
///   quiescent probe. Asking with ping (the daemon's own liveness word:
///   hello-gated, one line back, no state) rather than hello, because a
///   hello reply re-handshakes — it drops the typing gate and re-asks for
///   everything, a visible blink on every probe of an otherwise healthy
///   panel.
/// state.probeHold — a paced paste or an armed chord owns the wire. No
///   probe may interleave: the helper answers in order, so a probe's reply
///   would queue behind the chord's lines and take a slot among the acks
///   ChordAcks counts. The tick waits for the next one.
///
/// Returns "hello" (write a hello and mark it outstanding), "ping" (the
/// idle probe: write a ping the same way), "wait" (an outstanding probe is
/// still inside its fair window, or the wire is held), "rebuild" (tear the
/// socket object down and let the loader recreate it), or "path-check"
/// (no socket claims to be open: probe the helper's socket file and
/// rebuild only if it exists — the pre-watchdog behavior).
function reconnectAction(state) {
    if (!state || typeof state !== "object")
        return "path-check"
    var connected = state.connected === true
    if (!connected)
        return "path-check"
    if (state.helloInFlight === true) {
        var age = state.helloAgeMs
        if (typeof age !== "number" || !isFinite(age) || age < 0)
            return "wait"
        return age >= HELLO_STALE_MS ? "rebuild" : "wait"
    }
    if (state.probeHold === true)
        return "wait"
    return state.idle === true ? "ping" : "hello"
}
