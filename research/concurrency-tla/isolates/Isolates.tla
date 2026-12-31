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
    PatchKind,      \* [Tasks -> "append" | "erase"]: what its patch does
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
    \* Open: what a wait owes the proposals that are pending.
    \*   "none":  nothing; it may end with proposals pending.
    \*   "all":   it may not end while any is pending.
    \*   "batch": it takes up at most Batch of them and may then end.
    DrainPolicy, Batch,
    \* Open: after which outcomes a worker's "retry" starts again.
    \*   "unpublished": only where the text did not change (rejected,
    \*                  aborted, or failed in a before-change hook).
    \*   "conflict":    where the revision had moved, whenever that was
    \*                  found (rejected or aborted).  An abort is found at
    \*                  the text change, after the before-change hook ran.
    \*   "rejected":    only where the proposal was refused before any hook.
    \*   "any-failure": after anything but a clean success.  Negative
    \*                  control: that includes a proposal whose text went in
    \*                  and whose after-change hook then failed.
    RetryOn,
    \* Open: whether proposals are taken up in the order they were submitted.
    Fifo,
    \* How the revision is told.  "counter": a count of changes, as the ABI
    \* has it.  "text": the text equals the snapshot; no count is kept, so
    \* scenarios that never end stay finite.  "text-counted": compared by
    \* text, with the count kept beside it to show where the two differ.
    Stamp,
    \* Open: whether the revision is checked again at the moment the text is
    \* changed.  FALSE: only when the main isolate takes the proposal up,
    \* before the before-change hooks run.
    ValidateAtPublish,
    \* Not in the RFC.  TRUE: a task's buffer snapshot is taken in the same
    \* step that copies its Lisp values, so the two are one moment of the
    \* parent.  This is the fork cut a copy-on-write lineage would want.
    SnapAtSpawn,
    \* Not in the RFC.  TRUE: a proposal whose revision has moved is not
    \* rejected; the main isolate applies its delta to the text as it now is.
    RebaseOnReject,
    \* An assumption about GNU, not observed beyond the probed waits: a wait
    \* does not end while a timer is due.  The reference does not make it.
    \* TRUE only where a result would otherwise rest on a skipped timer.
    WaitRunsDueTimers,
    \* Negative control.  FALSE: a proposal the main isolate took up is
    \* acknowledged as applied whatever its change hooks did.
    HonestAck

VARIABLES
    wpc,        \* [Tasks -> Nat]: 0 before the task is spawned
    wheap,      \* [Tasks -> [Objects -> value]]: the worker's copies
    wglobal,    \* [Tasks -> value]: the worker's copy of the variable
    base,       \* [Tasks -> Seq(token)]: the snapshot the task holds
    pstate,     \* [Tasks -> ...].  On the way: "none", "pending", "applying",
                \* "published" (text changed), "finished" (hooks returned),
                \* "rejecting", "unwound", "aborting".  Outcomes, see Settled.
    wlog,       \* what worker code observed; no GNU observer sees this
    midSnap,    \* history: a snapshot was taken in the middle of a run
    results,    \* [Tasks -> Seq(token)]: the value task-await returned
    awaited,    \* tasks whose task-await has returned
    cut         \* [Tasks -> "clean" | "moved" | "stale" | "torn"]: history, see
                \* CoherentCut

wvars == <<wpc, wheap, wglobal, base, pstate, wlog, midSnap, results, awaited,
           cut>>

\* Two variables no action writes for itself: Derived, below, sets them
\* from what the step did.
VARIABLES
    rev,        \* [buf: changes so far, snap: [Tasks -> the count each snapshot
                \* was taken at], aba: a proposal was taken up as current
                \* though the count had moved, att: [Tasks -> which attempt
                \* this is] (counted only where a log is kept), pubs: the
                \* <<task, attempt>> pairs that changed the text, clean:
                \* those whose hooks then returned]
    sched       \* [served: proposals taken up in the present wait,
                \*  queue: pending proposals in the order submitted]

