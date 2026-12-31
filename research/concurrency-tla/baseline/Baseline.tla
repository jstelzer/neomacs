------------------------------ MODULE Baseline ------------------------------
(***************************************************************************)
(* The serialized reference: one Lisp execution at a time, as GNU Emacs    *)
(* 31.1 runs it.  Other Lisp gets in only where the running code waits or  *)
(* yields.  Every rule here is tied to an observation in                   *)
(* ../oracle/reentry.gnu.out; the probe name is given beside it.           *)
(*                                                                         *)
(* This models contracts, not the evaluator.  A program is a short list of *)
(* operations on one dynamic variable, a current buffer, buffer text and   *)
(* mutable objects (a cons cell whose car is set and read).  Buffer text is *)
(* a sequence of tokens with a point.                                      *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
    Threads,        \* Lisp threads, the main one included
    MainThread,
    Timers,         \* timer callbacks
    Buffers,
    InitBuffer,
    GlobalInit,     \* the variable's global value at the start
    Objects,        \* mutable Lisp objects every activation can reach
    ObjInit,        \* what each holds at the start
    External,       \* timers that come due on their own: a subset of Timers
    BeforeHook,     \* Seq(Op): what before-change-functions do
    AfterHook,      \* Seq(Op): what after-change-functions do
    Fallible,       \* timers whose activation may be cut short from outside
    Recurring,      \* external timers that can come due again and again
    Trace,          \* FALSE: keep no log, for scenarios that never end
    ThreadProg,     \* [Threads -> Seq(Op)]
    TimerProg,      \* [Timers -> Seq(Op)]
    \* Negative controls.  All FALSE is the reference.
    Preempt,        \* a timer may fire between any two operations
    ShareBindings,  \* a read may see another thread's let-binding
    LeakSetBuffer,  \* a timer's set-buffer outlives the timer
    CopyObjects,    \* a new thread gets copies of the objects, not the objects
    KeepBindingsOnError  \* a handler runs with the failed form's bindings

None == "none"
NoHook == <<>>

Op(o, a) == [op |-> o, arg |-> a]

VARIABLES
    stack,      \* [Threads -> Seq(Frame)]: a thread's Lisp activations
    running,    \* the thread holding the global lock, or None
    started, done,
    armed,      \* timers due and not yet run
    arrived,    \* external timers that have come due
    heap,       \* [Threads -> [Objects -> value]]; one row is in use unless
                \* CopyObjects
    binds,      \* [Threads -> Seq([val, owner])]: let-bindings of the variable
    global,
    curbuf,     \* [Threads -> Buffers]
    text,       \* [Buffers -> Seq(token)]
    point,      \* [Buffers -> Nat]: how many tokens lie before point
    log,        \* what a user or package could observe, in order
    open,       \* the activation in the middle of a run with no wait in it
    preempted,  \* history: some step ran inside another activation's run
    bufLeak     \* history: a timer left a different current buffer behind

vars == <<stack, running, started, done, armed, arrived, heap, binds, global,
          curbuf, text, point, log, open, preempted, bufLeak>>

\* ph is where an edit stands: 0 not begun, 1 before-change hooks run,
\* 2 text changed.  bindBase is how many bindings the thread had when the
\* activation began; leaving it by an error unwinds to there.
Frame(kind, id, prog, buf, bb) ==
    [kind |-> kind, id |-> id, prog |-> prog, pc |-> 1, savedBuf |-> buf,
     ph |-> 0, bindBase |-> bb, handlers |-> <<>>]

\* Trace off: nothing is logged, so a scenario that loops stays finite.
Tr(l) == IF Trace THEN l ELSE <<>>

InsertAt(seq, n, x) == SubSeq(seq, 1, n) \o <<x>> \o SubSeq(seq, n + 1, Len(seq))

Depth(th)  == Len(stack[th])
Top(th)    == stack[th][Depth(th)]
AtEnd(th)  == Top(th).pc > Len(Top(th).prog)
CurOp(th)  == Top(th).prog[Top(th).pc]
Blocking   == {"wait", "yield", "join"}
\* "edit" inserts at point and leaves point after it.  "append" inserts at
\* the end and leaves point where it was, as code under save-excursion
\* does.  "erase" empties the buffer.
EditOps    == {"edit", "append", "erase"}
Stepwise   == Blocking \cup EditOps       \* not done by Exec
Live(th)   == th \in started \ done
Holds(th)  == running = th /\ Depth(th) > 0

Entry(th, kind, val, aux) ==
    [actor |-> Top(th).id, thread |-> th, kind |-> kind, val |-> val, aux |-> aux]

\* thread-let-binding-is-thread-local, thread-does-not-inherit-dynamic-binding:
\* a thread reads its own innermost binding, else the global value.
Lookup(th) ==
    LET holders == {t \in Threads : binds[t] # <<>>}
        own     == IF binds[th] # <<>>
                   THEN binds[th][Len(binds[th])]
                   ELSE [val |-> global, owner |-> "global"]
    IN  IF ShareBindings /\ binds[th] = <<>> /\ holders # {}
        THEN LET t == CHOOSE t \in holders : TRUE IN binds[t][Len(binds[t])]
        ELSE own

\* thread-shares-object-identity, thread-mutation-visible-after-yield,
\* timer-mutates-shared-object: there is one object, whoever holds it.
Space(th) == IF CopyObjects THEN th ELSE MainThread

Advanced(th) == [stack EXCEPT ![th][Depth(th)].pc = @ + 1]

\* Does the operation f is at raise an error?  "sigset" is an error raised
\* only once the variable has been set: code that fails on some calls and
\* not on others.
Raises(f) ==
    \/ f.prog[f.pc].op = "signal"
    \/ f.prog[f.pc].op = "sigset" /\ global # GlobalInit

\* After this step, is the activation still in a run with no wait in it?
\* A hook that has finished leaves the edit it belongs to unfinished.
OpenAfter(th) ==
    LET f == Top(th)
        n == IF f.prog[f.pc].op = "loop" THEN f.prog[f.pc].arg ELSE f.pc + 1
    IN
    IF Raises(f)
    THEN LET g == IF f.kind = "hook" THEN stack[th][Depth(th) - 1] ELSE f IN
         IF g.handlers = <<>> THEN None
         ELSE IF g.prog[g.handlers[Len(g.handlers)].pc].op \in Blocking THEN None
         ELSE g.id
    ELSE IF n > Len(f.prog) THEN (IF f.kind = "hook" THEN f.id ELSE None)
    ELSE IF f.prog[n].op \in Blocking THEN None
    ELSE f.id

\* The stack of th with its top activation left by a non-local exit.
Unwound(th, d) ==
    LET f == stack[th][d] IN
    SubSeq(stack[th], 1, d - 1)
        \o <<[f EXCEPT !.pc = Len(f.prog) + 1, !.ph = 0, !.handlers = <<>>]>>

\* The same, where the activation has a handler: it goes on from there.
Handled(th, d) ==
    LET f == stack[th][d]
        h == f.handlers[Len(f.handlers)]
    IN
    SubSeq(stack[th], 1, d - 1)
        \o <<[f EXCEPT !.pc = h.pc, !.ph = 0,
                       !.handlers = SubSeq(@, 1, Len(@) - 1)]>>

Init ==
    /\ stack = [t \in Threads |->
                  IF t = MainThread
                  THEN <<Frame("thread", t, ThreadProg[t], InitBuffer, 0)>>
                  ELSE <<>>]
    /\ running = MainThread
    /\ started = {MainThread}
    /\ done = {}
    /\ armed = {}
    /\ arrived = {}
    /\ heap = [t \in Threads |-> [o \in Objects |-> ObjInit]]
    /\ binds = [t \in Threads |-> <<>>]
    /\ global = GlobalInit
    /\ curbuf = [t \in Threads |-> InitBuffer]
    /\ text = [b \in Buffers |-> <<>>]
    /\ point = [b \in Buffers |-> 0]
    /\ log = <<>>
    /\ open = None
    /\ preempted = FALSE
    /\ bufLeak = FALSE

(***************************************************************************)
(* An ordinary operation.  It runs with the lock held and does not give it *)
(* up: timer-not-in-computation, thread-does-not-run-until-yield.          *)
(***************************************************************************)
Exec(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CurOp(th).op \notin Stepwise
    /\ preempted' = (preempted \/ open \notin {None, Top(th).id})
    /\ open' = OpenAfter(th)
    /\ LET o == CurOp(th).op
           a == CurOp(th).arg
       IN
       \/ /\ o = "bind"
          /\ binds' = [binds EXCEPT ![th] = Append(@, [val |-> a, owner |-> th])]
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<global, curbuf, text, point, log, started, armed, heap>>
       \/ /\ o = "unbind"
          /\ binds' = [binds EXCEPT ![th] = SubSeq(@, 1, Len(@) - 1)]
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<global, curbuf, text, point, log, started, armed, heap>>
       \* timer-setq-inside-binding-is-undone-at-exit: setq writes the
       \* innermost binding of the thread it runs on, else the global value.
       \/ /\ o = "set"
          /\ IF binds[th] # <<>>
             THEN /\ binds' = [binds EXCEPT ![th][Len(binds[th])].val = a]
                  /\ global' = global
                  /\ log' = Tr(Append(log, Entry(th, "set", a, "binding")))
             ELSE /\ global' = a
                  /\ binds' = binds
                  /\ log' = Tr(Append(log, Entry(th, "set", a, "global")))
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<curbuf, text, point, started, armed, heap>>
       \/ /\ o = "read"
          /\ log' = Tr(Append(log, Entry(th, "read", Lookup(th).val, Lookup(th).owner)))
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, curbuf, text, point, started, armed, heap>>
       \/ /\ o = "setbuf"
          /\ curbuf' = [curbuf EXCEPT ![th] = a]
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, text, point, log, started, armed, heap>>
       \* thread-current-buffer-is-thread-local: a new thread starts in its
       \* creator's current buffer, with no bindings.
       \/ /\ o = "spawn"
          /\ a \notin started
          /\ started' = started \cup {a}
          /\ stack' = [Advanced(th) EXCEPT
                         ![a] = <<Frame("thread", a, ThreadProg[a], curbuf[th], 0)>>]
          /\ curbuf' = [curbuf EXCEPT ![a] = curbuf[th]]
          /\ heap' = [heap EXCEPT ![a] = heap[Space(th)]]
          /\ UNCHANGED <<binds, global, text, point, log, armed>>
       \/ /\ o = "arm"
          /\ armed' = armed \cup {a}
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, curbuf, text, point, log, started, heap>>
       \/ /\ o = "oset"
          /\ heap' = [heap EXCEPT ![Space(th)][a.obj] = a.val]
          /\ log' = Tr(Append(log, Entry(th, "oset", a.val, a.obj)))
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, curbuf, text, point, started, armed>>
       \/ /\ o = "oread"
          /\ log' = Tr(Append(log, Entry(th, "oread", heap[Space(th)][a], a)))
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, curbuf, text, point, started, armed, heap>>
       \* Lisp with no effect this model tracks.
       \/ /\ o = "nop" \/ (o = "sigset" /\ ~Raises(Top(th)))
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, curbuf, text, point, log, started, armed, heap>>
       \* The command loop: go round again.
       \/ /\ o = "loop"
          /\ stack' = [stack EXCEPT ![th][Depth(th)].pc = a]
          /\ UNCHANGED <<binds, global, curbuf, text, point, log, started, armed, heap>>
       \* condition-case: from here an error goes to the operation at a.
       \/ /\ o = "try"
          /\ stack' = [stack EXCEPT ![th][Depth(th)] =
                         [@ EXCEPT !.pc = @ + 1,
                                   !.handlers = Append(@, [pc |-> a,
                                                           binds |-> Len(binds[th])])]]
          /\ UNCHANGED <<binds, global, curbuf, text, point, log, started, armed, heap>>
       \/ /\ o = "endtry"
          /\ stack' = [stack EXCEPT ![th][Depth(th)] =
                         [@ EXCEPT !.pc = @ + 1,
                                   !.handlers = SubSeq(@, 1, Len(@) - 1)]]
          /\ UNCHANGED <<binds, global, curbuf, text, point, log, started, armed, heap>>
       \* An error.  With no handler it ends the activation it is raised in.  Raised in a
       \* change hook it ends the code that made the edit, and
       \* before-change-error-prevents-edit, after-change-error-leaves-edit:
       \* the text has changed or not according to which hook it was.
       \* timer-error-is-contained: the code waiting on a timer goes on.
       \/ /\ Raises(Top(th))
          /\ LET d == IF Top(th).kind = "hook" THEN Depth(th) - 1 ELSE Depth(th)
                 f == stack[th][d]
             IN
             /\ IF f.handlers = <<>>
                THEN /\ stack' = [stack EXCEPT ![th] = Unwound(th, d)]
                     /\ binds' = [binds EXCEPT ![th] = SubSeq(@, 1, f.bindBase)]
                \* condition-case-unwinds-inner-binding
                ELSE /\ stack' = [stack EXCEPT ![th] = Handled(th, d)]
                     /\ binds' = IF KeepBindingsOnError THEN binds
                                 ELSE [binds EXCEPT ![th] =
                                         SubSeq(@, 1, f.handlers[Len(f.handlers)].binds)]
             /\ log' = Tr(Append(log,
                   Entry(th, IF Top(th).kind # "hook" THEN "error"
                             ELSE IF f.ph = 2 THEN "hook-error"
                             ELSE "before-error", None, None)))
          /\ UNCHANGED <<global, curbuf, text, point, started, armed, heap>>
    /\ UNCHANGED <<running, done, bufLeak, arrived>>

