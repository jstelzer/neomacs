------------------------------ MODULE Baseline ------------------------------
(***************************************************************************)
(* The serialized reference: one Lisp execution at a time, as GNU Emacs    *)
(* 31.1 runs it.  Other Lisp gets in only where the running code waits or  *)
(* yields.  Every rule here is tied to an observation in                   *)
(* ../oracle/reentry.gnu.out; the probe name is given beside it.           *)
(*                                                                         *)
(* This models contracts, not the evaluator.  A program is a short list of *)
(* operations on one dynamic variable, a current buffer and buffer text.   *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
    Threads,        \* Lisp threads, the main one included
    MainThread,
    Timers,         \* timer callbacks
    Buffers,
    InitBuffer,
    GlobalInit,     \* the variable's global value at the start
    ThreadProg,     \* [Threads -> Seq(Op)]
    TimerProg,      \* [Timers -> Seq(Op)]
    \* Negative controls.  All FALSE is the reference.
    Preempt,        \* a timer may fire between any two operations
    ShareBindings,  \* a read may see another thread's let-binding
    LeakSetBuffer   \* a timer's set-buffer outlives the timer

None == "none"

Op(o, a) == [op |-> o, arg |-> a]

VARIABLES
    stack,      \* [Threads -> Seq(Frame)]: a thread's Lisp activations
    running,    \* the thread holding the global lock, or None
    started, done,
    armed,      \* timers due and not yet run
    binds,      \* [Threads -> Seq([val, owner])]: let-bindings of the variable
    global,
    curbuf,     \* [Threads -> Buffers]
    text,       \* [Buffers -> Seq(token)]
    log,        \* what a user or package could observe, in order
    open,       \* the activation in the middle of a run with no wait in it
    preempted,  \* history: some step ran inside another activation's run
    bufLeak     \* history: a timer left a different current buffer behind

vars == <<stack, running, started, done, armed, binds, global, curbuf, text,
          log, open, preempted, bufLeak>>

Frame(kind, id, prog, buf) ==
    [kind |-> kind, id |-> id, prog |-> prog, pc |-> 1, savedBuf |-> buf]

Depth(th)  == Len(stack[th])
Top(th)    == stack[th][Depth(th)]
AtEnd(th)  == Top(th).pc > Len(Top(th).prog)
CurOp(th)  == Top(th).prog[Top(th).pc]
Blocking   == {"wait", "yield", "join"}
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

Advanced(th) == [stack EXCEPT ![th][Depth(th)].pc = @ + 1]

\* After this step, is the activation still in a run with no wait in it?
OpenAfter(th) ==
    LET f == Top(th) IN
    IF f.pc + 1 > Len(f.prog) THEN None
    ELSE IF f.prog[f.pc + 1].op \in Blocking THEN None
    ELSE f.id

Init ==
    /\ stack = [t \in Threads |->
                  IF t = MainThread
                  THEN <<Frame("thread", t, ThreadProg[t], InitBuffer)>>
                  ELSE <<>>]
    /\ running = MainThread
    /\ started = {MainThread}
    /\ done = {}
    /\ armed = {}
    /\ binds = [t \in Threads |-> <<>>]
    /\ global = GlobalInit
    /\ curbuf = [t \in Threads |-> InitBuffer]
    /\ text = [b \in Buffers |-> <<>>]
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
    /\ CurOp(th).op \notin Blocking
    /\ preempted' = (preempted \/ open \notin {None, Top(th).id})
    /\ open' = OpenAfter(th)
    /\ LET o == CurOp(th).op
           a == CurOp(th).arg
       IN
       \/ /\ o = "bind"
          /\ binds' = [binds EXCEPT ![th] = Append(@, [val |-> a, owner |-> th])]
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<global, curbuf, text, log, started, armed>>
       \/ /\ o = "unbind"
          /\ binds' = [binds EXCEPT ![th] = SubSeq(@, 1, Len(@) - 1)]
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<global, curbuf, text, log, started, armed>>
       \* timer-setq-inside-binding-is-undone-at-exit: setq writes the
       \* innermost binding of the thread it runs on, else the global value.
       \/ /\ o = "set"
          /\ IF binds[th] # <<>>
             THEN /\ binds' = [binds EXCEPT ![th][Len(binds[th])].val = a]
                  /\ global' = global
                  /\ log' = Append(log, Entry(th, "set", a, "binding"))
             ELSE /\ global' = a
                  /\ binds' = binds
                  /\ log' = Append(log, Entry(th, "set", a, "global"))
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<curbuf, text, started, armed>>
       \/ /\ o = "read"
          /\ log' = Append(log, Entry(th, "read", Lookup(th).val, Lookup(th).owner))
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, curbuf, text, started, armed>>
       \* after-change-runs-inside-insert: the hook runs inside the edit.
       \/ /\ o = "edit"
          /\ text' = [text EXCEPT ![curbuf[th]] = Append(@, a)]
          /\ log' = log \o <<Entry(th, "edit", a, curbuf[th]),
                            Entry(th, "hook", a, curbuf[th])>>
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, curbuf, started, armed>>
       \/ /\ o = "setbuf"
          /\ curbuf' = [curbuf EXCEPT ![th] = a]
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, text, log, started, armed>>
       \* thread-current-buffer-is-thread-local: a new thread starts in its
       \* creator's current buffer, with no bindings.
       \/ /\ o = "spawn"
          /\ a \notin started
          /\ started' = started \cup {a}
          /\ stack' = [Advanced(th) EXCEPT
                         ![a] = <<Frame("thread", a, ThreadProg[a], curbuf[th])>>]
          /\ curbuf' = [curbuf EXCEPT ![a] = curbuf[th]]
          /\ UNCHANGED <<binds, global, text, log, armed>>
       \/ /\ o = "arm"
          /\ armed' = armed \cup {a}
          /\ stack' = Advanced(th)
          /\ UNCHANGED <<binds, global, curbuf, text, log, started>>
    /\ UNCHANGED <<running, done, bufLeak>>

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
                   Append(@, Frame("timer", tm, TimerProg[tm], curbuf[th]))]
    /\ UNCHANGED <<running, started, done, binds, global, curbuf, text, log,
                   open, preempted, bufLeak>>

