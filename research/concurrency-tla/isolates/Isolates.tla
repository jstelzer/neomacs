------------------------------ MODULE Isolates ------------------------------
(***************************************************************************)
(* The isolate-and-proposal design of docs/neovm-rfc-modular-multithread   *)
(* .md, laid over the serialized reference.                                *)
(*                                                                         *)
(* The main isolate is the Baseline, unchanged.  A worker isolate runs in  *)
(* parallel with it, with no lock: it has its own copy of every Lisp       *)
(* object and of the variable (RFC 8.1, 8.2 Copy), reads a buffer only     *)
(* through a snapshot, and changes it only by a patch proposal that the    *)
(* main isolate applies (RFC 8.3, HostAbi::clone_snapshot / submit_patch   *)
(* in crates/neovm-host-abi/src/lib.rs).                                   *)
(*                                                                         *)
(* What the RFC and the ABI fix is modelled as fixed.  What they leave     *)
(* open is a constant, so TLC can show what each choice costs.             *)
(***************************************************************************)
EXTENDS Baseline

CONSTANTS
    Tasks,          \* worker tasks; disjoint from Timers
    TaskProg,       \* [Tasks -> Seq(Op)]: snap, submit, oset, oread, read
    PatchBuf,       \* [Tasks -> Buffers]: the buffer a task snapshots and patches
    PatchTok,       \* [Tasks -> token]: what its patch appends
    \* The ABI says a patch carries expected_revision and is rejected when
    \* the target has moved on.  FALSE is a negative control.
    CheckVersion,
    \* Open: where the main isolate applies a proposal.  FALSE: only inside
    \* a wait.  TRUE: at any safepoint (RFC 8.4.3 lists primitive call
    \* boundaries and loop backedges).
    ApplyAtSafepoint,
    \* Open: whether applying a patch runs the buffer's change hooks.
    PatchRunsHooks,
    \* Open: whether a snapshot may be taken while the main isolate is in
    \* the middle of a run of Lisp.  The ABI comment says a snapshot is read
    \* "without taking the host's write lock", which reads as TRUE.
    SnapAnywhere,
    \* submit_patch returns the PatchResult, so the worker waits for it.
    \* FALSE: it is queued and the worker goes on.
    SyncSubmit,
    \* Open: whether task-await on the main isolate is a wait in the GNU
    \* sense, one that runs timers and applies proposals.
    AwaitRunsCallbacks,
    \* Open: whether a wait may end while a proposal is still pending.  TRUE:
    \* it may not, as a GNU wait runs the timers that are due.
    WaitDrains

VARIABLES
    wpc,        \* [Tasks -> Nat]: 0 before the task is spawned
    wheap,      \* [Tasks -> [Objects -> value]]: the worker's copies
    wglobal,    \* [Tasks -> value]: the worker's copy of the variable
    base,       \* [Tasks -> Seq(token)]: the snapshot the task holds
    pstate,     \* [Tasks -> "none" | "pending" | "applying" | "applied" | "rejected"]
    wlog,       \* what worker code observed; no GNU observer sees this
    midSnap,    \* history: a snapshot was taken in the middle of a run
    results,    \* [Tasks -> Seq(token)]: the value task-await returned
    awaited     \* tasks whose task-await has returned

wvars == <<wpc, wheap, wglobal, base, pstate, wlog, midSnap, results, awaited>>

PatchProg(k) == << Op("setbuf", PatchBuf[k]), Op("edit", PatchTok[k]) >>

WLive(k) == wpc[k] \in 1..Len(TaskProg[k])
WDone(k) == wpc[k] > Len(TaskProg[k])
WCur(k)  == TaskProg[k][wpc[k]]
WEntry(k, kind, val, aux) == [task |-> k, kind |-> kind, val |-> val, aux |-> aux]

\* The revision stamp.  Text only grows here, so its length is a revision.
Current(k) == Len(base[k]) = Len(text[PatchBuf[k]])

IsoInit ==
    /\ Init
    /\ wpc = [k \in Tasks |-> 0]
    /\ wheap = [k \in Tasks |-> [o \in Objects |-> ObjInit]]
    /\ wglobal = [k \in Tasks |-> GlobalInit]
    /\ base = [k \in Tasks |-> <<>>]
    /\ pstate = [k \in Tasks |-> "none"]
    /\ wlog = <<>>
    /\ midSnap = FALSE
    /\ results = [k \in Tasks |-> <<>>]
    /\ awaited = {}

-----------------------------------------------------------------------------
(* The worker isolate.  Nothing here holds or waits for the Lisp lock. *)

