------------------------------- MODULE Owners -------------------------------
(***************************************************************************)
(* Policy C of jstelzer/neomacs#3: a single writer per resource.           *)
(*                                                                         *)
(* Two domains run Lisp at once, each under its own lock.  The main domain *)
(* is the Baseline, unchanged, and owns the Baseline's buffers.  The peer  *)
(* domain is a small machine of the same kind (runs of operations between  *)
(* waits) and owns one buffer of its own, ptext.  Only an owner changes    *)
(* its buffer.  Shared cells (a global variable, a cons both can reach)    *)
(* belong to neither.                                                      *)
(*                                                                         *)
(* An operation on the other domain's buffer is one of two things:         *)
(*   a request: the owner does it, on its own stack, and the asker blocks  *)
(*              until it has;                                              *)
(*   a lease:   the asker takes the buffer for the rest of its run and     *)
(*              acts on it directly.                                       *)
(* A shared cell is either used freely or locked by its first use in a run *)
(* until the run ends.  What the policy leaves open is a constant.         *)
(*                                                                         *)
(* The model is not symmetric.  The main domain has the whole Baseline     *)
(* (hooks, bindings, errors); the peer has none of it.  What is shown for  *)
(* the main domain as owner is not shown for the peer as owner.            *)
(***************************************************************************)
EXTENDS Baseline

CONSTANTS
    PeerProg,       \* Seq(Op): edit, wait, loop, xedit, xread, editlast, lease,
                    \*          xwrite, cset, cread
    PeerReqProg,    \* Seq(Op): what the main domain runs to serve a peer xedit
    RQ,             \* the name the peer's requests go by in the main domain
    Cells, CellInit,
    \* Open: may a domain that is blocked on its own request serve one?
    ServeWhileBlocked,
    \* Negative control: the peer serves a request in the middle of a run.
    ServeAnywhere,
    \* Open: "free": a shared cell is read and written with no control.
    \* "lock": its first use in a run takes it until the run ends.
    CellPolicy,
    \* Open: what the peer does when a cell it needs is taken.  "block": wait
    \* for it.  "retry": give up what it holds and start its run again, at
    \* most MaxRetry times.  "reject": abandon the rest of the run.
    PeerOnConflict, MaxRetry,
    \* Open: whether a wait may end while a request from the peer is pending.
    OwnDrain

VARIABLES
    \* the peer
    ppc, ptext, popen,
    prun,       \* how many waits it has finished: names its runs
    plast,      \* what its last read of the main buffer ended with
    prunStart,  \* where its present run began
    pretries, prejected,
    \* the boundary
    preq,       \* the peer's request to main: "none" | "pending" | "serving" |
                \* "published" | "finished" | "done"
    pres,       \* what the peer was told: "none" | "applied" | "failed" | "hookfailed"
    mreq,       \* main's request to the peer: "none" | "pending" | "done"
    lease,      \* "none" | "main" (holds ptext) | "peer" (holds main's buffer)
    cell,       \* [Cells -> value]
    holder,     \* [Cells -> "none" | "main" | "peer"]
    xlog,       \* what each domain read of the other's buffer or of a cell
    mrun,
    ppreempted  \* history: the peer served a request in the middle of a run

pvars == <<ppc, ptext, popen, prun, plast, prunStart, pretries, prejected>>
xvars == <<preq, pres, mreq, lease, cell, holder, xlog, mrun, ppreempted>>
ovars == <<pvars, xvars>>

X(kind, tok) == Op("nop", [x |-> kind, tok |-> tok])
CSet(c, v) == [c |-> c, v |-> v]

PLive == ppc \in 1..Len(PeerProg)
PDone == ppc > Len(PeerProg)
PCur  == PeerProg[ppc]
PNextOpen == ppc + 1 <= Len(PeerProg) /\ PeerProg[ppc + 1].op # "wait"
PeerIdle == IF PDone THEN TRUE ELSE PCur.op = "wait"
PeerBlocked == PLive /\ PCur.op \in {"xedit", "xread"} /\ preq # "none"
PeerCanServe ==
    IF ServeAnywhere \/ PeerIdle THEN TRUE
    ELSE ServeWhileBlocked /\ PeerBlocked

Last(seq) == IF seq = <<>> THEN "empty" ELSE seq[Len(seq)]
Count1(n) == IF Trace THEN n + 1 ELSE n
MainHolds == lease = "main" \/ \E c \in Cells : holder[c] = "main"
PeerHolds == lease = "peer" \/ \E c \in Cells : holder[c] = "peer"
\* A domain gives back what it took before it runs any more Lisp.
MainMustRelease == open = None /\ MainHolds
Freed(who) == [c \in Cells |-> IF holder[c] = who THEN "none" ELSE holder[c]]

OInit ==
    /\ Init
    /\ ppc = 1 /\ ptext = <<>> /\ popen = FALSE /\ prun = 0
    /\ plast = "empty" /\ prunStart = 1 /\ pretries = 0 /\ prejected = FALSE
    /\ preq = "none" /\ pres = "none" /\ mreq = "none" /\ lease = "none"
    /\ cell = [c \in Cells |-> CellInit]
    /\ holder = [c \in Cells |-> "none"]
    /\ xlog = <<>> /\ mrun = 0 /\ ppreempted = FALSE

-----------------------------------------------------------------------------
(* The peer domain. *)

PStep(pc, txt, opn) ==
    /\ ppc' = pc /\ ptext' = txt /\ popen' = opn

PeerEdit ==
    /\ PLive /\ PCur.op \in {"edit", "editlast"}
    /\ lease # "main"
    /\ PStep(ppc + 1,
             Append(ptext, IF PCur.op = "edit" THEN PCur.arg ELSE plast),
             PNextOpen)
    /\ UNCHANGED <<prun, plast, prunStart, pretries, prejected>>
    /\ UNCHANGED xvars /\ UNCHANGED vars

PeerFinishWait ==
    /\ PLive /\ PCur.op = "wait"
    /\ ~PeerHolds
    /\ PStep(ppc + 1, ptext, PNextOpen)
    /\ prun' = Count1(prun)
    /\ prunStart' = ppc + 1
    /\ pretries' = 0
    /\ UNCHANGED <<plast, prejected>>
    /\ UNCHANGED xvars /\ UNCHANGED vars

PeerLoop ==
    /\ PLive /\ PCur.op = "loop"
    /\ PStep(PCur.arg, ptext, PeerProg[PCur.arg].op # "wait")
    /\ UNCHANGED <<prun, plast, prunStart, pretries, prejected>>
    /\ UNCHANGED xvars /\ UNCHANGED vars

\* The peer's run has ended: what it took goes back.
PeerRelease ==
    /\ PeerHolds /\ ~popen
    /\ lease' = IF lease = "peer" THEN "none" ELSE lease
    /\ holder' = Freed("peer")
    /\ UNCHANGED <<preq, pres, mreq, cell, xlog, mrun, ppreempted>>
    /\ UNCHANGED pvars /\ UNCHANGED vars

PeerAsk ==
    /\ PLive /\ PCur.op \in {"xedit", "xread"}
    /\ lease # "peer"
    /\ preq = "none"
    /\ preq' = "pending"
    /\ UNCHANGED <<pres, mreq, lease, cell, holder, xlog, mrun, ppreempted>>
    /\ UNCHANGED pvars /\ UNCHANGED vars

PeerResume ==
    /\ PLive /\ PCur.op \in {"xedit", "xread"}
    /\ preq = "done"
    /\ preq' = "none"
    /\ PStep(ppc + 1, ptext, PNextOpen)
    /\ UNCHANGED <<prun, plast, prunStart, pretries, prejected>>
    /\ UNCHANGED <<pres, mreq, lease, cell, holder, xlog, mrun, ppreempted>>
    /\ UNCHANGED vars

\* The peer takes the main domain's buffer when no main run is using it.
PeerLease ==
    /\ PLive /\ PCur.op = "lease"
    /\ lease = "none" /\ open = None
    /\ lease' = "peer"
    /\ PStep(ppc + 1, ptext, PNextOpen)
    /\ UNCHANGED <<prun, plast, prunStart, pretries, prejected>>
    /\ UNCHANGED <<preq, pres, mreq, cell, holder, xlog, mrun, ppreempted>>
    /\ UNCHANGED vars

\* Holding the lease, the peer reads the main domain's text itself.
PeerDirectRead ==
    /\ PLive /\ PCur.op = "xread"
    /\ lease = "peer"
    /\ xlog' = Tr(Append(xlog, [who |-> "peer", run |-> prun,
                                val |-> text[InitBuffer]]))
    /\ plast' = Last(text[InitBuffer])
    /\ PStep(ppc + 1, ptext, PNextOpen)
    /\ UNCHANGED <<prun, prunStart, pretries, prejected>>
    /\ UNCHANGED <<preq, pres, mreq, lease, cell, holder, mrun, ppreempted>>
    /\ UNCHANGED vars

\* Holding the lease, the peer changes the main domain's text itself.  The
\* buffer's change hooks are the main domain's Lisp and do not run.
PeerWrite ==
    /\ PLive /\ PCur.op = "xwrite"
    /\ lease = "peer"
    /\ text' = [text EXCEPT ![InitBuffer] = Append(@, PCur.arg)]
    /\ log' = Tr(Append(log, [actor |-> "peer", thread |-> "peer", kind |-> "edit",
                              val |-> PCur.arg, aux |-> InitBuffer]))
    /\ PStep(ppc + 1, ptext, PNextOpen)
    /\ UNCHANGED <<prun, plast, prunStart, pretries, prejected>>
    /\ UNCHANGED xvars
    /\ UNCHANGED <<stack, running, started, done, armed, arrived, heap, binds,
                   global, curbuf, point, open, preempted, bufLeak>>

