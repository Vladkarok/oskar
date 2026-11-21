.pragma library

// The hint line's one state table: what the header's single status line
// says, whether it draws in the accent colour, and which chip it carries.
// Pure: the panel hands in the facts, binds the result and translates the
// id through UiStrings; nothing here reads the panel or the keyboard.
//
// state(facts) -> { id, text, accent, action }
//   id      a UiStrings id, or "" when the line is empty or carries text
//   text    an already translated line (the general refusal flash), else ""
//   accent  whether the line draws in the accent colour
//   action  the chip the bar draws: "update" (Copy install command plus
//           Retry), "install" (the install command), "retry" — absent
//           (undefined) when there is none, which is what the bar tests for
//
// facts:
//   kind               the helper lifecycle kind (KeyboardSession.lifecycleKind)
//   saveFailed         a settings or state save has not landed on disk
//   startingElapsedMs  how long the kind has been "starting" (0 outside it)
//   pickRefused        the emoji queue-cap refusal is flashing
//   refusedText        the general refusal flash, already translated; "" off
//   clipboardGone      the paste chip's content is no longer on the clipboard

// The starting notice answers a helper the panel is genuinely waiting on,
// which takes a visible moment — a service ordered against
// graphical-session.target, a socket rebuilt after a drop. A reconfigure
// that briefly closes the typing gate resolves inside a couple of frames;
// naming that would paint the notice and take it away again, which reads
// as a glitch rather than as information. So the state has to hold this
// long before it is named.
var STARTING_HOLD_MS = 400

// Every id state() can name; the suite resolves each in every language.
var IDS = [
    "hint.needsUpdate", "hint.notInstalled", "hint.notRunning",
    "hint.keymapUnavailable", "hint.saveFailed", "hint.starting",
    "hint.pickRefused", "hint.clipboardGone"
]

/// Whether the starting notice may draw: only while the kind is
/// "starting", and only once it has held for STARTING_HOLD_MS.
function startingNoticeDue(kind, elapsedMs) {
    return kind === "starting" && elapsedMs >= STARTING_HOLD_MS
}

// Everything the transients may momentarily cover: the lifecycle states,
// the standing save-failure notice, or nothing. Incompatible and stopped
// outrank a keymap mismatch because without a usable service nothing can
// type, but a connected mismatch is unavailable — never the starting
// notice. Ready is absent on purpose: the notice disappears once the
// handshake succeeds and the line stays empty.
function base(f) {
    if (f.kind === "incompatible")
        return { id: "hint.needsUpdate", text: "", accent: true, action: "update" }
    if (f.kind === "missing")
        return { id: "hint.notInstalled", text: "", accent: true, action: "install" }
    if (f.kind === "stopped")
        return { id: "hint.notRunning", text: "", accent: true, action: "retry" }
    if (f.kind === "unavailable")
        return { id: "hint.keymapUnavailable", text: "", accent: true }
    if (f.saveFailed)
        // A save that cannot land must not lie: the controls already show
        // the new value, the disk does not have it, and on the next shell
        // start the setting is gone. The notice stands until a save lands
        // — the sound row's "unavailable" precedent: a setting that cannot
        // take effect is never silent.
        return { id: "hint.saveFailed", text: "", accent: true }
    if (startingNoticeDue(f.kind, f.startingElapsedMs))
        return { id: "hint.starting", text: "", accent: false }
    return { id: "", text: "", accent: false }
}

/// The line itself. The newest answer to a click wins: a failure names
/// itself here instead of a clear header, and hands the line back when it
/// auto-clears; the standing base, if any, re-shows then. The transients
/// OVERLAY the base and carry its chip through: a refusal flash or a
/// clipboard notice must not mask the Retry/Update chips — the affordance
/// the user was reaching for would otherwise vanish mid-click and return.
/// The text flashes; the chip stays.
function state(f) {
    var b = base(f)
    if (f.pickRefused)
        return { id: "hint.pickRefused", text: "", accent: true, action: b.action }
    if (f.refusedText !== "")
        return { id: "", text: f.refusedText, accent: true, action: b.action }
    if (f.clipboardGone)
        return { id: "hint.clipboardGone", text: "", accent: true, action: b.action }
    return b
}