all == <<vars, wvars, rev, sched>>

PatchProg(k) == << Op("setbuf", PatchBuf[k]), Op(PatchKind[k], PatchTok[k]) >>
\* What a worker can be told.  "applied": the text changed and the hooks
\* returned.  "hookfailed": the text changed and an after-change hook
\* failed.  "failed": a before-change hook failed and the text did not
\* change.  "rejected", "aborted": the revision had moved.
Settled == {"applied", "hookfailed", "failed", "rejected", "aborted"}

WLive(k) == wpc[k] \in 1..Len(TaskProg[k])
WDone(k) == wpc[k] > Len(TaskProg[k])
WCur(k)  == TaskProg[k][wpc[k]]
WEntry(k, kind, val, aux) == [task |-> k, kind |-> kind, val |-> val, aux |-> aux]

\* Is the task's snapshot still the present revision?  By text, a buffer
\* that has changed and changed back counts as current; the ABI's counter
\* would refuse it.
Current(k) ==
    IF Stamp = "counter" THEN rev.snap[k] = rev.buf
    ELSE base[k] = text[PatchBuf[k]]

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
    /\ cut = [k \in Tasks |-> "clean"]
    /\ rev = [buf |-> 0, snap |-> [k \in Tasks |-> 0], aba |-> FALSE,
              att |-> [k \in Tasks |-> 0], pubs |-> {}, clean |-> {}]
    /\ sched = [served |-> 0, queue |-> <<>>]

-----------------------------------------------------------------------------
(* The worker isolate.  Nothing here holds or waits for the Lisp lock. *)

WStep(k) ==
    /\ WLive(k)
    /\ LET o == WCur(k).op
           a == WCur(k).arg
       IN
       \/ /\ o = "snap"
          /\ ~SnapAtSpawn
          /\ SnapAnywhere \/ open = None
          /\ base' = [base EXCEPT ![k] = text[PatchBuf[k]]]
          /\ midSnap' = (midSnap \/ open # None)
          /\ cut' = [cut EXCEPT ![k] = IF @ = "stale" THEN "torn" ELSE @]
          /\ UNCHANGED <<wheap, wlog>>
       \/ /\ o = "snap"
          /\ SnapAtSpawn
          /\ UNCHANGED <<base, midSnap, cut, wheap, wlog>>
       \/ /\ o = "oset"
          /\ wheap' = [wheap EXCEPT ![k][a.obj] = a.val]
          /\ UNCHANGED <<base, wlog, midSnap, cut>>
       \/ /\ o = "oread"
          /\ wlog' = Append(wlog, WEntry(k, "oread", wheap[k][a], a))
          /\ UNCHANGED <<base, wheap, midSnap, cut>>
       \/ /\ o = "read"
          \* aux: what the main isolate's variable held at that moment
          /\ wlog' = Append(wlog, WEntry(k, "read", wglobal[k], global))
          /\ UNCHANGED <<base, wheap, midSnap, cut>>
    /\ wpc' = [wpc EXCEPT ![k] = @ + 1]
    /\ UNCHANGED <<wglobal, pstate, results, awaited>>
    /\ UNCHANGED vars

WSubmit(k) ==
    /\ WLive(k) /\ WCur(k).op = "submit"
    /\ pstate[k] = "none"
    /\ pstate' = [pstate EXCEPT ![k] = "pending"]
    /\ wpc' = [wpc EXCEPT ![k] = IF SyncSubmit THEN @ ELSE @ + 1]
    /\ UNCHANGED <<wheap, wglobal, base, wlog, midSnap, results, awaited, cut>>
    /\ UNCHANGED vars