\* The peer uses a shared cell.
PeerCell ==
    /\ PLive /\ PCur.op \in {"cset", "cread"}
    /\ LET c == IF PCur.op = "cset" THEN PCur.arg.c ELSE PCur.arg
           taken == CellPolicy = "lock" /\ holder[c] = "main"
       IN
       IF ~taken
       THEN /\ cell' = IF PCur.op = "cset" THEN [cell EXCEPT ![c] = PCur.arg.v] ELSE cell
            /\ xlog' = IF PCur.op = "cread"
                       THEN Tr(Append(xlog, [who |-> "peer", run |-> prun, val |-> cell[c]]))
                       ELSE xlog
            /\ holder' = IF CellPolicy = "lock" THEN [holder EXCEPT ![c] = "peer"] ELSE holder
            /\ PStep(ppc + 1, ptext, PNextOpen)
            /\ UNCHANGED <<prun, plast, prunStart, pretries, prejected>>
       ELSE \/ /\ PeerOnConflict = "retry" /\ pretries < MaxRetry
               /\ PStep(prunStart, ptext, PeerProg[prunStart].op # "wait")
               /\ pretries' = pretries + 1
               /\ holder' = Freed("peer")
               /\ UNCHANGED <<cell, xlog, prun, plast, prunStart, prejected>>
            \/ /\ PeerOnConflict = "reject"
               /\ LET rest == {i \in ppc..Len(PeerProg) : PeerProg[i].op = "wait"}
                      to   == IF rest = {} THEN Len(PeerProg) + 1
                              ELSE CHOOSE i \in rest : \A j \in rest : i <= j
                  IN PStep(to, ptext, FALSE)
               /\ prejected' = TRUE
               /\ holder' = Freed("peer")
               /\ UNCHANGED <<cell, xlog, prun, plast, prunStart, pretries>>
    /\ UNCHANGED <<preq, pres, mreq, lease, mrun, ppreempted>>
    /\ UNCHANGED vars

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
                  THEN Tr(Append(xlog, [who |-> "main", run |-> mrun, val |-> ptext]))
                  ELSE xlog
    /\ mreq' = "done"
    /\ ppreempted' = (ppreempted \/ popen)
    /\ UNCHANGED <<ppc, popen, prun, plast, prunStart, pretries, prejected>>
    /\ UNCHANGED <<preq, pres, lease, cell, holder, mrun>>
    /\ UNCHANGED vars

PeerStep ==
    \/ PeerEdit \/ PeerFinishWait \/ PeerLoop \/ PeerRelease \/ PeerAsk
    \/ PeerResume \/ PeerLease \/ PeerDirectRead \/ PeerWrite \/ PeerCell
    \/ PeerServe

-----------------------------------------------------------------------------
(* The main domain: the Baseline's own steps, plus the boundary. *)

InServe(th) == Top(th).kind = "timer" /\ Top(th).id = RQ
Asking(th) == Holds(th) /\ ~AtEnd(th) /\ CurOp(th).op = "nop"

\* Every "nop" in this module is an operation outside the main domain.
MainAsk(th) ==
    /\ Asking(th) /\ ~MainMustRelease
    /\ CurOp(th).arg.x \in {"xedit", "xread"}
    /\ lease # "main"
    /\ mreq = "none"
    /\ mreq' = "pending"
    /\ UNCHANGED <<preq, pres, lease, cell, holder, xlog, mrun, ppreempted>>
    /\ UNCHANGED pvars /\ UNCHANGED vars

MainCross(th) ==
    /\ Asking(th) /\ ~MainMustRelease
    /\ LET r == CurOp(th).arg IN
       \/ /\ r.x \in {"xedit", "xread"} /\ lease # "main"
          /\ mreq = "done"
          /\ mreq' = "none"
          /\ UNCHANGED <<ptext, lease, cell, holder, xlog>>
       \* Under a lease the main domain acts on the peer's buffer itself.
       \/ /\ r.x \in {"xedit", "xread"} /\ lease = "main"
          /\ ptext' = IF r.x = "xedit" THEN Append(ptext, r.tok) ELSE ptext
          /\ xlog' = IF r.x = "xread"
                     THEN Tr(Append(xlog, [who |-> "main", run |-> mrun, val |-> ptext]))
                     ELSE xlog
          /\ UNCHANGED <<mreq, lease, cell, holder>>
       \* It takes the peer's buffer when no peer run is using it.
       \/ /\ r.x = "lease"
          /\ lease = "none" /\ ~popen
          /\ lease' = "main"
          /\ UNCHANGED <<ptext, mreq, cell, holder, xlog>>
       \* A shared cell.
       \/ /\ r.x \in {"cset", "cread"}
          /\ LET c == IF r.x = "cset" THEN r.tok.c ELSE r.tok IN
             /\ CellPolicy = "lock" => holder[c] # "peer"
             /\ cell' = IF r.x = "cset" THEN [cell EXCEPT ![c] = r.tok.v] ELSE cell
             /\ xlog' = IF r.x = "cread"
                        THEN Tr(Append(xlog, [who |-> "main", run |-> mrun, val |-> cell[c]]))
                        ELSE xlog
             /\ holder' = IF CellPolicy = "lock" THEN [holder EXCEPT ![c] = "main"]
                          ELSE holder
          /\ UNCHANGED <<ptext, mreq, lease>>
    /\ Exec(th)
    /\ UNCHANGED <<ppc, popen, prun, plast, prunStart, pretries, prejected>>
    /\ UNCHANGED <<preq, pres, mrun, ppreempted>>

MainRelease ==
    /\ MainMustRelease
    /\ lease' = IF lease = "main" THEN "none" ELSE lease
    /\ holder' = Freed("main")
    /\ UNCHANGED <<preq, pres, mreq, cell, xlog, mrun, ppreempted>>
    /\ UNCHANGED pvars /\ UNCHANGED vars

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
               THEN Tr(Append(xlog, [who |-> "peer", run |-> prun,
                                     val |-> text[InitBuffer]]))
               ELSE xlog
    /\ plast' = IF PCur.op = "xread" THEN Last(text[InitBuffer]) ELSE plast
    /\ stack' = [stack EXCEPT ![th] =
                   Append(@, Frame("timer", RQ, PeerReqProg, curbuf[th],
                                   Len(binds[th])))]
    /\ UNCHANGED <<running, started, done, armed, arrived, heap, binds, global,
                   curbuf, text, point, log, open, preempted, bufLeak>>
    /\ UNCHANGED <<ppc, ptext, popen, prun, prunStart, pretries, prejected>>
    /\ UNCHANGED <<pres, mreq, lease, cell, holder, mrun, ppreempted>>

\* When the request has run, the peer is told what became of it: the text
\* changed and the hooks returned, the text changed and a hook failed, or
\* the text did not change.
MainPop(th) ==
    /\ Holds(th)
    /\ \/ PopHook(th) /\ UNCHANGED ovars
       \/ /\ PopTimer(th)
          /\ IF InServe(th)
             THEN /\ preq' = "done"
                  /\ pres' = IF PeerReqProg = <<>> \/ preq = "finished" THEN "applied"
                             ELSE IF preq = "published" THEN "hookfailed"
                             ELSE "failed"
                  /\ UNCHANGED <<mreq, lease, cell, holder, xlog, mrun, ppreempted>>
                  /\ UNCHANGED pvars
             ELSE UNCHANGED ovars

\* The last wait of a thread stands for the command loop: it does not end
\* while the peer still has work.
MainFinishWait(th) ==
    /\ Holds(th) /\ ~AtEnd(th) /\ CurOp(th).op = "wait"
    /\ ~MainMustRelease
    /\ (Top(th).kind = "thread" /\ Top(th).pc = Len(Top(th).prog)) => PDone
    /\ OwnDrain => preq # "pending"
    /\ FinishWait(th)
    /\ mrun' = Count1(mrun)
    /\ UNCHANGED <<preq, pres, mreq, lease, cell, holder, xlog, ppreempted>>
    /\ UNCHANGED pvars

\* The main domain's edits wait while the peer holds its buffer.
MainEdit(th) ==
    /\ lease # "peer" /\ ~MainMustRelease
    /\ Holds(th) /\ ~AtEnd(th)
    /\ \/ EditBegin(th) /\ UNCHANGED ovars
       \/ /\ EditPublish(th)
          /\ preq' = IF InServe(th) THEN "published" ELSE preq
          /\ UNCHANGED <<pres, mreq, lease, cell, holder, xlog, mrun, ppreempted>>
          /\ UNCHANGED pvars
       \/ /\ EditEnd(th)
          /\ preq' = IF InServe(th) THEN "finished" ELSE preq
          /\ UNCHANGED <<pres, mreq, lease, cell, holder, xlog, mrun, ppreempted>>
          /\ UNCHANGED pvars

MainExec(th) ==
    /\ Holds(th) /\ ~AtEnd(th) /\ ~MainMustRelease
    /\ CurOp(th).op # "nop"
    /\ Exec(th)
    /\ UNCHANGED ovars

OFinished ==
    /\ started = done /\ PDone
    /\ UNCHANGED vars /\ UNCHANGED ovars

Serve == \E th \in Threads : BeginServe(th)
LeaveWait == \E th \in Threads : MainFinishWait(th)

ONext ==
    \/ \E th \in Threads :
          \/ MainExec(th) \/ MainEdit(th) \/ MainPop(th) \/ MainFinishWait(th)
          \/ MainAsk(th) \/ MainCross(th) \/ BeginServe(th)
          \/ /\ \/ Yield(th) \/ Release(th) \/ Acquire(th)
                \/ FinishJoin(th) \/ EndThread(th)
                \/ \E tm \in Timers : FireTimer(th, tm)
             /\ UNCHANGED ovars
    \/ \E tm \in Timers : Arrive(tm) /\ UNCHANGED ovars
    \/ PeerStep
    \/ MainRelease
    \/ OFinished

all == <<vars, ovars>>
OSpec == OInit /\ [][ONext]_all

\* Neither domain simply stops, and the peer steps when it can.
OFair == OSpec /\ WF_all(ONext) /\ WF_all(PeerStep)
OWeakSpec   == OFair /\ WF_all(Serve) /\ WF_all(LeaveWait)
OStrongSpec == OFair /\ SF_all(Serve) /\ SF_all(LeaveWait)

-----------------------------------------------------------------------------
(***************************************************************************)
(* The local compatibility claim: with the peer hidden, the main domain    *)
(* does what the serialized reference does.  A request from the peer is an *)
(* external callback that ran inside a wait; the main domain's own         *)
(* operation outside itself is Lisp with no effect it can see.             *)
(***************************************************************************)
B == INSTANCE Baseline WITH
        Timers    <- Timers \cup {RQ},
        External  <- External \cup {RQ},
        Recurring <- Recurring \cup {RQ},
        TimerProg <- [x \in Timers \cup {RQ} |->
                        IF x = RQ THEN PeerReqProg ELSE TimerProg[x]],
        armed     <- armed \cup (IF preq = "pending" THEN {RQ} ELSE {})

RefinesBaseline == B!Spec

\* Within one run, a domain that reads the same thing twice reads the same.
RepeatableReads ==
    \A i, j \in 1..Len(xlog) :
        (xlog[i].who = xlog[j].who /\ xlog[i].run = xlog[j].run)
            => xlog[i].val = xlog[j].val

PeerRunsIsolated == ~ppreempted
NoRejectedAccess == ~prejected

(***************************************************************************)
(* The global claim.  A second, coarser reference: the two programs run    *)
(* one whole run at a time, in any order, in one address space.  That is   *)
(* what the Baseline's NoPreemptionOutsideWaits gives two commands that    *)
(* share an Emacs.  It has no hooks, bindings or errors, and it is not     *)
(* checked against the Baseline by TLC.  Serializable says: what both      *)
(* domains read, and what the buffers and cells hold at the end, is what   *)
(* some such order would have produced.                                    *)
(***************************************************************************)
MP == ThreadProg[MainThread]

MainEffect(s, r) ==
    IF r.x = "xedit" THEN [s EXCEPT !.b2 = Append(@, r.tok)]
    ELSE IF r.x = "xread" THEN [s EXCEPT !.mr = Append(@, s.b2)]
    ELSE IF r.x = "cset" THEN [s EXCEPT !.cells[r.tok.c] = r.tok.v]
    ELSE IF r.x = "cread" THEN [s EXCEPT !.mr = Append(@, s.cells[r.tok])]
    ELSE s

PeerEffect(s, o) ==
    IF o.op = "edit" THEN [s EXCEPT !.b2 = Append(@, o.arg)]
    ELSE IF o.op = "editlast" THEN [s EXCEPT !.b2 = Append(@, s.last)]
    ELSE IF o.op \in {"xedit", "xwrite"} THEN [s EXCEPT !.b1 = Append(@, o.arg)]
    ELSE IF o.op = "xread" THEN [s EXCEPT !.pr = Append(@, s.b1), !.last = Last(s.b1)]
    ELSE IF o.op = "cset" THEN [s EXCEPT !.cells[o.arg.c] = o.arg.v]
    ELSE IF o.op = "cread" THEN [s EXCEPT !.pr = Append(@, s.cells[o.arg])]
    ELSE s

RECURSIVE RunMain(_), RunPeer(_), Outcomes(_)

RunMain(s) ==
    IF s.mpc > Len(MP) THEN s
    ELSE LET o == MP[s.mpc]
             n == [s EXCEPT !.mpc = @ + 1]
         IN  IF o.op = "wait" THEN n
             ELSE IF o.op = "edit"
                  THEN RunMain([n EXCEPT !.b1 = InsertAt(@, s.pt, o.arg), !.pt = @ + 1])
             ELSE IF o.op = "nop" THEN RunMain(MainEffect(n, o.arg))
             ELSE RunMain(n)

RunPeer(s) ==
    IF s.ppc > Len(PeerProg) THEN s
    ELSE LET o == PeerProg[s.ppc]
             n == [s EXCEPT !.ppc = @ + 1]
         IN  IF o.op = "wait" THEN n ELSE RunPeer(PeerEffect(n, o))

Seen(s) == [b1 |-> s.b1, b2 |-> s.b2, cells |-> s.cells, mr |-> s.mr, pr |-> s.pr]

Outcomes(s) ==
    LET md == s.mpc > Len(MP)
        pd == s.ppc > Len(PeerProg)
    IN  IF md /\ pd THEN {Seen(s)}
        ELSE (IF md THEN {} ELSE Outcomes(RunMain(s)))
             \cup (IF pd THEN {} ELSE Outcomes(RunPeer(s)))

SerialOutcomes ==
    Outcomes([mpc |-> 1, ppc |-> 1, b1 |-> <<>>, b2 |-> <<>>, pt |-> 0,
              cells |-> [c \in Cells |-> CellInit], mr |-> <<>>, pr |-> <<>>,
              last |-> "empty"])

ReadsOf(who) ==
    LET es == SelectSeq(xlog, LAMBDA e : e.who = who)
    IN  [i \in 1..Len(es) |-> es[i].val]

Serializable ==
    (started = done /\ PDone) =>
        [b1 |-> text[InitBuffer], b2 |-> ptext, cells |-> cell,
         mr |-> ReadsOf("main"), pr |-> ReadsOf("peer")] \in SerialOutcomes

\* In a loop that never ends.
RequestServed == (preq = "pending") ~> (preq = "done")

=============================================================================