WStep(k) ==
    /\ WLive(k)
    /\ LET o == WCur(k).op
           a == WCur(k).arg
       IN
       \/ /\ o = "snap"
          /\ SnapAnywhere \/ open = None
          /\ base' = [base EXCEPT ![k] = text[PatchBuf[k]]]
          /\ midSnap' = (midSnap \/ open # None)
          /\ UNCHANGED <<wheap, wlog>>
       \/ /\ o = "oset"
          /\ wheap' = [wheap EXCEPT ![k][a.obj] = a.val]
          /\ UNCHANGED <<base, wlog, midSnap>>
       \/ /\ o = "oread"
          /\ wlog' = Append(wlog, WEntry(k, "oread", wheap[k][a], a))
          /\ UNCHANGED <<base, wheap, midSnap>>
       \/ /\ o = "read"
          \* aux: what the main isolate's variable held at that moment
          /\ wlog' = Append(wlog, WEntry(k, "read", wglobal[k], global))
          /\ UNCHANGED <<base, wheap, midSnap>>
    /\ wpc' = [wpc EXCEPT ![k] = @ + 1]
    /\ UNCHANGED <<wglobal, pstate, results, awaited>>
    /\ UNCHANGED vars

WSubmit(k) ==
    /\ WLive(k) /\ WCur(k).op = "submit"
    /\ pstate[k] = "none"
    /\ pstate' = [pstate EXCEPT ![k] = "pending"]
    /\ wpc' = [wpc EXCEPT ![k] = IF SyncSubmit THEN @ ELSE @ + 1]
    /\ UNCHANGED <<wheap, wglobal, base, wlog, midSnap, results, awaited>>
    /\ UNCHANGED vars

WResume(k) ==
    /\ SyncSubmit
    /\ WLive(k) /\ WCur(k).op = "submit"
    /\ pstate[k] \in {"applied", "rejected"}
    /\ wpc' = [wpc EXCEPT ![k] = @ + 1]
    /\ UNCHANGED <<wheap, wglobal, base, pstate, wlog, midSnap, results, awaited>>
    /\ UNCHANGED vars

