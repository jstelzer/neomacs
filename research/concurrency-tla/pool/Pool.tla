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
(*   - A result that cannot be copied back is found out after the function *)
(*     has run (isolate.rs, run_call: apply, then encode).  With           *)
(*     :fallback t, neomacs-worker-pmap catches that transfer error at the *)
(*     wait and applies the function again on the main isolate.  An        *)
(*     argument that cannot be copied is refused before anything runs.     *)
(* Not modelled: errors, cancellation, timeouts, quit, and anything about  *)
(* time.  Whether a worker can in fact act outside its heap (write a file, *)
(* start a process) is read from the pull request's own text, which says   *)
(* those primitives are present and not gated; it was not run.             *)
(***************************************************************************)
EXTENDS Baseline

CONSTANTS
    Owners, Tasks,
    TaskProg,       \* [Tasks -> Seq(Op)]: wset v (set a variable in the
                    \* worker), wread (return that variable), arg (return the
                    \* argument), fx e (act outside the heap), badret (return
                    \* something that cannot be copied)
    BadArg,         \* tasks whose argument cannot be copied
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
    fx,         \* Seq([eff, by]): what was done outside any heap
    obs         \* what each wait returned, beside what the serial fallback
                \* would have returned and left behind

pvars == <<tstate, towner, tpc, targ, tres, oglobal, obusy, fx, obs>>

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
    /\ fx = <<>>

\* The function applied on the main isolate now: the serial fallback.
RECURSIVE SerialFrom(_, _, _)
SerialFrom(k, i, s) ==
    IF i > Len(TaskProg[k]) THEN s
    ELSE LET o == TaskProg[k][i] IN
         SerialFrom(k, i + 1,
                    IF o.op = "wset" THEN [s EXCEPT !.glob = o.arg]
                    ELSE IF o.op = "wread" THEN [s EXCEPT !.res = s.glob]
                    ELSE IF o.op = "fx"
                         THEN [s EXCEPT !.fx = Append(@, [eff |-> o.arg, by |-> "main"])]
                    ELSE IF o.op = "badret" THEN [s EXCEPT !.res = "uncopyable"]
                    ELSE [s EXCEPT !.res = targ[k]])
Serial(k) == SerialFrom(k, 1, [res |-> None, glob |-> global, fx |-> <<>>])
Shown(r) == [res |-> r.res, glob |-> r.glob]

Asking(th) == Holds(th) /\ ~AtEnd(th) /\ CurOp(th).op = "nop"

MainRun(th) ==
    /\ Asking(th) /\ CurOp(th).arg.x \in {"run", "runfb"}
    /\ LET k == CurOp(th).arg.k IN
       /\ tstate[k] = "none"
       \* With the fallback, an argument that cannot be copied makes a serial
       \* task: nothing is queued and nothing runs yet.
       /\ k \in BadArg => CurOp(th).arg.x = "runfb"
       /\ tstate' = [tstate EXCEPT ![k] = IF k \in BadArg THEN "serial" ELSE "queued"]
       /\ targ' = [targ EXCEPT ![k] = global]
    /\ Exec(th)
    /\ UNCHANGED <<towner, tpc, tres, oglobal, obusy, fx, obs>>

\* The wait returns when the task has finished.  Until then the main
\* isolate does nothing: this step is not a wait.
MainWait(th) ==
    /\ Asking(th) /\ CurOp(th).arg.x = "wait"
    /\ LET k == CurOp(th).arg.k IN
       /\ tstate[k] = "done"
       /\ tstate' = [tstate EXCEPT ![k] = "taken"]
       /\ obs' = Append(obs, [task |-> k,
                              got |-> [res |-> tres[k], glob |-> global],
                              serial |-> Shown(Serial(k))])
    /\ Exec(th)
    /\ UNCHANGED <<towner, tpc, targ, tres, oglobal, obusy, fx>>

\* The wait of neomacs-worker-pmap with :fallback t.  A result that cannot
\* be copied back, or a task that was serial from the start, is computed
\* here by applying the function on the main isolate.
MainWaitFallback(th) ==
    /\ Asking(th) /\ CurOp(th).arg.x = "waitfb"
    /\ LET k == CurOp(th).arg.k
           again == tstate[k] = "serial" \/ tres[k] = "uncopyable"
       IN
       /\ tstate[k] \in {"done", "serial"}
       /\ tstate' = [tstate EXCEPT ![k] = "taken"]
       /\ fx' = IF again THEN fx \o Serial(k).fx ELSE fx
       /\ obs' = Append(obs, [task |-> k,
                              got |-> IF again THEN Shown(Serial(k))
                                      ELSE [res |-> tres[k], glob |-> global],
                              serial |-> Shown(Serial(k))])
    /\ Exec(th)
    /\ UNCHANGED <<towner, tpc, targ, tres, oglobal, obusy>>

Start(k, o) ==
    /\ tstate[k] = "queued" /\ ~obusy[o]
    /\ tstate' = [tstate EXCEPT ![k] = "running"]
    /\ towner' = [towner EXCEPT ![k] = o]
    /\ obusy' = [obusy EXCEPT ![o] = TRUE]
    /\ oglobal' = IF FreshPerTask THEN [oglobal EXCEPT ![o] = GlobalInit] ELSE oglobal
    /\ UNCHANGED <<tpc, targ, tres, fx, obs>> /\ UNCHANGED vars

Work(k) ==
    /\ tstate[k] = "running" /\ tpc[k] <= Len(TaskProg[k])
    /\ LET o == TaskProg[k][tpc[k]]
           w == towner[k]
       IN
       /\ oglobal' = IF o.op = "wset" THEN [oglobal EXCEPT ![w] = o.arg] ELSE oglobal
       /\ tres' = IF o.op = "wread" THEN [tres EXCEPT ![k] = oglobal[w]]
                  ELSE IF o.op = "arg" THEN [tres EXCEPT ![k] = targ[k]]
                  ELSE IF o.op = "badret" THEN [tres EXCEPT ![k] = "uncopyable"]
                  ELSE tres
       /\ fx' = IF o.op = "fx" THEN Append(fx, [eff |-> o.arg, by |-> k]) ELSE fx
    /\ tpc' = [tpc EXCEPT ![k] = @ + 1]
    /\ UNCHANGED <<tstate, towner, targ, obusy, obs>> /\ UNCHANGED vars

Finish(k) ==
    /\ tstate[k] = "running" /\ tpc[k] > Len(TaskProg[k])
    /\ tstate' = [tstate EXCEPT ![k] = "done"]
    /\ obusy' = [obusy EXCEPT ![towner[k]] = FALSE]
    /\ UNCHANGED <<towner, tpc, targ, tres, oglobal, fx, obs>> /\ UNCHANGED vars

PFinished == started = done /\ UNCHANGED vars /\ UNCHANGED pvars

PNext ==
    \/ \E th \in Threads :
          \/ MainRun(th) \/ MainWait(th) \/ MainWaitFallback(th)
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
\* Nothing is done twice outside the heaps.
EffectOnce == \A i, j \in 1..Len(fx) : fx[i].eff = fx[j].eff => i = j

FallbackAgrees == \A i \in 1..Len(obs) : obs[i].got = obs[i].serial

=============================================================================