WResume(k) ==
    /\ SyncSubmit
    /\ WLive(k) /\ WCur(k).op = "submit"
    /\ pstate[k] \in Settled
    /\ wpc' = [wpc EXCEPT ![k] = @ + 1]
    /\ UNCHANGED <<wheap, wglobal, base, pstate, wlog, midSnap, results, awaited, cut>>
    /\ UNCHANGED vars

\* "retry" a: after a rejection, start again from operation a; otherwise go
\* on.  "again" a: start again from a whatever the outcome.
WRetry(k) ==
    /\ WLive(k) /\ WCur(k).op \in {"retry", "again"}
    /\ pstate[k] \in Settled
    /\ IF \/ WCur(k).op = "again"
          \/ RetryOn = "any-failure" /\ pstate[k] # "applied"
          \/ RetryOn = "unpublished" /\ pstate[k] \in {"rejected", "aborted", "failed"}
          \/ RetryOn = "conflict" /\ pstate[k] \in {"rejected", "aborted"}
          \/ RetryOn = "rejected" /\ pstate[k] = "rejected"
       THEN /\ wpc' = [wpc EXCEPT ![k] = WCur(k).arg]
            /\ pstate' = [pstate EXCEPT ![k] = "none"]
       ELSE /\ wpc' = [wpc EXCEPT ![k] = @ + 1]
            /\ pstate' = pstate
    /\ UNCHANGED <<wheap, wglobal, base, wlog, midSnap, results, awaited, cut>>
    /\ UNCHANGED vars

WorkerAct(k) == WStep(k) \/ WSubmit(k) \/ WResume(k) \/ WRetry(k)

-----------------------------------------------------------------------------
(* The main isolate: the Baseline's own steps, plus proposals. *)

InPatch(th) == Top(th).kind = "timer" /\ Top(th).id \in Tasks

\* May the main isolate take proposal k up now?
TakeOK(k) ==
    /\ DrainPolicy = "batch" => sched.served < Batch
    /\ IF Fifo THEN sched.queue # <<>> /\ Head(sched.queue) = k ELSE TRUE

\* May a timer or a proposal run at this point of th's wait?
CallbacksAllowed(th) ==
    IF AwaitRunsCallbacks \/ CurOp(th).op # "wait" THEN TRUE
    ELSE CurOp(th).arg = None

\* History for CoherentCut.  A task's Lisp values are the parent's at the
\* spawn.  "moved": the parent has since changed an object.  "stale": it
\* has then changed the text, so no later text goes with those values.
HeapMoved == [k \in Tasks |-> IF wpc[k] > 0 /\ cut[k] = "clean" THEN "moved" ELSE cut[k]]
TextMoved == [k \in Tasks |-> IF cut[k] = "moved" THEN "stale" ELSE cut[k]]

\* spawn-task is Lisp the reference sees as a no-op.  The task starts with
\* copies of what the spawning code could reach, and with the global value
\* of the variable: it has its own specpdl, so no let-binding crosses.
MainExec(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ ~(InPatch(th) /\ pstate[Top(th).id] = "rejecting")
    /\ Exec(th)
    /\ IF CurOp(th).op = "nop"
       THEN IF CurOp(th).arg \in Tasks
            THEN LET k == CurOp(th).arg IN
                 /\ wpc[k] = 0
                 /\ wpc' = [wpc EXCEPT ![k] = 1]
                 /\ wheap' = [wheap EXCEPT ![k] = heap[Space(th)]]
                 /\ wglobal' = [wglobal EXCEPT ![k] = global]
                 /\ base' = IF SnapAtSpawn
                            THEN [base EXCEPT ![k] = text[PatchBuf[k]]]
                            ELSE base
                 /\ UNCHANGED <<pstate, wlog, midSnap, results, awaited, cut>>
            ELSE UNCHANGED wvars
       ELSE IF CurOp(th).op = "oset"
            THEN /\ cut' = HeapMoved
                 /\ UNCHANGED <<wpc, wheap, wglobal, base, pstate, wlog, midSnap,
                                results, awaited>>
            ELSE UNCHANGED wvars

\* The main isolate takes up a proposal whose revision is still current.
\* It runs like a timer: on the stack of the Lisp that is waiting.
BeginApply(th, k) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ pstate[k] = "pending"
    /\ TakeOK(k)
    /\ ApplyAtSafepoint \/ CurOp(th).op = "wait"
    /\ CallbacksAllowed(th)
    /\ ~CheckVersion \/ Current(k) \/ RebaseOnReject
    /\ pstate' = [pstate EXCEPT ![k] = "applying"]
    /\ stack' = [stack EXCEPT ![th] =
                   Append(@, Frame("timer", k, PatchProg(k), curbuf[th],
                                   Len(binds[th])))]
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, text, point, log, open, preempted, bufLeak>>
    /\ UNCHANGED <<wpc, wheap, wglobal, base, wlog, midSnap, results, awaited, cut>>

\* The main isolate takes up a proposal whose revision has moved, and
\* drops it.  To GNU Lisp that is a callback that ran and did nothing.
BeginReject(th, k) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ pstate[k] = "pending"
    /\ TakeOK(k)
    /\ ApplyAtSafepoint \/ CurOp(th).op = "wait"
    /\ CallbacksAllowed(th)
    /\ CheckVersion /\ ~Current(k) /\ ~RebaseOnReject
    /\ pstate' = [pstate EXCEPT ![k] = "rejecting"]
    /\ stack' = [stack EXCEPT ![th] =
                   Append(@, Frame("timer", k, PatchProg(k), curbuf[th],
                                   Len(binds[th])))]
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, text, point, log, open, preempted, bufLeak>>
    /\ UNCHANGED <<wpc, wheap, wglobal, base, wlog, midSnap, results, awaited, cut>>