(***************************************************************************)
(* An edit, in the three steps a package can tell apart.                   *)
(* after-change-runs-inside-insert, after-change-hook-wait-runs-timer,     *)
(* before-change-hook-wait-timer-edit: each hook is an activation on the   *)
(* editing code's stack, and a wait in it is a wait like any other.        *)
(***************************************************************************)
Editing(th, ph) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ Top(th).kind # "hook"
    /\ CurOp(th).op \in EditOps
    /\ Top(th).ph = ph

PushHook(th, ph, prog) ==
    [stack EXCEPT ![th] =
        SubSeq(@, 1, Len(@) - 1)
            \o <<[Top(th) EXCEPT !.ph = ph],
                 Frame("hook", Top(th).id, prog, curbuf[th], Len(binds[th]))>>]

\* A hook that starts by waiting puts the editing code in a wait.
OpenInto(prog, id) ==
    IF prog # <<>> /\ prog[1].op \in Blocking THEN None ELSE id

EditBegin(th) ==
    /\ Editing(th, 0)
    /\ stack' = PushHook(th, 1, BeforeHook)
    /\ open' = OpenInto(BeforeHook, open)
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, text, point, log, preempted, bufLeak>>

\* The text changes: from here every reader sees the edit.
EditPublish(th) ==
    /\ Editing(th, 1)
    /\ LET o == CurOp(th).op
           a == CurOp(th).arg
           b == curbuf[th]
       IN
       /\ text' = [text EXCEPT ![b] =
                     IF o = "edit" THEN InsertAt(@, point[b], a)
                     ELSE IF o = "append" THEN Append(@, a)
                     ELSE <<>>]
       /\ point' = [point EXCEPT ![b] =
                      IF o = "edit" THEN @ + 1 ELSE IF o = "append" THEN @ ELSE 0]
       /\ log' = Tr(Append(log, Entry(th, IF o = "erase" THEN "erase" ELSE "edit",
                                      a, b)))
    /\ preempted' = (preempted \/ open \notin {None, Top(th).id})
    /\ open' = OpenInto(AfterHook, Top(th).id)
    /\ stack' = PushHook(th, 2, AfterHook)
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, bufLeak>>