-----------------------------------------------------------------------------
(* The main isolate: the Baseline's own steps, plus proposals. *)

InPatch(th) == Top(th).id \in Tasks

\* May a timer or a proposal run at this point of th's wait?
CallbacksAllowed(th) ==
    IF AwaitRunsCallbacks \/ CurOp(th).op # "wait" THEN TRUE
    ELSE CurOp(th).arg = None

\* spawn-task is Lisp the reference sees as a no-op.  The task starts with
\* copies of what the spawning code could reach, and with the global value
\* of the variable: it has its own specpdl, so no let-binding crosses.
MainExec(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ ~(InPatch(th) /\ CurOp(th).op = "edit")
    /\ Exec(th)
    /\ IF CurOp(th).op = "nop" /\ CurOp(th).arg \in Tasks
       THEN LET k == CurOp(th).arg IN
            /\ wpc[k] = 0
            /\ wpc' = [wpc EXCEPT ![k] = 1]
            /\ wheap' = [wheap EXCEPT ![k] = heap[Space(th)]]
            /\ wglobal' = [wglobal EXCEPT ![k] = global]
            /\ UNCHANGED <<base, pstate, wlog, midSnap, results, awaited>>
       ELSE UNCHANGED wvars

\* The main isolate takes up a proposal whose revision is still current.
\* It runs like a timer: on the stack of the Lisp that is waiting.
BeginApply(th, k) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ pstate[k] = "pending"
    /\ ApplyAtSafepoint \/ CurOp(th).op = "wait"
    /\ CallbacksAllowed(th)
    /\ ~CheckVersion \/ Current(k)
    /\ pstate' = [pstate EXCEPT ![k] = "applying"]
    /\ stack' = [stack EXCEPT ![th] =
                   Append(@, Frame("timer", k, PatchProg(k), curbuf[th]))]
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, text, log, open, preempted, bufLeak>>
    /\ UNCHANGED <<wpc, wheap, wglobal, base, wlog, midSnap, results, awaited>>

Reject(th, k) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ pstate[k] = "pending"
    /\ ApplyAtSafepoint \/ CurOp(th).op = "wait"
    /\ CallbacksAllowed(th)
    /\ CheckVersion /\ ~Current(k)
    /\ pstate' = [pstate EXCEPT ![k] = "rejected"]
    /\ UNCHANGED <<wpc, wheap, wglobal, base, wlog, midSnap, results, awaited>>
    /\ UNCHANGED vars

\* The patch itself: the text becomes what the worker computed from its
\* snapshot.  When the snapshot is current that is an ordinary append.
ApplyEdit(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ InPatch(th) /\ CurOp(th).op = "edit"
    /\ LET k == Top(th).id
           a == CurOp(th).arg
           b == curbuf[th]
       IN
       /\ text' = [text EXCEPT ![b] = Append(base[k], a)]
       /\ log' = log \o <<Entry(th, "edit", a, b)>>
                     \o (IF PatchRunsHooks THEN <<Entry(th, "hook", a, b)>>
                         ELSE <<>>)
    /\ preempted' = (preempted \/ open \notin {None, Top(th).id})
    /\ open' = OpenAfter(th)
    /\ stack' = Advanced(th)
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, bufLeak>>
    /\ UNCHANGED wvars

MainPop(th) ==
    /\ Holds(th)
    /\ PopTimer(th)
    /\ IF InPatch(th)
       THEN /\ pstate' = [pstate EXCEPT ![Top(th).id] = "applied"]
            /\ UNCHANGED <<wpc, wheap, wglobal, base, wlog, midSnap, results, awaited>>
       ELSE UNCHANGED wvars

MainFire(th, tm) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CallbacksAllowed(th)
    /\ FireTimer(th, tm)
    /\ UNCHANGED wvars

\* task-await is written Op("wait", task): it ends when the task has, and
\* returns what the task computed.  Here that is the snapshot it took, so
\* the value shows which buffer state the worker saw.
MainFinishWait(th) ==
    /\ Holds(th) /\ ~AtEnd(th) /\ CurOp(th).op = "wait"
    /\ WaitDrains =>
          ~(CallbacksAllowed(th) /\ \E k \in Tasks : pstate[k] = "pending")
    /\ FinishWait(th)
    /\ IF CurOp(th).arg = None
       THEN UNCHANGED wvars
       ELSE LET k == CurOp(th).arg IN
            /\ WDone(k)
            /\ results' = [results EXCEPT ![k] = base[k]]
            /\ awaited' = awaited \cup {k}
            /\ UNCHANGED <<wpc, wheap, wglobal, base, pstate, wlog, midSnap>>

IsoFinished ==
    /\ started = done
    /\ \A k \in Tasks : wpc[k] = 0 \/ WDone(k)
    /\ UNCHANGED vars
    /\ UNCHANGED wvars

IsoNext ==
    \/ \E th \in Threads :
          \/ MainExec(th) \/ ApplyEdit(th) \/ MainPop(th) \/ MainFinishWait(th)
          \/ \E tm \in Timers : MainFire(th, tm)
          \/ \E k \in Tasks : BeginApply(th, k) \/ Reject(th, k)
          \/ /\ \/ Yield(th) \/ Release(th) \/ Acquire(th)
                \/ FinishJoin(th) \/ EndThread(th)
             /\ UNCHANGED wvars
    \/ \E tm \in Timers : Arrive(tm) /\ UNCHANGED wvars
    \/ \E k \in Tasks : WStep(k) \/ WSubmit(k) \/ WResume(k)
    \/ IsoFinished

IsoSpec == IsoInit /\ [][IsoNext]_<<vars, wvars>>

\* The same, where the system does not simply stop while a step is possible.
FairIsoSpec == IsoSpec /\ WF_<<vars, wvars>>(IsoNext)

-----------------------------------------------------------------------------
(***************************************************************************)
(* The compatibility claim.  What the main isolate does, seen without the  *)
(* workers, is something the serialized reference does: a proposal is to   *)
(* GNU Lisp an external callback (process output, say) that came due when  *)
(* it was submitted and ran inside a wait.  A rejected one came due and    *)
(* never ran.                                                              *)
(***************************************************************************)
B == INSTANCE Baseline WITH
        Timers    <- Timers \cup Tasks,
        External  <- External \cup Tasks,
        TimerProg <- [x \in Timers \cup Tasks |->
                        IF x \in Tasks THEN PatchProg(x) ELSE TimerProg[x]],
        armed     <- armed \cup {k \in Tasks : pstate[k] \in {"pending", "rejected"}},
        arrived   <- arrived \cup {k \in Tasks : pstate[k] # "none"}

RefinesBaseline == B!Spec

\* A worker's snapshot is of a state some GNU Lisp could have observed.
SnapshotsConsistent == ~midSnap

\* When task-await has returned, the task's proposal is no longer in doubt.
AwaitedTaskSettled ==
    \A k \in awaited : pstate[k] \notin {"pending", "applying"}

\* Refinement is a safety property and the reference lets a wait skip what
\* is due, so it holds of a main isolate that never applies anything.  This
\* is the property that does not.
Settles ==
    \A k \in Tasks :
        (pstate[k] = "pending") ~> (pstate[k] \in {"applied", "rejected"})

=============================================================================
