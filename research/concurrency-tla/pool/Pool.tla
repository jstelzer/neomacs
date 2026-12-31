-------------------------------- MODULE Pool --------------------------------
(***************************************************************************)
(* The worker pool of upstream draft PR eval-exec/neomacs#809, as built at *)
(* ea7f5e8904: neomacs-worker-run, neomacs-worker-wait, and the serial     *)
(* fallback of lisp/neomacs-worker.el.  Read for this model: the pull      *)
(* request's description, crates/neovm-worker/src/lisp.rs,                 *)
(* docs/neovm-worker-isolates.md, lisp/neomacs-worker.el, and maybe_quit   *)
(* in command_loop.rs.  Not read: isolate.rs, lib.rs, transfer.rs, tests.  *)
(*                                                                         *)
(* What the model takes from that reading:                                 *)
(*   - A task is a function and arguments, copied when it is run.  The     *)
(*     worker sees none of the main isolate's variables or buffers.        *)
(*   - Nothing comes back but the value the wait returns.                  *)
(*   - An owner is a long-lived evaluator: what a task defines or sets     *)
(*     stays for the next task that lands on that owner.                   *)
(*   - neomacs-worker-wait blocks the main isolate and polls for quit.  It *)
(*     runs no timers and no process filters: it is not a wait in the      *)
(*     reference's sense.                                                  *)
(*   - Without the capability, neomacs-worker-wait* applies the function   *)
(*     on the main isolate, at the time of the wait.                       *)
(* Not modelled: errors, cancellation, timeouts, quit, what cannot be      *)
(* copied, and anything about time.                                        *)
(***************************************************************************)
EXTENDS Baseline

CONSTANTS
    Owners, Tasks,
    TaskProg,       \* [Tasks -> Seq(Op)]: wset v (set a variable in the
                    \* worker), wread (return that variable), arg (return the
                    \* argument)
    \* Open (the pull request's question 2): does each task see a pristine
    \* image, or what earlier tasks on its owner left?
    FreshPerTask

VARIABLES
    tstate,     \* [Tasks -> "none" | "queued" | "running" | "done" | "taken"]
    towner,     \* [Tasks -> Owners \cup {None}]
    tpc,
    targ,       \* the argument: the main variable's value when the task was run
    tres,       \* the value the task returns
    oglobal,    \* [Owners -> value]: the same variable, in each owner
    obusy,
    obs         \* what each wait returned, beside what the serial fallback
                \* would have returned and left behind

pvars == <<tstate, towner, tpc, targ, tres, oglobal, obusy, obs>>

P(kind, k) == Op("nop", [x |-> kind, k |-> k])

PInit ==
    /\ Init
    /\ tstate = [k \in Tasks |-> "none"]
    /\ towner = [k \in Tasks |-> None]
    /\ tpc = [k \in Tasks |-> 1]
    /\ targ = [k \in Tasks |-> None]
    /\ tres = [k \in Tasks |-> None]
    /\ oglobal = [o \in Owners |-> GlobalInit]
    /\ obusy = [o \in Owners |-> FALSE]
    /\ obs = <<>>

\* The function applied on the main isolate now: the serial fallback.
RECURSIVE SerialFrom(_, _, _)
SerialFrom(k, i, s) ==
    IF i > Len(TaskProg[k]) THEN s
    ELSE LET o == TaskProg[k][i] IN
         SerialFrom(k, i + 1,
                    IF o.op = "wset" THEN [s EXCEPT !.glob = o.arg]
                    ELSE IF o.op = "wread" THEN [s EXCEPT !.res = s.glob]
                    ELSE [s EXCEPT !.res = targ[k]])
Serial(k) == SerialFrom(k, 1, [res |-> None, glob |-> global])

Asking(th) == Holds(th) /\ ~AtEnd(th) /\ CurOp(th).op = "nop"

MainRun(th) ==
    /\ Asking(th) /\ CurOp(th).arg.x = "run"
    /\ LET k == CurOp(th).arg.k IN
       /\ tstate[k] = "none"
       /\ tstate' = [tstate EXCEPT ![k] = "queued"]
       /\ targ' = [targ EXCEPT ![k] = global]
    /\ Exec(th)
    /\ UNCHANGED <<towner, tpc, tres, oglobal, obusy, obs>>

\* The wait returns when the task has finished.  Until then the main
\* isolate does nothing: this step is not a wait.
MainWait(th) ==
    /\ Asking(th) /\ CurOp(th).arg.x = "wait"
    /\ LET k == CurOp(th).arg.k IN
       /\ tstate[k] = "done"
       /\ tstate' = [tstate EXCEPT ![k] = "taken"]
       /\ obs' = Append(obs, [task |-> k,
                              got |-> [res |-> tres[k], glob |-> global],
                              serial |-> Serial(k)])
    /\ Exec(th)
    /\ UNCHANGED <<towner, tpc, targ, tres, oglobal, obusy>>

Start(k, o) ==
    /\ tstate[k] = "queued" /\ ~obusy[o]
    /\ tstate' = [tstate EXCEPT ![k] = "running"]
    /\ towner' = [towner EXCEPT ![k] = o]
    /\ obusy' = [obusy EXCEPT ![o] = TRUE]
    /\ oglobal' = IF FreshPerTask THEN [oglobal EXCEPT ![o] = GlobalInit] ELSE oglobal
    /\ UNCHANGED <<tpc, targ, tres, obs>> /\ UNCHANGED vars

Work(k) ==
    /\ tstate[k] = "running" /\ tpc[k] <= Len(TaskProg[k])
    /\ LET o == TaskProg[k][tpc[k]]
           w == towner[k]
       IN
       /\ oglobal' = IF o.op = "wset" THEN [oglobal EXCEPT ![w] = o.arg] ELSE oglobal
       /\ tres' = IF o.op = "wread" THEN [tres EXCEPT ![k] = oglobal[w]]
                  ELSE IF o.op = "arg" THEN [tres EXCEPT ![k] = targ[k]]
                  ELSE tres
    /\ tpc' = [tpc EXCEPT ![k] = @ + 1]
    /\ UNCHANGED <<tstate, towner, targ, obusy, obs>> /\ UNCHANGED vars

Finish(k) ==
    /\ tstate[k] = "running" /\ tpc[k] > Len(TaskProg[k])
    /\ tstate' = [tstate EXCEPT ![k] = "done"]
    /\ obusy' = [obusy EXCEPT ![towner[k]] = FALSE]
    /\ UNCHANGED <<towner, tpc, targ, tres, oglobal, obs>> /\ UNCHANGED vars

PFinished == started = done /\ UNCHANGED vars /\ UNCHANGED pvars

PNext ==
    \/ \E th \in Threads :
          \/ MainRun(th) \/ MainWait(th)
          \/ /\ \/ Holds(th) /\ ~AtEnd(th) /\ CurOp(th).op # "nop" /\ Exec(th)
                \/ Holds(th) /\ ~AtEnd(th)
                   /\ (EditBegin(th) \/ EditPublish(th) \/ EditEnd(th))
                \/ Holds(th) /\ (PopHook(th) \/ PopTimer(th))
                \/ FinishWait(th) \/ Yield(th) \/ Release(th) \/ Acquire(th)
                \/ FinishJoin(th) \/ EndThread(th)
                \/ \E tm \in Timers : FireTimer(th, tm)
             /\ UNCHANGED pvars
    \/ \E tm \in Timers : Arrive(tm) /\ UNCHANGED pvars
    \/ \E k \in Tasks : Work(k) \/ Finish(k) \/ \E o \in Owners : Start(k, o)
    \/ PFinished

PSpec == PInit /\ [][PNext]_<<vars, pvars>>

\* With the pool hidden, the main isolate does what the reference does:
\* run and wait are Lisp with no effect the reference can see.
RefinesBaseline == Spec

\* A package that writes one code path gets the same value, and leaves the
\* same state behind, with the pool and without it.
FallbackAgrees == \A i \in 1..Len(obs) : obs[i].got = obs[i].serial

=============================================================================