RejectUnwind(th) ==
    /\ Holds(th) /\ ~AtEnd(th) /\ InPatch(th)
    /\ pstate[Top(th).id] = "rejecting"
    /\ stack' = [stack EXCEPT ![th] = Unwound(th, Depth(th))]
    /\ open' = None
    /\ pstate' = [pstate EXCEPT ![Top(th).id] = "unwound"]
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, text, point, log, preempted, bufLeak>>
    /\ UNCHANGED <<wpc, wheap, wglobal, base, wlog, midSnap, results, awaited, cut>>

Settle(k) == \E th \in Threads : BeginApply(th, k) \/ BeginReject(th, k)

\* An edit by ordinary Lisp on the main isolate: the Baseline's steps.
MainEdit(th) ==
    /\ Holds(th) /\ ~AtEnd(th) /\ ~InPatch(th)
    /\ \/ EditBegin(th) /\ UNCHANGED wvars
       \/ EditEnd(th) /\ UNCHANGED wvars
       \/ /\ EditPublish(th)
          /\ cut' = TextMoved
          /\ UNCHANGED <<wpc, wheap, wglobal, base, pstate, wlog, midSnap,
                         results, awaited>>

\* A patch with change hooks goes through the same three steps.
PatchBegin(th) ==
    /\ Holds(th) /\ ~AtEnd(th) /\ InPatch(th)
    /\ PatchRunsHooks
    /\ \/ /\ pstate[Top(th).id] = "applying"
          /\ EditBegin(th)
          /\ UNCHANGED wvars
       \/ /\ pstate[Top(th).id] = "published"
          /\ EditEnd(th)
          /\ pstate' = [pstate EXCEPT ![Top(th).id] = "finished"]
          /\ UNCHANGED <<wpc, wheap, wglobal, base, wlog, midSnap, results,
                         awaited, cut>>

