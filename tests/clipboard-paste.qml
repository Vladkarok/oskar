import QtQml
import "../ClipboardPaste.js" as ClipboardPaste
import "../ModifierReducer.js" as Modifiers
import "harness.js" as T

QtObject {
    // A reader script's secret discipline, as exact clauses: the hint is
    // named first, the full check (list the types, exit if they cannot be
    // listed, match the hint as a whole line, exit with the secret code)
    // runs once before the read and once after it, and the output is
    // printed only after the second. Substrings are not enough: a check
    // whose `grep` or `exit` is gone still mentions `--list-types`.
    function secretChecksAround(script, readClause) {
        var hint = "h=x-kde-passwordmanagerhint; "
        var check = "types=$(wl-paste --list-types 2>/dev/null) || exit "
            + ClipboardPaste.READ_UNLISTED_EXIT + "; "
            + "types=${types//$'\\r'/}; "
            + "case $'\\n'\"${types,,}\"$'\\n' in *$'\\n'\"$h\"$'\\n'*) exit "
            + ClipboardPaste.READ_SECRET_EXIT + " ;; esac; "
        T.equal(script.indexOf(hint + check), 0,
            "the hint is named first and nothing runs before the check: " + script)
        var first = script.indexOf(check)
        var second = first >= 0 ? script.indexOf(check, first + check.length) : -1
        var third = second >= 0 ? script.indexOf(check, second + check.length) : -1
        var read = script.indexOf(readClause)
        T.equal(first >= 0 && second >= 0 && third === -1, true,
            "exactly two full secret checks: " + script)
        T.equal(script.indexOf("grep"), -1,
            "no grep pipeline that SIGPIPE or a matcher error could fail open: " + script)
        T.equal(script.split("--list-types").length - 1, 2,
            "no type listing outside the checks: " + script)
        T.equal(read > first && read < second, true,
            "one check before the read, one after: " + script)
        T.equal(script.indexOf(readClause, read + 1), -1, "one read: " + script)
        var tail = script.slice(second + check.length)
        T.equal(tail.indexOf("printf %s") >= 0, true,
            "the output is printed only after the second check: " + script)
        T.equal(script.slice(first + check.length, second).indexOf("printf %s"), -1,
            "nothing is printed before the second check: " + script)
    }

    Component.onCompleted: {
        T.test("a paste with the emoji page open targets its search, not the client (R2)", function () {
            // The page owns the panel's input while it is open — every key
            // types into the search — so the chip's paste must land there
            // too. On the old code this determination did not exist and the
            // chord went to the focused external client.
            T.equal(ClipboardPaste.pasteTargetFor(true, false, "", false), "emoji-search")
        })

        T.test("target precedence: armed search, then a field with its whole identity", function () {
            T.equal(ClipboardPaste.pasteTargetFor(false, true, "textColor", false),
                "colour:popover:textColor")
            // The surface rides with the field: the custom editor and the
            // popover can both edit textColor, and a read started in one
            // must not land in the other (rounds 13-14).
            T.equal(ClipboardPaste.pasteTargetFor(false, true, "textColor", true),
                "colour:editor:textColor")
            T.equal(ClipboardPaste.pasteTargetFor(false, false, "", false),
                "external-client")
            // The armed search wins over a live field (opening a field
            // disarms the search, so both-active is not a real state —
            // stated rather than assumed).
            T.equal(ClipboardPaste.pasteTargetFor(true, true, "textColor", false),
                "emoji-search")
        })

        T.test("a local read inserts while its target still stands", function () {
            var started = ClipboardPaste.readStart(ClipboardPaste.readInitial(),
                "emoji-search")
            T.equal(started.action, "read")
            var done = ClipboardPaste.readExited(started.state, started.state.seq,
                "emoji-search")
            T.equal(done.action, "insert")
            T.equal(done.state.pending, false)
        })

        T.test("a local read outliving its target inserts nothing", function () {
            // The page closes (or the field replaces it) while wl-paste is
            // reading: the arrival's determination no longer matches the
            // target the read started for.
            var started = ClipboardPaste.readStart(ClipboardPaste.readInitial(),
                "emoji-search")
            var closed = ClipboardPaste.readExited(started.state, started.state.seq,
                "external-client")
            T.equal(closed.action, "target-changed")
            T.equal(closed.state.pending, false)
            var swapped = ClipboardPaste.readExited(
                ClipboardPaste.readStart(ClipboardPaste.readInitial(),
                    "colour-field").state,
                1, "emoji-search")
            T.equal(swapped.action, "target-changed")
        })

        T.test("a timed-out local read is force-killed and its late answer refused", function () {
            var started = ClipboardPaste.readStart(ClipboardPaste.readInitial(),
                "colour-field")
            var timedOut = ClipboardPaste.readTimedOut(started.state,
                started.state.seq, "colour-field")
            T.equal(timedOut.action, "gone")
            T.equal(timedOut.kill, true)
            var late = ClipboardPaste.readExited(timedOut.state,
                started.state.seq, "colour-field")
            T.equal(late.action, "ignore")
        })

        T.test("a timeout under a changed target retires without the gone hint", function () {
            // The page closed while the dead owner was blocking the read:
            // retiring the kill is still mandatory, but this is not
            // "content gone" — the panel simply has no local target any more.
            var started = ClipboardPaste.readStart(ClipboardPaste.readInitial(),
                "emoji-search")
            var done = ClipboardPaste.readTimedOut(started.state,
                started.state.seq, "external-client")
            T.equal(done.action, "target-changed")
            T.equal(done.kill, true)
        })

        T.test("a second local read cannot replace an in-flight one", function () {
            var first = ClipboardPaste.readStart(ClipboardPaste.readInitial(),
                "colour-field")
            var second = ClipboardPaste.readStart(first.state, "emoji-search")
            T.equal(second.action, "ignore")
            T.equal(second.state.target, "colour-field")
            T.equal(second.state.seq, first.state.seq)
            // Once settled, a new read takes the next sequence — and an
            // answer from the old one is then refused.
            var settled = ClipboardPaste.readExited(first.state, first.state.seq,
                "colour-field")
            T.equal(settled.action, "insert")
            var restart = ClipboardPaste.readStart(settled.state, "emoji-search")
            T.equal(restart.action, "read")
            T.equal(restart.state.seq, first.state.seq + 1)
            var stale = ClipboardPaste.readExited(restart.state, first.state.seq,
                "colour-field")
            T.equal(stale.action, "ignore")
            T.equal(stale.state.pending, true)
        })

        // The delivery transaction: one pick owns the clipboard and the
        // paste chord end to end. A pick while
        // another is unfinished queues in order — a queued payload must
        // never replace the clipboard owner an unfinished paste still
        // depends on, and usage/settle/close happen only at the chord's
        // real completion, never at its dispatch.

        T.test("a pick publishes; a rapid second pick queues in order", function () {
            var first = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀")
            T.equal(first.action, "publish")
            T.equal(first.state.pending, "😀")
            var second = ClipboardPaste.txnPick(first.state, "🔥")
            T.equal(second.action, "queued")
            // The running pick keeps the clipboard, the sequence and its
            // own click-time class; the queued pick is a
            // {emoji, clientClass} pair awaiting promotion.
            T.equal(second.state.pending, "😀")
            T.equal(second.state.seq, first.state.seq)
            T.deepEqual(second.state.queue,
                [{ emoji: "🔥", clientClass: "" }])
        })

        T.test("an empty payload is refused, never wedging the queue", function () {
            // Nothing could verify against an empty pick, so accepting it
            // would strand the machine in a transaction that can neither
            // serve nor drop — and every later pick behind it (review
            // finding). Refusal is the only safe answer.
            var refused = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "")
            T.equal(refused.action, "refused")
            T.equal(refused.state.pending, "")
            T.deepEqual(refused.state.queue, [])
            var busy = ClipboardPaste.txnPick(
                ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀").state,
                "")
            T.equal(busy.action, "refused")
            T.deepEqual(busy.state.queue, [])
        })

        T.test("a queued pick publishes only after the running chord completes", function () {
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀")
            var served = ClipboardPaste.txnServed(started.state,
                started.state.seq, "😀")
            T.equal(served.action, "chord")
            // The chord is dispatching: nothing starts behind it, and a
            // third pick queues like the second did.
            var midChord = ClipboardPaste.txnPick(served.state, "🎉")
            T.equal(midChord.action, "queued")
            T.equal(ClipboardPaste.txnNext(midChord.state).action, "none")
            var done = ClipboardPaste.txnChordDone(midChord.state, midChord.state.seq, true)
            T.equal(done.action, "completed")
            T.equal(done.emoji, "😀")
            var next = ClipboardPaste.txnNext(done.state)
            T.equal(next.action, "publish")
            T.equal(next.emoji, "🎉")
        })

        T.test("rapid A→B picks dispatch A once then B once, in order", function () {
            // The audit's race, at the machine seam: B must not publish
            // (replace the clipboard owner) between A's dispatch and A's
            // completion, and each pick earns exactly one completion.
            var publishes = []
            var completions = []
            var state = ClipboardPaste.txnInitial()
            var pick = function (emoji) {
                var picked = ClipboardPaste.txnPick(state, emoji)
                state = picked.state
                if (picked.action === "publish") publishes.push(emoji)
            }
            var settle = function (served, success) {
                var servedOut = ClipboardPaste.txnServed(state, state.seq, served)
                state = servedOut.state
                if (servedOut.action === "chord") {
                    var done = ClipboardPaste.txnChordDone(state, state.seq, success)
                    state = done.state
                    if (done.action === "completed") completions.push(done.emoji)
                }
                var next = ClipboardPaste.txnNext(state)
                state = next.state
                if (next.action === "publish") publishes.push(next.emoji)
            }
            pick("😀")
            pick("🔥")
            T.deepEqual(publishes, ["😀"])
            settle("😀", true)
            T.deepEqual(publishes, ["😀", "🔥"])
            T.deepEqual(completions, ["😀"])
            settle("🔥", true)
            T.deepEqual(completions, ["😀", "🔥"])
            T.equal(state.pending, "")
            T.deepEqual(state.queue, [])
        })

        T.test("a second pick cannot replace the running pick's clipboard owner", function () {
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀")
            var queued = ClipboardPaste.txnPick(started.state, "🔥")
            // B was never published, so nothing of B's can satisfy A's
            // verify; a stray answer carrying B is a mismatch, never a
            // chord for A.
            T.equal(queued.state.pending, "😀")
            var stray = ClipboardPaste.txnServed(queued.state,
                queued.state.seq, "🔥")
            T.equal(stray.action, "retry")
            T.equal(stray.state.pending, "😀")
        })

        T.test("a three-pick queue drains in order without losing anyone", function () {
            var state = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀").state
            state = ClipboardPaste.txnPick(state, "🔥").state
            state = ClipboardPaste.txnPick(state, "🎉").state
            T.deepEqual(state.queue,
                [{ emoji: "🔥", clientClass: "" }, { emoji: "🎉", clientClass: "" }])
            state = ClipboardPaste.txnServed(state, state.seq, "😀").state
            state = ClipboardPaste.txnChordDone(state, state.seq, true).state
            var b = ClipboardPaste.txnNext(state)
            T.equal(b.action, "publish")
            T.equal(b.emoji, "🔥")
            T.deepEqual(b.state.queue, [{ emoji: "🎉", clientClass: "" }])
            // The promoted pick's sequence is new, so answers from the
            // finished transaction cannot masquerade for it.
            T.equal(b.state.seq > state.seq, true)
            var c = ClipboardPaste.txnNext(
                ClipboardPaste.txnChordDone(
                    ClipboardPaste.txnServed(b.state, b.state.seq, "🔥").state,
                    b.state.seq, true).state)
            T.equal(c.action, "publish")
            T.equal(c.emoji, "🎉")
            T.deepEqual(c.state.queue, [])
            T.equal(ClipboardPaste.txnNext(
                ClipboardPaste.txnChordDone(
                    ClipboardPaste.txnServed(c.state, c.state.seq, "🎉").state,
                    c.state.seq, true).state).action, "none")
        })

        T.test("a refused or aborted chord is a cancellation, never a completion", function () {
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀")
            var served = ClipboardPaste.txnServed(started.state,
                started.state.seq, "😀")
            var refused = ClipboardPaste.txnChordDone(served.state, served.state.seq, false)
            T.equal(refused.action, "cancelled")
            T.equal(refused.emoji, undefined)
            // The queue still gets its turn.
            var withB = ClipboardPaste.txnPick(served.state, "🔥")
            var after = ClipboardPaste.txnChordDone(withB.state, withB.state.seq, false)
            T.equal(after.action, "cancelled")
            var next = ClipboardPaste.txnNext(after.state)
            T.equal(next.action, "publish")
            T.equal(next.emoji, "🔥")
        })

        T.test("a retry moves the sequence so a killed verify cannot answer for it", function () {
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀")
            var retried = ClipboardPaste.txnServed(started.state,
                started.state.seq, "")
            T.equal(retried.action, "retry")
            T.equal(retried.state.attempts, 1)
            T.equal(retried.state.seq, started.state.seq + 1)
            var late = ClipboardPaste.txnServed(retried.state,
                started.state.seq, "")
            T.equal(late.action, "stale")
            T.equal(late.state.attempts, 1)
            var ok = ClipboardPaste.txnServed(retried.state,
                retried.state.seq, "😀")
            T.equal(ok.action, "chord")
        })

        T.test("a verify answer that lands after the chord is stale", function () {
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀")
            var served = ClipboardPaste.txnServed(started.state,
                started.state.seq, "😀")
            T.equal(served.action, "chord")
            // The paste is dispatching; a duplicate answer for the same
            // sequence must not start a second chord.
            var duplicate = ClipboardPaste.txnServed(served.state,
                served.state.seq, "😀")
            T.equal(duplicate.action, "stale")
        })

        T.test("five unanswered verifies drop the pick and publish the queued one", function () {
            var state = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀").state
            state = ClipboardPaste.txnPick(state, "🔥").state
            for (var i = 1; i <= 4; i++) {
                var retried = ClipboardPaste.txnServed(state, state.seq, "")
                T.equal(retried.action, "retry")
                state = retried.state
            }
            var dropped = ClipboardPaste.txnServed(state, state.seq, "")
            T.equal(dropped.action, "drop")
            T.equal(dropped.state.pending, "")
            // The queued pick inherits the machine, not the failure.
            var next = ClipboardPaste.txnNext(dropped.state)
            T.equal(next.action, "publish")
            T.equal(next.emoji, "🔥")
            T.equal(next.state.attempts, 0)
            // Nothing lingers to fire later.
            var late = ClipboardPaste.txnServed(next.state, state.seq, "😀")
            T.equal(late.action, "stale")
        })

        T.test("cancelling drops the queue and late answers count for nothing", function () {
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀")
            var withB = ClipboardPaste.txnPick(started.state, "🔥")
            var cancelled = ClipboardPaste.txnCancel(withB.state)
            T.equal(cancelled.action, "dropped")
            T.equal(cancelled.state.pending, "")
            T.deepEqual(cancelled.state.queue, [])
            T.equal(ClipboardPaste.txnCancel(cancelled.state).action, "ignore")
            var late = ClipboardPaste.txnServed(cancelled.state,
                started.state.seq, "😀")
            T.equal(late.action, "stale")
            T.equal(ClipboardPaste.txnNext(cancelled.state).action, "none")
        })

        T.test("a chord completing after a cancel records no usage", function () {
            // The transaction was cancelled mid-dispatch: it is
            // dead, so its late completion — successful or not —
            // must land as nothing.
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀")
            var served = ClipboardPaste.txnServed(started.state,
                started.state.seq, "😀")
            var cancelled = ClipboardPaste.txnCancel(served.state)
            T.equal(cancelled.action, "dropped")
            var lateDone = ClipboardPaste.txnChordDone(cancelled.state, cancelled.state.seq, true)
            T.equal(lateDone.action, "ignore")
            T.equal(lateDone.emoji, undefined)
        })

        // The pick's target class is derived ONCE, at the click, and
        // travels with the payload through publish, verify and chord.
        // Re-deriving it at the chord's arrival risks disagreeing with
        // the click-time read — a kitty pick could land wine-shaped
        // (bare Ctrl+V, no Shift, no "paste chord for kitty" line).
        // One derivation, one table: whatever the ambient focus read
        // says by the time the clipboard transaction lands, the chord
        // answers for the class the pick was clicked for.

        T.test("a pick remembers the client class it was clicked for, through verify to the chord", function () {
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(),
                "😀", "kitty")
            T.equal(started.action, "publish")
            T.equal(started.state.clientClass, "kitty")
            // Verify rounds and retries never lose it.
            var retried = ClipboardPaste.txnServed(started.state,
                started.state.seq, "")
            T.equal(retried.action, "retry")
            T.equal(retried.state.clientClass, "kitty")
            var served = ClipboardPaste.txnServed(retried.state,
                retried.state.seq, "😀")
            T.equal(served.action, "chord")
            T.equal(served.state.clientClass, "kitty")
        })

        T.test("the chord answers for the pick's own class — a kitty pick never turns wine at arrival", function () {
            // The disagreement the old arrival-time re-derivation allowed:
            // between the click and the chord, focus and the fallback
            // memory both move. With the class carried, the routing table
            // sees exactly what the pick saw, so the shapes cannot diverge.
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(),
                "😀", "kitty")
            var served = ClipboardPaste.txnServed(started.state,
                started.state.seq, "😀")
            var chord = Modifiers.pasteChordForClass(served.state.clientClass)
            T.equal(chord.ctrl, true)
            T.equal(chord.shift, true)
            T.equal(chord.position, "AB04")
            // ...and the wine shape the matrix measured is what a wine
            // class pick still earns — the table itself was never wrong.
            var winePick = ClipboardPaste.txnPick(
                ClipboardPaste.txnInitial(), "😀", "steam_proton")
            var wineChord = Modifiers.pasteChordForClass(
                winePick.state.clientClass)
            T.equal(wineChord.ctrl, true)
            T.equal(wineChord.shift, false)
        })

        T.test("queued picks keep their own click-time classes through promotion", function () {
            // Two rapid picks can be for different clients (the first
            // click's chat, then the user switched and clicked again): the
            // queue entry is the pick, class and all — promotion is not a
            // re-derivation.
            var a = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(),
                "😀", "kitty")
            var b = ClipboardPaste.txnPick(a.state, "🔥", "steam_proton")
            T.equal(b.action, "queued")
            var done = ClipboardPaste.txnChordDone(
                ClipboardPaste.txnServed(b.state, b.state.seq, "😀").state,
                b.state.seq, true)
            T.equal(done.action, "completed")
            var next = ClipboardPaste.txnNext(done.state)
            T.equal(next.action, "publish")
            T.equal(next.emoji, "🔥")
            T.equal(next.state.clientClass, "steam_proton")
        })

        T.test("each pick completes with the arm generation it was made under", function () {
            var a = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(),
                "😀", "foot", "read", 1)
            var b = ClipboardPaste.txnPick(a.state, "🔥", "foot", "read", 2)
            T.equal(b.action, "queued")
            var ready = ClipboardPaste.txnSnapshotted(b.state, b.state.seq, { text: "x" })
            var retried = ClipboardPaste.txnServed(ready.state, ready.state.seq, "x")
            var served = ClipboardPaste.txnServed(retried.state, retried.state.seq, "😀")
            var first = ClipboardPaste.txnChordDone(served.state, served.state.seq, true)
            T.equal(first.action, "completed")
            T.equal(first.armSeq, 1)
            var next = ClipboardPaste.txnNext(first.state)
            served = ClipboardPaste.txnServed(next.state, next.state.seq, "🔥")
            T.equal(ClipboardPaste.txnChordDone(
                served.state, served.state.seq, true).armSeq, 2)
        })

        T.test("a pick whose class did not resolve carries the empty class, never a guess", function () {
            // focusedClientClass() could not name the client: the empty
            // class rides the transaction so the routing table applies its
            // own empty rule (the terminal-safe chord), rather than an
            // arrival-time read inventing a different answer.
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(),
                "😀", "")
            T.equal(started.state.clientClass, "")
            var chord = Modifiers.pasteChordForClass(
                ClipboardPaste.txnServed(started.state, started.state.seq,
                    "😀").state.clientClass)
            T.equal(chord.shift, true)
            T.equal(chord.position, "AB04")
        })

        T.test("terminal outcomes leave the machine with no carried class", function () {
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(),
                "😀", "kitty")
            var cancelled = ClipboardPaste.txnChordDone(
                ClipboardPaste.txnServed(started.state, started.state.seq,
                    "😀").state, started.state.seq, false)
            T.equal(cancelled.state.clientClass, "")
            var dropped = ClipboardPaste.txnPick(
                ClipboardPaste.txnInitial(), "😀", "kitty")
            var dead = ClipboardPaste.txnCancel(dropped.state)
            T.equal(dead.state.clientClass, "")
        })

        // ---- a stalled verify and a full queue ----

        T.test("a stalled verify drops the pick and hands the queue over", function () {
            // A clipboard owner that never finishes its read can stall the
            // verify forever: the watchdog's timeout is a terminal drop —
            // the same shape the five-mismatch limit already makes —
            // loud, no chord, and the next queued pick proceeds.
            var started = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(),
                "😀", "kitty")
            var queued = ClipboardPaste.txnPick(started.state, "🔥", "kitty")
            T.equal(queued.action, "queued")
            var timedOut = ClipboardPaste.txnVerifyTimedOut(
                queued.state, queued.state.seq)
            T.equal(timedOut.action, "drop")
            T.equal(timedOut.state.phase, "idle")
            T.equal(timedOut.state.queue.length, 1)
            var next = ClipboardPaste.txnNext(timedOut.state)
            T.equal(next.action, "publish")
            T.equal(next.emoji, "🔥")
            // A stale sequence — the verify this timeout describes is not
            // the one the machine holds — changes nothing.
            var stale = ClipboardPaste.txnVerifyTimedOut(queued.state, 0)
            T.equal(stale.action, "ignore")
            T.equal(stale.state, queued.state)
        })

        T.test("the queue refuses to grow without bound", function () {
            // Picks accumulate behind a stalled transaction (finding 2's
            // second half): three may wait, the fourth is refused at the
            // door and the queue stays at three.
            var state = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(),
                "😀", "kitty").state
            for (var i = 0; i < 3; i++) {
                var queued = ClipboardPaste.txnPick(state, "🔥", "kitty")
                T.equal(queued.action, "queued")
                state = queued.state
            }
            T.equal(state.queue.length, 3)
            var fourth = ClipboardPaste.txnPick(state, "😅", "kitty")
            T.equal(fourth.action, "refused-full")
            T.equal(fourth.state.queue.length, 3)
        })

        T.test("a cancelled chord's late verdict cannot complete the next pick", function () {
            // A's chord dispatched, was
            // cancelled mid-flight, B started and reached ITS pasting — and
            // A's delayed reply still said "pasting" and recorded B as
            // successful mid-dispatch. The verdict now carries the seq it
            // was armed for; a verdict that names another transaction is
            // stale, whatever the phase says.
            var a = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(),
                "😀", "kitty")
            var aChord = ClipboardPaste.txnServed(a.state, a.state.seq, "😀")
            var aSeq = aChord.state.seq
            var gone = ClipboardPaste.txnCancel(aChord.state)
            T.equal(gone.action, "dropped")
            // B runs the whole way to its own chord.
            var b = ClipboardPaste.txnPick(gone.state, "🔥", "kitty")
            T.equal(b.action, "publish")
            var bChord = ClipboardPaste.txnServed(b.state, b.state.seq, "🔥")
            T.equal(bChord.action, "chord")
            T.equal(bChord.state.phase, "pasting")
            // A's late success lands on B's machine: stale, nothing
            // recorded, B still owns its own verdict.
            var late = ClipboardPaste.txnChordDone(bChord.state, aSeq, true)
            T.equal(late.action, "stale", "the phase alone must not answer")
            T.equal(late.state.phase, "pasting")
            T.equal(late.state.pending, "🔥")
            // B's own verdict still completes B.
            var own = ClipboardPaste.txnChordDone(
                bChord.state, bChord.state.seq, true)
            T.equal(own.action, "completed")
            T.equal(own.emoji, "🔥")
        })

        // ---- the clipboard a pick replaces ----
        //
        // A delivered pick leaves its emoji; a failed one puts back what
        // the clipboard held before it, when that was text the panel read.

        function pickWith(before) {
            return ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀", "foot", before)
        }

        T.test("a delivered pick restores nothing and the snapshot does not outlive it", function () {
            var started = pickWith({ text: "user text" })
            var served = ClipboardPaste.txnServed(started.state, started.state.seq, "😀")
            var done = ClipboardPaste.txnChordDone(served.state, served.state.seq, true)
            T.equal(done.action, "completed")
            T.equal(done.restore, undefined, "success leaves the emoji in the clipboard")
            T.deepEqual(done.state.before, { none: "unread" }, "no text kept once idle")
            // A queued pick behind a delivered one inherits the emoji.
            var a = pickWith({ text: "user text" })
            var b = ClipboardPaste.txnPick(a.state, "🔥", "foot")
            var s2 = ClipboardPaste.txnServed(b.state, b.state.seq, "😀")
            var d2 = ClipboardPaste.txnChordDone(s2.state, s2.state.seq, true)
            T.deepEqual(d2.state.before, { text: "😀" })
        })

        T.test("an exhausted verify mismatch never overwrites what the clipboard holds", function () {
            // The verify's last read was not the pick: either the snapshot
            // is still there (nothing to write) or someone else's copy is.
            function exhaust(reads) {
                var state = pickWith({ text: "user text" }).state
                var out
                for (var i = 0; i < 5; i++) {
                    out = ClipboardPaste.txnServed(state, state.seq, reads[i])
                    state = out.state
                }
                return out
            }
            var still = exhaust(["user text", "user text", "user text", "user text", "user text"])
            T.equal(still.action, "drop")
            T.deepEqual(still.restore, { none: "unchanged" })
            var copied = exhaust(["user text", "user text", "their copy", "their copy", "their copy"])
            T.deepEqual(copied.restore, { none: "foreign" }, "an interleaved copy stays")
            var back = exhaust(["their copy", "user text", "user text", "user text", "user text"])
            T.deepEqual(back.restore, { none: "unchanged" })
        })

        T.test("the verify watchdog reads the clipboard before it restores anything", function () {
            var started = pickWith({ text: "line one\nline two" })
            var timedOut = ClipboardPaste.txnVerifyTimedOut(started.state, started.state.seq)
            T.equal(timedOut.action, "drop")
            T.equal(typeof timedOut.restore.check, "number", "a check read, never a blind write")
            T.deepEqual(timedOut.state.before, { none: "unread" }, "handed out once, not kept")
            // The clipboard still serves the pick: the previous text goes back.
            T.deepEqual(ClipboardPaste.txnRestoreChecked(timedOut.state,
                timedOut.restore.check, "😀", false).restore, { text: "line one\nline two" })
            // A slow foreign owner: its copy stays.
            var slow = ClipboardPaste.txnVerifyTimedOut(started.state, started.state.seq)
            T.deepEqual(ClipboardPaste.txnRestoreChecked(slow.state, slow.restore.check,
                "copied from a slow app", false).restore, { none: "foreign" })
            // The check stalls too: nothing is written.
            var stalled = ClipboardPaste.txnVerifyTimedOut(started.state, started.state.seq)
            T.deepEqual(ClipboardPaste.txnRestoreChecked(stalled.state, stalled.restore.check,
                null, false).restore, { none: "unread" })
            // A foreign copy seen before the stall is the user's: no read needed.
            var raced = pickWith({ text: "user text" })
            var theirs = ClipboardPaste.txnServed(raced.state, raced.state.seq, "their copy")
            T.deepEqual(ClipboardPaste.txnVerifyTimedOut(theirs.state, theirs.state.seq).restore,
                { none: "foreign" })
        })

        T.test("no failure path writes the previous text without a read that serves the pick", function () {
            // Every path's restore is a check, or a refusal to write.
            function kind(restore) {
                if (restore === null) return "handover"
                if (restore.check !== undefined) return "check"
                if (restore.text !== undefined) return "WRITE"
                return "none"
            }
            var s0 = pickWith({ text: "user text" }).state
            var paths = []
            var exhausted = s0
            var out
            for (var i = 0; i < 5; i++) {
                out = ClipboardPaste.txnServed(exhausted, exhausted.seq, "their copy")
                exhausted = out.state
            }
            paths.push(kind(out.restore))
            paths.push(kind(ClipboardPaste.txnVerifyTimedOut(s0, s0.seq).restore))
            var pasting = ClipboardPaste.txnServed(s0, s0.seq, "😀").state
            paths.push(kind(ClipboardPaste.txnChordDone(pasting, pasting.seq, false).restore))
            paths.push(kind(ClipboardPaste.txnCancel(s0).restore))
            paths.push(kind(ClipboardPaste.txnCancel(pasting).restore))
            T.equal(paths.indexOf("WRITE"), -1, JSON.stringify(paths))
        })

        T.test("a refused chord reads the clipboard first and restores only the pick", function () {
            function refused() {
                var started = pickWith({ text: "user text" })
                var served = ClipboardPaste.txnServed(started.state, started.state.seq, "😀")
                return ClipboardPaste.txnChordDone(served.state, served.state.seq, false)
            }
            var r = refused()
            T.equal(r.action, "cancelled")
            T.equal(typeof r.restore.check, "number", "a check read comes first")
            var ours = ClipboardPaste.txnRestoreChecked(r.state, r.restore.check, "😀", false)
            T.deepEqual(ours.restore, { text: "user text" })
            T.equal(ours.state.restoreCheck, null, "the snapshot is gone after the check")
            r = refused()
            T.deepEqual(ClipboardPaste.txnRestoreChecked(r.state, r.restore.check,
                "their copy", false).restore, { none: "foreign" }, "an interleaved copy stays")
            r = refused()
            T.deepEqual(ClipboardPaste.txnRestoreChecked(r.state, r.restore.check,
                "", true).restore, { none: "foreign" }, "a secret that arrived stays")
            r = refused()
            T.deepEqual(ClipboardPaste.txnRestoreChecked(r.state, r.restore.check,
                null, false).restore, { none: "unread" }, "an unanswered check writes nothing")
            // A new pick abandons the check: its late answer is stale.
            r = refused()
            var next = ClipboardPaste.txnPick(r.state, "🔥", "foot", { text: "x" })
            T.equal(ClipboardPaste.txnRestoreChecked(next.state, r.restore.check,
                "😀", false).action, "stale")
        })

        T.test("a cancellation follows the same rule as the phase it interrupts", function () {
            var publishing = pickWith({ text: "user text" })
            var queued = ClipboardPaste.txnPick(publishing.state, "🔥", "foot")
            var early = ClipboardPaste.txnCancel(queued.state)
            T.equal(typeof early.restore.check, "number")
            T.deepEqual(ClipboardPaste.txnRestoreChecked(early.state, early.restore.check,
                "😀", false).restore, { text: "user text" })
            var raced = ClipboardPaste.txnServed(publishing.state, publishing.state.seq, "their copy")
            T.deepEqual(ClipboardPaste.txnCancel(raced.state).restore, { none: "foreign" })
            var pasting = ClipboardPaste.txnServed(publishing.state, publishing.state.seq, "😀")
            var cancelled = ClipboardPaste.txnCancel(pasting.state)
            T.equal(cancelled.action, "dropped")
            T.equal(typeof cancelled.restore.check, "number")
            T.deepEqual(ClipboardPaste.txnRestoreChecked(cancelled.state,
                cancelled.restore.check, "their copy", false).restore, { none: "foreign" })
        })

        T.test("with no snapshot the clipboard stays, and says why", function () {
            var reasons = [{ none: "empty" }, { none: "not text" }, { none: "too large" },
                { none: "stale" }, undefined, null, { text: "" }]
            var expected = ["empty", "not text", "too large", "stale", "unread", "unread",
                "unread"]
            for (var i = 0; i < reasons.length; i++) {
                var started = pickWith(reasons[i])
                var out = ClipboardPaste.txnVerifyTimedOut(started.state, started.state.seq)
                T.deepEqual(out.restore, { none: expected[i] })
            }
        })

        T.test("a failure with a queued pick behind it leaves the clipboard to that pick", function () {
            var started = pickWith({ text: "user text" })
            var queued = ClipboardPaste.txnPick(started.state, "🔥", "foot", { text: "ignored" })
            var dropped = ClipboardPaste.txnVerifyTimedOut(queued.state, queued.state.seq)
            T.equal(dropped.restore, null)
            var next = ClipboardPaste.txnNext(dropped.state)
            T.equal(next.action, "publish")
            // The queued pick's own snapshot is the burst's, not one taken
            // behind a pick that owned the clipboard.
            T.deepEqual(next.state.before, { text: "user text" })
            var failed = ClipboardPaste.txnVerifyTimedOut(next.state, next.state.seq)
            T.deepEqual(ClipboardPaste.txnRestoreChecked(failed.state, failed.restore.check,
                "🔥", false).restore, { text: "user text" })
            // After a delivered first pick the second's before is the emoji.
            var a = pickWith({ text: "user text" })
            var b = ClipboardPaste.txnPick(a.state, "🔥", "foot")
            var served = ClipboardPaste.txnServed(b.state, b.state.seq, "😀")
            var done = ClipboardPaste.txnChordDone(served.state, served.state.seq, true)
            var second = ClipboardPaste.txnNext(done.state)
            var lost = ClipboardPaste.txnVerifyTimedOut(second.state, second.state.seq)
            T.deepEqual(ClipboardPaste.txnRestoreChecked(lost.state, lost.restore.check,
                "🔥", false).restore, { text: "😀" })
        })

        T.test("every payload read lists the types before and after reading", function () {
            T.equal(ClipboardPaste.READ_SECRET_EXIT, 3)
            secretChecksAround(ClipboardPaste.READ_SCRIPT, "wl-paste --no-newline")
        })

        T.test("a clipboard whose types cannot be listed gives no caller anything", function () {
            // wl-paste exits 1 both for an empty clipboard and for a failed
            // listing: either way nothing was read, and nothing is claimed.
            var code = ClipboardPaste.READ_UNLISTED_EXIT
            T.equal(code, 4)
            T.deepEqual(ClipboardPaste.snapshotFromRead(code, ""), { none: "unread" })
            T.equal(ClipboardPaste.localReadText(code, ""), null)
            var size = counted("", code)
            T.equal(ClipboardPaste.chipShown(size), "empty", "no size, no chip")
            T.equal(size.kind, "text", "and not called secret either")
            var peek = ClipboardPaste.chipPeekStart(counted("7 7"))
            var seen = ClipboardPaste.chipPeekRead(peek.state, peek.seq, code, "").state
            T.equal(seen.peek, "")
            T.equal(ClipboardPaste.chipShown(seen), "text")
            // The host hands a failed restore check over as null.
            var pick = pickWith({ text: "user text" }).state
            var owed = ClipboardPaste.txnVerifyTimedOut(pick, pick.seq)
            T.deepEqual(ClipboardPaste.txnRestoreChecked(owed.state, owed.restore.check,
                null, false).restore, { none: "unread" }, "nothing is written")
            // A NUL byte in the capped stream exits READ_NUL_EXIT unprinted.
            T.equal(ClipboardPaste.READ_NUL_EXIT, 5)
            T.deepEqual(ClipboardPaste.snapshotFromRead(ClipboardPaste.READ_NUL_EXIT, ""),
                { none: "not text" })
            T.equal(ClipboardPaste.localReadText(ClipboardPaste.READ_NUL_EXIT, ""), null)
        })

        T.test("a snapshot fits up to 64 KiB inclusive, and the reader can tell", function () {
            var fits = new Array(65536 + 1).join("a")
            T.equal(ClipboardPaste.snapshotFromRead(0, fits).text === fits, true, "65536 bytes fit")
            T.deepEqual(ClipboardPaste.snapshotFromRead(0, fits + "a"), { none: "too large" })
            // Bytes, not characters: 21845 * 3 + 1 is the cap exactly.
            var wide = new Array(21845 + 1).join("€") + "a"
            T.equal(ClipboardPaste.snapshotFromRead(0, wide).text === wide, true, "counted in bytes")
            T.deepEqual(ClipboardPaste.snapshotFromRead(0, wide + "a"), { none: "too large" })
            // One byte past the cap, or a cut read would look like one that fits.
            var scripts = [ClipboardPaste.READ_SCRIPT, ClipboardPaste.COUNT_SCRIPT]
            for (var i = 0; i < scripts.length; i++)
                T.deepEqual(scripts[i].match(/head -c \d+/g), ["head -c 65537"])
        })

        T.test("the pick's snapshot is one read at the pick, and only of plain text", function () {
            T.equal(ClipboardPaste.snapshotPlan("text", false), "read")
            T.deepEqual(ClipboardPaste.snapshotPlan("text", true), { none: "stale" },
                "a listing in flight")
            T.deepEqual(ClipboardPaste.snapshotPlan("empty", false), { none: "empty" })
            T.deepEqual(ClipboardPaste.snapshotPlan("other", false), { none: "not text" })
            T.deepEqual(ClipboardPaste.snapshotPlan("hidden", false), { none: "secret" },
                "secret content is never read, so never republished")
            T.deepEqual(ClipboardPaste.snapshotFromRead(0, "hi"), { text: "hi" })
            T.deepEqual(ClipboardPaste.snapshotFromRead(3, ""), { none: "secret" })
            T.deepEqual(ClipboardPaste.snapshotFromRead(1, "x"), { none: "unread" })
            T.deepEqual(ClipboardPaste.snapshotFromRead(0, null), { none: "unread" })
            T.deepEqual(ClipboardPaste.snapshotFromRead(0, ""), { none: "empty" })
            T.deepEqual(ClipboardPaste.snapshotFromRead(0, "a\u0000b"), { none: "not text" })
            T.equal(ClipboardPaste.utf8Length("😀€a"), 8)
        })

        T.test("a pick reads its snapshot before it publishes, and queues picks meanwhile", function () {
            var picked = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀", "foot", "read")
            T.equal(picked.action, "snapshot")
            T.equal(picked.state.phase, "snapshotting")
            var queued = ClipboardPaste.txnPick(picked.state, "🔥", "foot", "read")
            T.equal(queued.action, "queued")
            var stale = ClipboardPaste.txnSnapshotted(queued.state, queued.state.seq - 1,
                { text: "late" })
            T.equal(stale.action, "stale")
            var read = ClipboardPaste.txnSnapshotted(queued.state, queued.state.seq,
                { text: "user text" })
            T.equal(read.action, "publish")
            T.equal(read.emoji, "😀")
            T.deepEqual(read.state.before, { text: "user text" })
            // A read that ran out of time: the pick goes on without one.
            var slow = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀", "foot", "read")
            var noSnap = ClipboardPaste.txnSnapshotted(slow.state, slow.state.seq,
                { none: "unread" })
            T.equal(noSnap.action, "publish")
            var lost = ClipboardPaste.txnVerifyTimedOut(noSnap.state, noSnap.state.seq)
            T.deepEqual(lost.restore, { none: "unread" })
            // A secret clipboard gives no snapshot: a failed pick leaves it be.
            var secret = ClipboardPaste.txnPick(ClipboardPaste.txnInitial(), "😀", "foot",
                ClipboardPaste.snapshotPlan("hidden", false))
            T.equal(secret.action, "publish")
            T.deepEqual(ClipboardPaste.txnVerifyTimedOut(secret.state, secret.state.seq).restore,
                { none: "secret" })
        })

        // ---- the paste chip: kind and size at rest, text only to peek ----

        function counted(output, exitCode) {
            var t = ClipboardPaste.chipTypes(ClipboardPaste.chipInitial(), "text")
            return ClipboardPaste.chipCounted(t.state, t.seq,
                exitCode === undefined ? 0 : exitCode, output).state
        }

        function carriesText(state, text) {
            return JSON.stringify(state).indexOf(text) >= 0
        }

        T.test("at rest the chip carries no text, only the kind and the size", function () {
            var t = ClipboardPaste.chipTypes(ClipboardPaste.chipInitial(), "text")
            T.equal(t.action, "count", "the size is asked for, the text is not")
            var rest = counted("24 24")
            T.equal(ClipboardPaste.chipShown(rest), "text")
            T.equal(rest.peek, "")
            T.deepEqual(ClipboardPaste.chipLabel(rest), { id: "paste.textCount", args: ["24"] })
            // Whatever the machine is told at rest, no text is in its state.
            T.equal(carriesText(rest, "hunter2"), false)
        })

        T.test("the count label for zero, one, many and the capped case", function () {
            T.equal(ClipboardPaste.chipShown(counted("0 0")), "empty", "nothing to show")
            T.deepEqual(ClipboardPaste.chipLabel(counted("0 0")), null)
            T.deepEqual(ClipboardPaste.chipLabel(counted("1 4")), { id: "paste.textOne", args: [] })
            T.deepEqual(ClipboardPaste.chipLabel(counted("1500 1600")),
                { id: "paste.textCount", args: ["1500"] })
            var capped = counted("65000 65537")
            T.equal(capped.capped, true)
            T.deepEqual(ClipboardPaste.chipLabel(capped),
                { id: "paste.textAtLeast", args: ["64999"] })
            T.deepEqual(ClipboardPaste.chipLabel(counted("65536 65536")),
                { id: "paste.textCount", args: ["65536"] }, "exactly at the cap is not capped")
            T.deepEqual(ClipboardPaste.chipLabel(counted("garbage")), null)
        })

        T.test("hover yields a read; leave, close and a change drop the text", function () {
            var peek = ClipboardPaste.chipPeekStart(counted("7 7"))
            T.equal(peek.action, "read")
            var shown = ClipboardPaste.chipPeekRead(peek.state, peek.seq, 0, "hunter2")
            T.equal(shown.state.peek, "hunter2")
            var left = ClipboardPaste.chipPeekEnd(shown.state).state
            T.equal(left.peek, "")
            T.equal(carriesText(left, "hunter2"), false, "leave drops it")
            // A read that lands after the pointer left is stale.
            T.equal(ClipboardPaste.chipPeekRead(left, peek.seq, 0, "hunter2").state.peek, "")
            var changed = ClipboardPaste.chipTypes(shown.state, "text").state
            T.equal(carriesText(changed, "hunter2"), false, "a change drops it")
            T.equal(changed.peeking, false)
            // The panel closing ends the peek the same way.
            T.equal(carriesText(ClipboardPaste.chipPeekEnd(shown.state).state, "hunter2"), false)
        })

        T.test("hidden content never yields a read, hover or not", function () {
            var hidden = ClipboardPaste.chipTypes(ClipboardPaste.chipInitial(), "hidden")
            T.equal(hidden.action, "none", "not even a count")
            T.equal(ClipboardPaste.chipShown(hidden.state), "hidden")
            T.deepEqual(ClipboardPaste.chipLabel(hidden.state), { id: "paste.hidden", args: [] })
            T.equal(ClipboardPaste.chipPeekStart(hidden.state).action, "none")
            // Marked secret between the listing and a read: hidden, text gone.
            var t = ClipboardPaste.chipTypes(ClipboardPaste.chipInitial(), "text")
            var late = ClipboardPaste.chipCounted(t.state, t.seq, 3, "")
            T.equal(ClipboardPaste.chipShown(late.state), "hidden")
            var peek = ClipboardPaste.chipPeekStart(counted("7 7"))
            var turned = ClipboardPaste.chipPeekRead(peek.state, peek.seq, 3, "")
            T.equal(ClipboardPaste.chipShown(turned.state), "hidden")
            T.equal(turned.state.peek, "")
            // Other content: the glyph, no read either.
            var other = ClipboardPaste.chipTypes(ClipboardPaste.chipInitial(), "other")
            T.equal(other.action, "none")
            T.equal(ClipboardPaste.chipPeekStart(other.state).action, "none")
        })

        T.test("the count read never carries the payload", function () {
            var script = ClipboardPaste.COUNT_SCRIPT
            T.equal(script.indexOf("wc -mc") >= 0, true)
            secretChecksAround(script, "wl-paste --no-newline")
        })

        T.test("clipboardKind classifies empty, text, image/other, and password-manager secret", function () {
            T.equal(ClipboardPaste.clipboardKind("", 1), "empty")
            T.equal(ClipboardPaste.clipboardKind("Nothing is copied\n", 1), "empty")
            T.equal(ClipboardPaste.clipboardKind("text/plain\ntext/html\n", 0), "text")
            T.equal(ClipboardPaste.clipboardKind("UTF8_STRING\n", 0), "text")
            T.equal(ClipboardPaste.clipboardKind("text/uri-list\n", 0), "text")
            T.equal(ClipboardPaste.clipboardKind("image/png\nimage/jpeg\n", 0), "other")
            T.equal(ClipboardPaste.clipboardKind("text/plain\nimage/png\n", 0), "other")
            T.equal(ClipboardPaste.clipboardKind("text/plain\nx-kde-passwordManagerHint\n", 0), "hidden")
            T.equal(ClipboardPaste.clipboardKind("X-KDE-PASSWORDMANAGERHINT\nUTF8_STRING\n", 0), "hidden")
            T.equal(ClipboardPaste.clipboardKind("image/png\nx-kde-passwordManagerHint\n", 0), "hidden")
            T.equal(ClipboardPaste.clipboardKind("text/plain\nx-kde-something-else\n", 0), "text")
        })

        T.test("cross-lane arbitration: paste chip vs emoji pick mutual exclusion", function () {
            var idleTxn = ClipboardPaste.txnInitial()
            var busyTxn = ClipboardPaste.txnPick(idleTxn, "😀", "kitty").state
            T.deepEqual(
                ClipboardPaste.pasteChipDecision(false, idleTxn, "text", "external-client"),
                { action: "noop" }
            )
            T.deepEqual(
                ClipboardPaste.pasteChipDecision(true, busyTxn, "text", "external-client"),
                { action: "refuse", hint: "hint.pasteBusy" }
            )
            T.deepEqual(
                ClipboardPaste.pasteChipDecision(true, idleTxn, "text", "colour:popover:textColor"),
                { action: "localRead", target: "colour:popover:textColor", refresh: true }
            )
            T.deepEqual(
                ClipboardPaste.pasteChipDecision(true, idleTxn, "hidden", "emoji-search"),
                { action: "refuse", hint: "hint.pasteTextOnly", refresh: true }
            )
            T.deepEqual(
                ClipboardPaste.pasteChipDecision(true, idleTxn, "hidden", "external-client"),
                { action: "externalChord" }
            )

            // Emoji pick blocked while paste-chip chord owns the lane, but NOT
            // while an emoji transaction's own chord is running (queued picks).
            T.equal(ClipboardPaste.emojiPickBlockedByPaste(true, { phase: "paced" }, idleTxn), true)
            T.equal(ClipboardPaste.emojiPickBlockedByPaste(false, { phase: "awaiting" }, idleTxn), true)
            T.equal(ClipboardPaste.emojiPickBlockedByPaste(false, { phase: "idle" }, idleTxn), false)
            T.equal(ClipboardPaste.emojiPickBlockedByPaste(true, { phase: "paced" }, busyTxn), false)
        })

        T.test("preview refresh coordinator coalesces busy probes and clears stale answers", function () {
            var r = ClipboardPaste.refreshInitial()
            var chip = ClipboardPaste.chipInitial()

            var req1 = ClipboardPaste.refreshRequest(r, false)
            T.equal(req1.action, "readTypes")
            T.equal(req1.seq, 1)

            // Busy probe retires and queues a re-drive.
            var req2 = ClipboardPaste.refreshRequest(req1.state, true)
            T.equal(req2.action, "retireTypes")
            T.equal(req2.state.queued, true)
            var redrive = ClipboardPaste.refreshRetired(req2.state, false)
            T.equal(redrive.action, "readTypes")
            T.equal(redrive.seq, 2)
            T.equal(redrive.state.queued, false)

            // Stale seq answer is ignored.
            var stale = ClipboardPaste.refreshTypesResult(
                redrive.state, chip, 1, "text/plain\n", 0, false)
            T.equal(stale.action, "stale")

            // Current text answer triggers count read (or retires busy count probe).
            var ok = ClipboardPaste.refreshTypesResult(
                redrive.state, chip, 2, "text/plain\n", 0, false)
            T.equal(ok.action, "readCount")
            T.equal(ok.clearGoneTimer, true)

            var busyCount = ClipboardPaste.refreshTypesResult(
                redrive.state, chip, 2, "text/plain\n", 0, true)
            T.equal(busyCount.action, "retireCount")
            T.equal(busyCount.state.queued, true)

            // Mark gone advances seq so in-flight preview cannot resurrect the chip.
            var gone = ClipboardPaste.refreshMarkGone(ok.state, ok.chip)
            T.equal(gone.state.gone, true)
            T.equal(gone.state.seq, 3)
            T.equal(gone.chip.kind, "empty")
            T.equal(ClipboardPaste.refreshClearGone(gone.state).gone, false)
        })

        Qt.exit(T.report("clipboard-paste"))
    }
}
