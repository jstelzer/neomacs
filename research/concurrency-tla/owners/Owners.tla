------------------------------- MODULE Owners -------------------------------
(***************************************************************************)
(* Policy C of jstelzer/neomacs#3: a single writer per resource.           *)
(*                                                                         *)
(* Two domains run Lisp at once, each under its own lock.  The main domain *)
(* is the Baseline, unchanged, and owns the Baseline's buffers.  The peer  *)
(* domain is a small machine of the same kind (runs of operations between  *)
(* waits) and owns one buffer of its own, ptext.  Only an owner changes    *)
(* its buffer.                                                             *)
(*                                                                         *)
(* An operation on the other domain's buffer is one of two things:         *)
(*   a request: the owner does it, on its own stack, and the asker blocks  *)
(*              until it has;                                              *)
(*   a lease:   the asker takes the buffer for the rest of its run and     *)
(*              acts on it directly.                                       *)
(* What the policy leaves open is a constant.                              *)
(*                                                                         *)
(* The model is not symmetric: only the main domain is checked against the *)
(* reference.  What is shown for it is taken to hold for the peer by the   *)
(* same argument, not by TLC.                                              *)
(***************************************************************************)
EXTENDS Baseline

CONSTANTS
    PeerProg,       \* Seq(Op): edit, wait, xedit, xread, lease, xwrite
    PeerReqProg,    \* Seq(Op): what the main domain runs to serve a peer xedit
    RQ,             \* the name the peer's requests go by in the main domain
    \* Open: may a domain that is blocked on its own request serve one?
    ServeWhileBlocked,
    \* Negative control: the peer serves a request in the middle of a run.
    ServeAnywhere

VARIABLES
    ppc,        \* the peer's program counter
    ptext,      \* the peer's buffer
    popen,      \* the peer is in a run with no wait in it
    prun, mrun, \* how many waits each domain has finished: names its runs
    preq,       \* the peer's request to main: "none" | "pending" | "serving" | "done"
    mreq,       \* main's request to the peer: "none" | "pending" | "done"
    lease,      \* "none" | "main" (holds ptext) | "peer" (holds main's buffer)
    xlog,       \* what each domain read of the other's buffer
    ppreempted  \* history: the peer served a request in the middle of a run

ovars == <<ppc, ptext, popen, prun, mrun, preq, mreq, lease, xlog, ppreempted>>

X(kind, tok) == Op("nop", [x |-> kind, tok |-> tok])

PLive == ppc \in 1..Len(PeerProg)
PDone == ppc > Len(PeerProg)
PCur  == PeerProg[ppc]
PNextOpen == ppc + 1 <= Len(PeerProg) /\ PeerProg[ppc + 1].op # "wait"
PeerIdle == IF PDone THEN TRUE ELSE PCur.op = "wait"
PeerBlocked == PLive /\ PCur.op \in {"xedit", "xread"} /\ preq # "none"
PeerCanServe ==
    IF ServeAnywhere \/ PeerIdle THEN TRUE
    ELSE ServeWhileBlocked /\ PeerBlocked

OInit ==
    /\ Init
    /\ ppc = 1 /\ ptext = <<>> /\ popen = FALSE
    /\ prun = 0 /\ mrun = 0
    /\ preq = "none" /\ mreq = "none" /\ lease = "none"
    /\ xlog = <<>> /\ ppreempted = FALSE

-----------------------------------------------------------------------------
(* The peer domain. *)

PeerEdit ==
    /\ PLive /\ PCur.op = "edit"
    /\ lease # "main"
    /\ ptext' = Append(ptext, PCur.arg)
    /\ popen' = PNextOpen
    /\ ppc' = ppc + 1
    /\ UNCHANGED <<prun, mrun, preq, mreq, lease, xlog, ppreempted>>
    /\ UNCHANGED vars

PeerFinishWait ==
    /\ PLive /\ PCur.op = "wait"
    /\ ppc' = ppc + 1
    /\ prun' = prun + 1
    /\ popen' = PNextOpen
    /\ UNCHANGED <<ptext, mrun, preq, mreq, lease, xlog, ppreempted>>
    /\ UNCHANGED vars

\* The peer's run has ended: what it leased goes back.
PeerRelease ==
    /\ lease = "peer" /\ ~popen
    /\ lease' = "none"
    /\ UNCHANGED <<ppc, ptext, popen, prun, mrun, preq, mreq, xlog, ppreempted>>
    /\ UNCHANGED vars

PeerAsk ==
    /\ PLive /\ PCur.op \in {"xedit", "xread"}
    /\ preq = "none"
    /\ preq' = "pending"
    /\ UNCHANGED <<ppc, ptext, popen, prun, mrun, mreq, lease, xlog, ppreempted>>
    /\ UNCHANGED vars

PeerResume ==
    /\ PLive /\ PCur.op \in {"xedit", "xread"}
    /\ preq = "done"
    /\ preq' = "none"
    /\ popen' = PNextOpen
    /\ ppc' = ppc + 1
    /\ UNCHANGED <<ptext, prun, mrun, mreq, lease, xlog, ppreempted>>
    /\ UNCHANGED vars

\* The peer takes the main domain's buffer when no main run is using it.
PeerLease ==
    /\ PLive /\ PCur.op = "lease"
    /\ lease = "none" /\ open = None
    /\ lease' = "peer"
    /\ popen' = PNextOpen
    /\ ppc' = ppc + 1
    /\ UNCHANGED <<ptext, prun, mrun, preq, mreq, xlog, ppreempted>>
    /\ UNCHANGED vars

\* Holding the lease, the peer changes the main domain's text itself.  The
\* buffer's change hooks are the main domain's Lisp and do not run.
PeerWrite ==
    /\ PLive /\ PCur.op = "xwrite"
    /\ lease = "peer"
    /\ text' = [text EXCEPT ![InitBuffer] = Append(@, PCur.arg)]
    /\ log' = Tr(Append(log, [actor |-> "peer", thread |-> "peer", kind |-> "edit",
                              val |-> PCur.arg, aux |-> InitBuffer]))
    /\ popen' = PNextOpen
    /\ ppc' = ppc + 1
    /\ UNCHANGED <<ptext, prun, mrun, preq, mreq, lease, xlog, ppreempted>>
    /\ UNCHANGED <<stack, running, started, done, armed, arrived, heap, binds,
                   global, curbuf, point, open, preempted, bufLeak>>

\* The peer does what the main domain asked of its buffer.
PeerServe ==
    /\ mreq = "pending"
    /\ PeerCanServe
    \* The asking code is the main thread's command, which may by now lie
    \* under a request it is serving.
    /\ LET f == stack[MainThread][1]
           r == f.prog[f.pc].arg
       IN
       /\ ptext' = IF r.x = "xedit" THEN Append(ptext, r.tok) ELSE ptext
       /\ xlog' = IF r.x = "xread"
                  THEN Append(xlog, [who |-> "main", run |-> mrun, val |-> ptext])
                  ELSE xlog
    /\ mreq' = "done"
    /\ ppreempted' = (ppreempted \/ popen)
    /\ UNCHANGED <<ppc, popen, prun, mrun, preq, lease>>
    /\ UNCHANGED vars

-----------------------------------------------------------------------------
(* The main domain: the Baseline's own steps, plus the boundary. *)

InServe(th) == Top(th).kind = "timer" /\ Top(th).id = RQ
Asking(th) == Holds(th) /\ ~AtEnd(th) /\ CurOp(th).op = "nop"

\* Every "nop" in this module is an operation on the peer's buffer.
MainAsk(th) ==
    /\ Asking(th)
    /\ CurOp(th).arg.x \in {"xedit", "xread"}
    /\ lease # "main"
    /\ mreq = "none"
    /\ mreq' = "pending"
    /\ UNCHANGED <<ppc, ptext, popen, prun, mrun, preq, lease, xlog, ppreempted>>
    /\ UNCHANGED vars

MainCross(th) ==
    /\ Asking(th)
    /\ LET r == CurOp(th).arg IN
       \/ /\ r.x \in {"xedit", "xread"} /\ lease # "main"
          /\ mreq = "done"
          /\ mreq' = "none"
          /\ UNCHANGED <<ptext, lease, xlog>>
       \* Under a lease the main domain acts on the peer's buffer itself.
       \/ /\ r.x \in {"xedit", "xread"} /\ lease = "main"
          /\ ptext' = IF r.x = "xedit" THEN Append(ptext, r.tok) ELSE ptext
          /\ xlog' = IF r.x = "xread"
                     THEN Append(xlog, [who |-> "main", run |-> mrun, val |-> ptext])
                     ELSE xlog
          /\ UNCHANGED <<mreq, lease>>
       \* It takes the peer's buffer when no peer run is using it.
       \/ /\ r.x = "lease"
          /\ lease = "none" /\ ~popen
          /\ lease' = "main"
          /\ UNCHANGED <<ptext, mreq, xlog>>
    /\ Exec(th)
    /\ UNCHANGED <<ppc, popen, prun, mrun, preq, ppreempted>>

MainRelease ==
    /\ lease = "main" /\ open = None
    /\ lease' = "none"
    /\ UNCHANGED <<ppc, ptext, popen, prun, mrun, preq, mreq, xlog, ppreempted>>
    /\ UNCHANGED vars

\* The main domain takes up the peer's request, as it would a timer: inside
\* a wait, on the stack of the Lisp that is waiting.
BeginServe(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ preq = "pending"
    /\ lease # "peer"
    /\ \/ CurOp(th).op = "wait"
       \/ ServeWhileBlocked /\ CurOp(th).op = "nop" /\ mreq = "pending"
    /\ preq' = "serving"
    /\ xlog' = IF PCur.op = "xread"
               THEN Append(xlog, [who |-> "peer", run |-> prun,
                                  val |-> text[InitBuffer]])
               ELSE xlog
    /\ stack' = [stack EXCEPT ![th] =
                   Append(@, Frame("timer", RQ, PeerReqProg, curbuf[th],
                                   Len(binds[th])))]
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, text, point, log, open, preempted, bufLeak>>
    /\ UNCHANGED <<ppc, ptext, popen, prun, mrun, mreq, lease, ppreempted>>

MainPop(th) ==
    /\ Holds(th)
    /\ \/ PopHook(th) /\ UNCHANGED ovars
       \/ /\ PopTimer(th)
          /\ IF InServe(th)
             THEN /\ preq' = "done"
                  /\ UNCHANGED <<ppc, ptext, popen, prun, mrun, mreq, lease, xlog,
                                 ppreempted>>
             ELSE UNCHANGED ovars

\* The last wait of a thread stands for the command loop: it does not end
\* while the peer still has work.
MainFinishWait(th) ==
    /\ Holds(th) /\ ~AtEnd(th) /\ CurOp(th).op = "wait"
    /\ (Top(th).kind = "thread" /\ Top(th).pc = Len(Top(th).prog)) => PDone
    /\ FinishWait(th)
    /\ mrun' = mrun + 1
    /\ UNCHANGED <<ppc, ptext, popen, prun, preq, mreq, lease, xlog, ppreempted>>

\* The main domain's own edits wait while the peer holds its buffer.
MainEdit(th) ==
    /\ lease # "peer"
    /\ \/ EditBegin(th) \/ EditPublish(th) \/ EditEnd(th)
    /\ UNCHANGED ovars

MainExec(th) ==
    /\ Holds(th) /\ ~AtEnd(th)
    /\ CurOp(th).op # "nop"
    /\ Exec(th)
    /\ UNCHANGED ovars

OFinished ==
    /\ started = done /\ PDone
    /\ UNCHANGED vars /\ UNCHANGED ovars

ONext ==
    \/ \E th \in Threads :
          \/ MainExec(th) \/ MainEdit(th) \/ MainPop(th) \/ MainFinishWait(th)
          \/ MainAsk(th) \/ MainCross(th) \/ BeginServe(th)
          \/ /\ \/ Yield(th) \/ Release(th) \/ Acquire(th)
                \/ FinishJoin(th) \/ EndThread(th)
                \/ \E tm \in Timers : FireTimer(th, tm)
             /\ UNCHANGED ovars
    \/ \E tm \in Timers : Arrive(tm) /\ UNCHANGED ovars
    \/ PeerEdit \/ PeerFinishWait \/ PeerRelease \/ PeerAsk \/ PeerResume
    \/ PeerLease \/ PeerWrite \/ PeerServe
    \/ MainRelease
    \/ OFinished

OSpec == OInit /\ [][ONext]_<<vars, ovars>>

-----------------------------------------------------------------------------
(***************************************************************************)
(* The local compatibility claim: with the peer hidden, the main domain    *)
(* does what the serialized reference does.  A request from the peer is an *)
(* external callback that ran inside a wait; the main domain's own         *)
(* operation on the peer's buffer is Lisp with no effect it can see.       *)
(***************************************************************************)
B == INSTANCE Baseline WITH
        Timers    <- Timers \cup {RQ},
        External  <- External \cup {RQ},
        Recurring <- Recurring \cup {RQ},
        TimerProg <- [x \in Timers \cup {RQ} |->
                        IF x = RQ THEN PeerReqProg ELSE TimerProg[x]],
        armed     <- armed \cup (IF preq = "pending" THEN {RQ} ELSE {})

RefinesBaseline == B!Spec

\* What the local claim cannot see: within one run, a domain that reads the
\* other's buffer twice reads the same text.  In GNU nothing changes under
\* a run that does not wait.
RepeatableReads ==
    \A i, j \in 1..Len(xlog) :
        (xlog[i].who = xlog[j].who /\ xlog[i].run = xlog[j].run)
            => xlog[i].val = xlog[j].val

PeerRunsIsolated == ~ppreempted

=============================================================================