\* The text becomes what the worker computed from its snapshot.  When the
\* snapshot is current that is an ordinary append.  If the revision is
\* checked here and has moved, the proposal is dropped with no change.
PatchPublish(th) ==
    /\ Holds(th) /\ ~AtEnd(th) /\ InPatch(th)
    /\ CurOp(th).op \in EditOps
    /\ pstate[Top(th).id] = "applying"
    /\ Top(th).ph = IF PatchRunsHooks THEN 1 ELSE 0
    /\ LET k   == Top(th).id
           o   == CurOp(th).op
           a   == CurOp(th).arg
           b   == curbuf[th]
           src == IF RebaseOnReject THEN text[b] ELSE base[k]
           new == IF o = "erase" THEN <<>> ELSE Append(src, a)
       IN
       IF ValidateAtPublish /\ ~Current(k) /\ ~RebaseOnReject
       THEN /\ stack' = [stack EXCEPT ![th] = Unwound(th, Depth(th))]
            /\ binds' = [binds EXCEPT ![th] = SubSeq(@, 1, Top(th).bindBase)]
            /\ open' = None
            /\ pstate' = [pstate EXCEPT ![k] = "aborting"]
            /\ UNCHANGED <<text, point, log, preempted, cut>>
       ELSE /\ text' = [text EXCEPT ![b] = new]
            /\ point' = [point EXCEPT ![b] = IF @ > Len(new) THEN Len(new) ELSE @]
            /\ log' = Tr(Append(log, Entry(th, IF o = "erase" THEN "erase"
                                               ELSE "edit", a, b)))
            /\ preempted' = (preempted \/ open \notin {None, Top(th).id})
            /\ cut' = TextMoved
            /\ IF PatchRunsHooks
               THEN /\ open' = OpenInto(AfterHook, Top(th).id)
                    /\ stack' = PushHook(th, 2, AfterHook)
                    /\ pstate' = [pstate EXCEPT ![k] = "published"]
               ELSE /\ open' = OpenAfter(th)
                    /\ stack' = Advanced(th)
                    /\ pstate' = [pstate EXCEPT ![k] = "finished"]
            /\ UNCHANGED binds
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, global, curbuf,
                   bufLeak>>
    /\ UNCHANGED <<wpc, wheap, wglobal, base, wlog, midSnap, results, awaited>>