\* The after-change hooks have returned: the edit is complete.
EditEnd(th) ==
    /\ Editing(th, 2)
    /\ log' = Tr(Append(log, Entry(th, "hook", CurOp(th).arg, curbuf[th])))
    /\ open' = OpenAfter(th)
    /\ stack' = [stack EXCEPT ![th][Depth(th)] =
                   [@ EXCEPT !.pc = @ + 1, !.ph = 0]]
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, text, point, preempted, bufLeak>>

PopHook(th) ==
    /\ Holds(th) /\ AtEnd(th)
    /\ Top(th).kind = "hook"
    /\ stack' = [stack EXCEPT ![th] = SubSeq(@, 1, Len(@) - 1)]
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, text, point, log, open, preempted, bufLeak>>

\* A fallible timer's activation ends early, for a reason outside the
\* model, before it has changed any text.  Nothing is logged.
Abandon(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ Top(th).kind = "timer" /\ Top(th).id \in Fallible
    /\ Top(th).ph # 2
    /\ stack' = [stack EXCEPT ![th] = Unwound(th, Depth(th))]
    /\ binds' = [binds EXCEPT ![th] = SubSeq(@, 1, Top(th).bindBase)]
    /\ open' = None
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, global,
                   curbuf, text, point, log, preempted, bufLeak>>

(***************************************************************************)
(* Waits.  timer-in-sit-for, timer-in-sleep-for,                           *)
(* timer-in-accept-process-output, timer-nested-in-timer-wait: a due timer *)
(* runs inside the wait, on the waiting thread's own stack, so it sees     *)
(* that thread's bindings and current buffer (timer-sees-dynamic-binding,  *)
(* timer-sees-current-buffer).                                             *)
(***************************************************************************)
FireTimer(th, tm) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ tm \in armed
    /\ Preempt \/ CurOp(th).op = "wait"
    /\ armed' = armed \ {tm}
    /\ stack' = [stack EXCEPT ![th] =
                   Append(@, Frame("timer", tm, TimerProg[tm], curbuf[th],
                                   Len(binds[th])))]
    /\ UNCHANGED <<running, started, done, binds, global, curbuf, text, point, log,
                   open, preempted, bufLeak, arrived, heap>>

\* timer-set-buffer-does-not-leak: the waiting code gets its buffer back.
PopTimer(th) ==
    /\ Holds(th) /\ AtEnd(th)
    /\ Top(th).kind = "timer"
    /\ LET after == IF LeakSetBuffer THEN curbuf[th] ELSE Top(th).savedBuf IN
       /\ curbuf' = [curbuf EXCEPT ![th] = after]
       /\ bufLeak' = (bufLeak \/ after # Top(th).savedBuf)
    /\ stack' = [stack EXCEPT ![th] = SubSeq(@, 1, Len(@) - 1)]
    /\ UNCHANGED <<running, started, done, armed, binds, global, text, point, log,
                   open, preempted, arrived, heap>>

\* A timer or process output the command did not arrange comes due.  That
\* is all that happens: it runs at a wait like any other.
Arrive(tm) ==
    /\ tm \in External /\ tm \notin armed
    /\ tm \in Recurring \/ tm \notin arrived
    /\ armed' = armed \cup {tm}
    /\ arrived' = IF tm \in Recurring THEN arrived ELSE arrived \cup {tm}
    /\ UNCHANGED <<stack, running, started, done, heap, binds, global, curbuf,
                   text, point, log, open, preempted, bufLeak>>

FinishWait(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CurOp(th).op = "wait"
    /\ stack' = Advanced(th)
    /\ UNCHANGED <<running, started, done, armed, binds, global, curbuf, text, point,
                   log, open, preempted, bufLeak, arrived, heap>>

(***************************************************************************)
(* Threads.  The lock changes hands only at a yield, a wait or a join      *)
(* (thread-runs-in-sit-for, thread-interleaves-at-yield).  Who takes it    *)
(* next is not fixed: the oracle gave two different orders in twelve runs. *)
(***************************************************************************)
Yield(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CurOp(th).op = "yield"
    /\ running' = None
    /\ stack' = Advanced(th)
    /\ UNCHANGED <<started, done, armed, binds, global, curbuf, text, point, log,
                   open, preempted, bufLeak, arrived, heap>>

\* Giving up the lock inside a wait or a join, without leaving it.
Release(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CurOp(th).op \in {"wait", "join"}
    /\ \E t \in Threads \ {th} : Live(t)
    /\ running' = None
    /\ UNCHANGED <<stack, started, done, armed, binds, global, curbuf, text, point,
                   log, open, preempted, bufLeak, arrived, heap>>

Acquire(th) ==
    /\ running = None
    /\ Live(th)
    /\ running' = th
    /\ UNCHANGED <<stack, started, done, armed, binds, global, curbuf, text, point,
                   log, open, preempted, bufLeak, arrived, heap>>

FinishJoin(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CurOp(th).op = "join"
    /\ CurOp(th).arg \in done
    /\ stack' = Advanced(th)
    /\ UNCHANGED <<running, started, done, armed, binds, global, curbuf, text, point,
                   log, open, preempted, bufLeak, arrived, heap>>

EndThread(th) ==
    /\ Holds(th) /\ AtEnd(th)
    /\ Top(th).kind = "thread"
    /\ done' = done \cup {th}
    /\ running' = None
    /\ stack' = [stack EXCEPT ![th] = <<>>]
    /\ UNCHANGED <<started, armed, binds, global, curbuf, text, point, log, open,
                   preempted, bufLeak, arrived, heap>>

Finished ==
    /\ started = done
    /\ UNCHANGED vars

Next ==
    \/ \E th \in Threads :
          \/ Exec(th) \/ PopTimer(th) \/ FinishWait(th) \/ Yield(th)
          \/ EditBegin(th) \/ EditPublish(th) \/ EditEnd(th) \/ PopHook(th)
          \/ Abandon(th)
          \/ Release(th) \/ Acquire(th) \/ FinishJoin(th) \/ EndThread(th)
          \/ \E tm \in Timers : FireTimer(th, tm)
    \/ \E tm \in Timers : Arrive(tm)
    \/ Finished

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
(* Properties of the reference. *)

LockDiscipline == running = None \/ Live(running)

\* No Lisp runs in the middle of another activation's wait-free run.
NoPreemptionOutsideWaits == ~preempted

TimerBufferRestored == ~bufLeak

\* A read never returns a binding made on another thread.
ThreadBindingIsolation ==
    \A i \in 1..Len(log) :
        log[i].kind = "read" => log[i].aux \in {"global", log[i].thread}

\* The main thread's first observable step precedes every other thread's.
MainRunsFirst == log # <<>> => log[1].thread = MainThread

\* The buffer holds every edit logged since it was last emptied, each
\* once, in some order.
EditsNotLost ==
    Trace =>
    \A b \in Buffers :
        LET es   == SelectSeq(log, LAMBDA e : e.kind \in {"edit", "erase"} /\ e.aux = b)
            wipe == {i \in 1..Len(es) : es[i].kind = "erase"}
            from == IF wipe = {} THEN 0
                    ELSE CHOOSE i \in wipe : \A j \in wipe : j <= i
        IN  /\ Len(text[b]) = Len(es) - from
            /\ {text[b][i] : i \in 1..Len(text[b])}
                 = {es[i].val : i \in (from + 1)..Len(es)}

\* Every edit in the log has had its after-change hooks run to the end,
\* or has them running now, or had them end in an error.
Count(kind) == Cardinality({i \in 1..Len(log) : log[i].kind = kind})
InHooks ==
    Cardinality({x \in UNION {{<<t, i>> : i \in 1..Len(stack[t])} : t \in Threads} :
                    stack[x[1]][x[2]].ph = 2})
HooksAccounted ==
    Trace =>
    Count("edit") + Count("erase") = Count("hook") + Count("hook-error") + InHooks

\* A read of an object returns the last value anyone stored in it.
ObjectReadsSeeLastWrite ==
    \A i \in 1..Len(log) :
        log[i].kind = "oread" =>
            LET prior == {j \in 1..(i - 1) :
                            log[j].kind = "oset" /\ log[j].aux = log[i].aux}
            IN  log[i].val = IF prior = {} THEN ObjInit
                             ELSE log[CHOOSE j \in prior :
                                        \A k \in prior : k <= j].val

\* A finished thread has unwound every binding it made.
BindingsUnwound == \A th \in done : binds[th] = <<>>

=============================================================================