\* timer-set-buffer-does-not-leak: the waiting code gets its buffer back.
PopTimer(th) ==
    /\ Holds(th) /\ AtEnd(th)
    /\ Top(th).kind = "timer"
    /\ LET after == IF LeakSetBuffer THEN curbuf[th] ELSE Top(th).savedBuf IN
       /\ curbuf' = [curbuf EXCEPT ![th] = after]
       /\ bufLeak' = (bufLeak \/ after # Top(th).savedBuf)
    /\ stack' = [stack EXCEPT ![th] = SubSeq(@, 1, Len(@) - 1)]
    /\ UNCHANGED <<running, started, done, armed, binds, global, text, log,
                   open, preempted>>

FinishWait(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CurOp(th).op = "wait"
    /\ stack' = Advanced(th)
    /\ UNCHANGED <<running, started, done, armed, binds, global, curbuf, text,
                   log, open, preempted, bufLeak>>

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
    /\ UNCHANGED <<started, done, armed, binds, global, curbuf, text, log,
                   open, preempted, bufLeak>>

\* Giving up the lock inside a wait or a join, without leaving it.
Release(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CurOp(th).op \in {"wait", "join"}
    /\ \E t \in Threads \ {th} : Live(t)
    /\ running' = None
    /\ UNCHANGED <<stack, started, done, armed, binds, global, curbuf, text,
                   log, open, preempted, bufLeak>>

Acquire(th) ==
    /\ running = None
    /\ Live(th)
    /\ running' = th
    /\ UNCHANGED <<stack, started, done, armed, binds, global, curbuf, text,
                   log, open, preempted, bufLeak>>

FinishJoin(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CurOp(th).op = "join"
    /\ CurOp(th).arg \in done
    /\ stack' = Advanced(th)
    /\ UNCHANGED <<running, started, done, armed, binds, global, curbuf, text,
                   log, open, preempted, bufLeak>>

EndThread(th) ==
    /\ Holds(th) /\ AtEnd(th)
    /\ Top(th).kind = "thread"
    /\ done' = done \cup {th}
    /\ running' = None
    /\ stack' = [stack EXCEPT ![th] = <<>>]
    /\ UNCHANGED <<started, armed, binds, global, curbuf, text, log, open,
                   preempted, bufLeak>>

Finished ==
    /\ started = done
    /\ UNCHANGED vars

Next ==
    \/ \E th \in Threads :
          \/ Exec(th) \/ PopTimer(th) \/ FinishWait(th) \/ Yield(th)
          \/ Release(th) \/ Acquire(th) \/ FinishJoin(th) \/ EndThread(th)
          \/ \E tm \in Timers : FireTimer(th, tm)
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

EditsOf(b) ==
    LET es == SelectSeq(log, LAMBDA e : e.kind = "edit" /\ e.aux = b)
    IN  [i \in 1..Len(es) |-> es[i].val]

\* Buffer text is exactly the logged edits, in order.
EditsNotLost == \A b \in Buffers : text[b] = EditsOf(b)

HookSynchronous ==
    \A i \in 1..Len(log) :
        log[i].kind = "edit" =>
            /\ i < Len(log)
            /\ log[i + 1].kind = "hook"
            /\ log[i + 1].val = log[i].val
            /\ log[i + 1].aux = log[i].aux
            /\ log[i + 1].actor = log[i].actor

\* A finished thread has unwound every binding it made.
BindingsUnwound == \A th \in done : binds[th] = <<>>

=============================================================================