MainPop(th) ==
    /\ Holds(th)
    /\ \/ PopHook(th) /\ UNCHANGED wvars
       \/ /\ PopTimer(th)
          /\ IF InPatch(th)
             THEN /\ pstate' = [pstate EXCEPT ![Top(th).id] =
                                  IF @ = "aborting" THEN "aborted"
                                  ELSE IF @ = "unwound" THEN "rejected"
                                  ELSE IF ~HonestAck \/ @ = "finished" THEN "applied"
                                  ELSE IF @ = "published" THEN "hookfailed"
                                  ELSE "failed"]
                  /\ UNCHANGED <<wpc, wheap, wglobal, base, wlog, midSnap,
                                 results, awaited, cut>>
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
    /\ \/ DrainPolicy = "none"
       \/ ~(CallbacksAllowed(th) /\ \E k \in Tasks : pstate[k] = "pending")
       \/ DrainPolicy = "batch" /\ sched.served >= Batch
    /\ WaitRunsDueTimers => ~(CallbacksAllowed(th) /\ armed # {})
    /\ FinishWait(th)
    /\ IF CurOp(th).arg = None
       THEN UNCHANGED wvars
       ELSE LET k == CurOp(th).arg IN
            /\ WDone(k)
            /\ results' = [results EXCEPT ![k] = base[k]]
            /\ awaited' = awaited \cup {k}
            /\ UNCHANGED <<wpc, wheap, wglobal, base, pstate, wlog, midSnap, cut>>

IsoFinished ==
    /\ started = done
    /\ \A k \in Tasks : wpc[k] = 0 \/ WDone(k)
    /\ UNCHANGED vars
    /\ UNCHANGED wvars

IsoStep ==
    \/ \E th \in Threads :
          \/ MainExec(th) \/ MainPop(th) \/ MainFinishWait(th)
          \/ MainEdit(th) \/ PatchBegin(th) \/ PatchPublish(th)
          \/ \E tm \in Timers : MainFire(th, tm)
          \/ \E k \in Tasks : BeginApply(th, k) \/ BeginReject(th, k)
          \/ RejectUnwind(th)
          \/ /\ \/ Yield(th) \/ Release(th) \/ Acquire(th)
                \/ FinishJoin(th) \/ EndThread(th)
                \/ Abandon(th) /\ ~InPatch(th)
             /\ UNCHANGED wvars
    \/ \E tm \in Timers : Arrive(tm) /\ UNCHANGED wvars
    \/ \E k \in Tasks : WorkerAct(k)
    \/ IsoFinished

Derived ==
    LET counting   == Stamp # "text"
        snapped(k) == /\ wpc'[k] # wpc[k]
                      /\ IF wpc[k] = 0 THEN SnapAtSpawn
                         ELSE /\ ~SnapAtSpawn
                              /\ wpc[k] <= Len(TaskProg[k])
                              /\ TaskProg[k][wpc[k]].op = "snap"
        taken(k)   == pstate[k] = "pending" /\ pstate'[k] \in {"applying", "rejecting"}
        began(k)   == pstate[k] = "pending" /\ pstate'[k] = "applying"
        queued(k)  == pstate[k] # "pending" /\ pstate'[k] = "pending"
        left       == \E th \in Threads :
                         /\ Depth(th) > 0 /\ Len(stack'[th]) = Depth(th)
                         /\ ~AtEnd(th) /\ CurOp(th).op = "wait"
                         /\ stack'[th][Depth(th)].pc # Top(th).pc
    IN
    /\ rev' = [buf  |-> IF counting /\ text' # text THEN rev.buf + 1 ELSE rev.buf,
               snap |-> [k \in Tasks |->
                           IF counting /\ snapped(k) THEN rev.buf ELSE rev.snap[k]],
               aba  |-> rev.aba \/ (counting /\ \E k \in Tasks :
                                        began(k) /\ rev.snap[k] # rev.buf),
               att  |-> [k \in Tasks |->
                           IF Trace /\ queued(k) THEN rev.att[k] + 1 ELSE rev.att[k]],
               pubs |-> rev.pubs \cup
                          {<<k, rev.att[k]>> : k \in {j \in Tasks :
                              pstate[j] = "applying" /\
                              pstate'[j] \in {"published", "finished"}}},
               clean |-> rev.clean \cup
                          {<<k, rev.att[k]>> : k \in {j \in Tasks :
                              pstate'[j] = "finished"}}]
    /\ sched' =
         [served |-> IF DrainPolicy # "batch" \/ left THEN 0
                     ELSE IF \E k \in Tasks : taken(k) THEN sched.served + 1
                     ELSE sched.served,
          queue  |-> IF ~Fifo THEN <<>>
                     ELSE LET kept == SelectSeq(sched.queue, LAMBDA k : ~taken(k))
                              new  == {k \in Tasks : queued(k)}
                          IN IF new = {} THEN kept
                             ELSE Append(kept, CHOOSE k \in new : TRUE)]

IsoNext == IsoStep /\ Derived

IsoSpec == IsoInit /\ [][IsoNext]_all

\* Fairness is asked of an action together with what it does to the
\* derived variables.
F(A) == A /\ Derived

\* The same, where the system does not simply stop while a step is possible.
FairIsoSpec == IsoSpec /\ WF_all(IsoNext)

\* Fairness for each proposal by itself.  Weak: it is settled if it can be
\* settled from some point on without interruption.  Strong: if it can be
\* settled again and again.
WeakSettleSpec   == FairIsoSpec /\ \A k \in Tasks : WF_all(F(Settle(k)))
StrongSettleSpec == FairIsoSpec /\ \A k \in Tasks : SF_all(F(Settle(k)))

\* A worker that can step again and again does step.  It needs the strong
\* form because a snapshot can be taken only while the main isolate is
\* between runs of Lisp.
FairWorkers == \A k \in Tasks : SF_all(F(WorkerAct(k)))
WorkerSpec == FairIsoSpec /\ FairWorkers
RetrySpec  == StrongSettleSpec /\ FairWorkers

\* Fairness for the main isolate leaving a wait and for each timer.
LeaveWait  == \E th \in Threads : MainFinishWait(th)
RunTimer(tm) == \E th \in Threads : MainFire(th, tm)
LoopWeakSpec ==
    WorkerSpec /\ WF_all(F(LeaveWait)) /\ \A tm \in Timers : WF_all(F(RunTimer(tm)))
LoopStrongSpec ==
    WorkerSpec /\ SF_all(F(LeaveWait)) /\ \A tm \in Timers : SF_all(F(RunTimer(tm)))
LoopStrongSettleSpec ==
    LoopStrongSpec /\ \A k \in Tasks : SF_all(F(Settle(k)))

-----------------------------------------------------------------------------
(***************************************************************************)
(* The compatibility claim.  What the main isolate does, seen without the  *)
(* workers, is something the serialized reference does: a proposal is to   *)
(* GNU Lisp an external callback (process output, say) that came due when  *)
(* it was submitted and ran inside a wait.  A rejected one ran and was cut  *)
(* short before it did anything.  A task that retries is a callback that   *)
(* comes due again.                                                        *)
(***************************************************************************)
B == INSTANCE Baseline WITH
        Timers    <- Timers \cup Tasks,
        External  <- External \cup Tasks,
        Fallible  <- Fallible \cup Tasks,
        Recurring <- Recurring \cup Tasks,
        TimerProg <- [x \in Timers \cup Tasks |->
                        IF x \in Tasks THEN PatchProg(x) ELSE TimerProg[x]],
        armed     <- armed \cup {k \in Tasks : pstate[k] = "pending"}

RefinesBaseline == B!Spec

\* A worker's snapshot is of a state some GNU Lisp could have observed.
SnapshotsConsistent == ~midSnap

\* When task-await has returned, the task's proposal is no longer in doubt.
AwaitedTaskSettled ==
    \A k \in awaited : pstate[k] \in Settled \cup {"none"}

\* Refinement is a safety property and the reference lets a wait skip what
\* is due, so it holds of a main isolate that never applies anything.  This
\* is the property that does not.
Settles ==
    \A k \in Tasks :
        (pstate[k] = "pending") ~> (pstate[k] \in Settled)

\* The text check never accepted a proposal the counter would have refused.
NoABA == ~rev.aba

\* "Applied" is said only of a proposal whose hooks returned.
\* It is said of this attempt, not of the task.
AppliedMeansComplete ==
    \A k \in Tasks : pstate[k] = "applied" => <<k, rev.att[k]>> \in rev.clean

\* The weaker check: some attempt of the task completed.
AppliedMeansCompleteByTask ==
    \A k \in Tasks : pstate[k] = "applied" => \E p \in rev.clean : p[1] = k

\* A task that stands for one logical operation changes the text once,
\* however many attempts it makes.
OnePublication ==
    \A k \in Tasks : Cardinality({p \in rev.pubs : p[1] = k}) <= 1

\* A task that keeps trying gets its change in.
EventuallyApplied ==
    \A k \in Tasks : (wpc[k] > 0) ~> (pstate[k] = "applied")

\* Timers that are due run.
TimersRun == \A tm \in Timers : (tm \in armed) ~> (tm \notin armed)

\* What a task starts from is one moment of its parent: there was a state
\* of the main isolate with both the Lisp values the task was given and the
\* buffer text it snapshotted.
CoherentCut == \A k \in Tasks : cut[k] # "torn"

=============================================================================
