-------------------------------- MODULE Twin --------------------------------
(***************************************************************************)
(* Policy C with two full domains.  Owners.tla has the reference on one    *)
(* side and a small machine on the other; here each domain is the whole    *)
(* Baseline, with its own lock, buffers, bindings, hooks and errors, and   *)
(* each is checked against the reference with the other hidden.  The two   *)
(* halves below are the same text with A and B exchanged.                  *)
(*                                                                         *)
(* Only requests are modelled here: an operation on the other domain's     *)
(* buffer is done by its owner, on the owner's stack, and the asker        *)
(* blocks.  Leases, shared cells and the global serial check are in        *)
(* Owners.tla and are not repeated.                                        *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
    Threads, MainThread, Buffers, InitBuffer, GlobalInit, Objects, ObjInit,
    Trace, Preempt, ShareBindings, LeakSetBuffer, CopyObjects,
    KeepBindingsOnError,
    ProgA, ProgB,           \* [Threads -> Seq(Op)]
    ServeA, ServeB,         \* Seq(Op): what each runs to serve the other
    BeforeA, AfterA, BeforeB, AfterB,
    RQ,
    \* Open: may a domain that is blocked on its own request serve one?
    ServeWhileBlocked

VARIABLES
    stackA, runningA, startedA, doneA, armedA, arrivedA, heapA, bindsA,
    globalA, curbufA, textA, pointA, logA, openA, preemptedA, bufLeakA,
    stackB, runningB, startedB, doneB, armedB, arrivedB, heapB, bindsB,
    globalB, curbufB, textB, pointB, logB, openB, preemptedB, bufLeakB,
    reqA,       \* A's request to B: "none" | "pending" | "serving" | "done"
    reqB

varsA == <<stackA, runningA, startedA, doneA, armedA, arrivedA, heapA, bindsA, globalA, curbufA, textA, pointA, logA, openA, preemptedA, bufLeakA>>
varsB == <<stackB, runningB, startedB, doneB, armedB, arrivedB, heapB, bindsB, globalB, curbufB, textB, pointB, logB, openB, preemptedB, bufLeakB>>

A == INSTANCE Baseline WITH
        stack <- stackA,
        running <- runningA,
        started <- startedA,
        done <- doneA,
        armed <- armedA,
        arrived <- arrivedA,
        heap <- heapA,
        binds <- bindsA,
        global <- globalA,
        curbuf <- curbufA,
        text <- textA,
        point <- pointA,
        log <- logA,
        open <- openA,
        preempted <- preemptedA,
        bufLeak <- bufLeakA,
        Timers <- {},
        External <- {},
        Recurring <- {},
        TimerProg <- <<>>,
        ThreadProg <- ProgA,
        BeforeHook <- BeforeA,
        AfterHook <- AfterA,
        Fallible <- {}

B == INSTANCE Baseline WITH
        stack <- stackB,
        running <- runningB,
        started <- startedB,
        done <- doneB,
        armed <- armedB,
        arrived <- arrivedB,
        heap <- heapB,
        binds <- bindsB,
        global <- globalB,
        curbuf <- curbufB,
        text <- textB,
        point <- pointB,
        log <- logB,
        open <- openB,
        preempted <- preemptedB,
        bufLeak <- bufLeakB,
        Timers <- {},
        External <- {},
        Recurring <- {},
        TimerProg <- <<>>,
        ThreadProg <- ProgB,
        BeforeHook <- BeforeB,
        AfterHook <- AfterB,
        Fallible <- {}

Op(o, a) == [op |-> o, arg |-> a]
None == "none"
NoHook == <<>>

IdleA == MainThread \in doneA \/
          (Len(stackA[MainThread]) = 1 /\
           stackA[MainThread][1].pc = Len(ProgA[MainThread]))
IdleB == MainThread \in doneB \/
          (Len(stackB[MainThread]) = 1 /\
           stackB[MainThread][1].pc = Len(ProgB[MainThread]))
TInit == A!Init /\ B!Init /\ reqA = "none" /\ reqB = "none"

(* Domain A. *)

AskingA(th) == A!Holds(th) /\ ~A!AtEnd(th) /\ A!CurOp(th).op = "nop"

\* A asks B to edit B's buffer, and blocks.
AskA(th) ==
    /\ AskingA(th) /\ reqA = "none"
    /\ reqA' = "pending"
    /\ UNCHANGED <<reqB, varsA, varsB>>

CrossA(th) ==
    /\ AskingA(th) /\ reqA = "done"
    /\ reqA' = "none"
    /\ A!Exec(th)
    /\ UNCHANGED <<reqB, varsB>>

\* A takes up B's request as it would a timer: inside a wait, on the
\* stack of the Lisp that is waiting.
TakeUpA(th) ==
    /\ A!Holds(th) /\ ~A!AtEnd(th)
    /\ reqB = "pending"
    /\ \/ A!CurOp(th).op = "wait"
       \/ ServeWhileBlocked /\ A!CurOp(th).op = "nop" /\ reqA = "pending"
    /\ reqB' = "serving"
    /\ stackA' = [stackA EXCEPT ![th] =
                     Append(@, A!Frame("timer", RQ, ServeA, curbufA[th],
                                        Len(bindsA[th])))]
    /\ UNCHANGED <<runningA, startedA, doneA, armedA, arrivedA, heapA, bindsA, globalA, curbufA, textA, pointA, logA, openA, preemptedA, bufLeakA>>
    /\ UNCHANGED <<reqA, varsB>>

PopA(th) ==
    /\ A!Holds(th)
    /\ \/ A!PopHook(th) /\ UNCHANGED <<reqA, reqB>>
       \/ /\ A!PopTimer(th)
          /\ reqB' = "done"
          /\ UNCHANGED reqA
    /\ UNCHANGED varsB

\* The last wait of a domain stands for its command loop: it does not end
\* while the other domain may still ask (Idle, above).
AtLastA(th) == A!Top(th).kind = "thread" /\ A!Top(th).pc = Len(A!Top(th).prog)

FinishWaitA(th) ==
    /\ A!Holds(th) /\ ~A!AtEnd(th) /\ A!CurOp(th).op = "wait"
    /\ AtLastA(th) => (IdleB /\ reqB = "none")
    /\ A!FinishWait(th)
    /\ UNCHANGED <<reqA, reqB, varsB>>

OwnA(th) ==
    /\ \/ A!Holds(th) /\ ~A!AtEnd(th) /\ A!CurOp(th).op # "nop" /\ A!Exec(th)
       \/ A!Holds(th) /\ ~A!AtEnd(th)
          /\ (A!EditBegin(th) \/ A!EditPublish(th) \/ A!EditEnd(th))
       \/ A!Yield(th) \/ A!Release(th) \/ A!Acquire(th)
       \/ A!FinishJoin(th) \/ A!EndThread(th)
    /\ UNCHANGED <<reqA, reqB, varsB>>

StepA ==
    \E th \in Threads :
        \/ AskA(th) \/ CrossA(th) \/ TakeUpA(th) \/ PopA(th)
        \/ FinishWaitA(th) \/ OwnA(th)

(* Domain B. *)

AskingB(th) == B!Holds(th) /\ ~B!AtEnd(th) /\ B!CurOp(th).op = "nop"

\* B asks A to edit A's buffer, and blocks.
AskB(th) ==
    /\ AskingB(th) /\ reqB = "none"
    /\ reqB' = "pending"
    /\ UNCHANGED <<reqA, varsB, varsA>>

CrossB(th) ==
    /\ AskingB(th) /\ reqB = "done"
    /\ reqB' = "none"
    /\ B!Exec(th)
    /\ UNCHANGED <<reqA, varsA>>

\* B takes up A's request as it would a timer: inside a wait, on the
\* stack of the Lisp that is waiting.
TakeUpB(th) ==
    /\ B!Holds(th) /\ ~B!AtEnd(th)
    /\ reqA = "pending"
    /\ \/ B!CurOp(th).op = "wait"
       \/ ServeWhileBlocked /\ B!CurOp(th).op = "nop" /\ reqB = "pending"
    /\ reqA' = "serving"
    /\ stackB' = [stackB EXCEPT ![th] =
                     Append(@, B!Frame("timer", RQ, ServeB, curbufB[th],
                                        Len(bindsB[th])))]
    /\ UNCHANGED <<runningB, startedB, doneB, armedB, arrivedB, heapB, bindsB, globalB, curbufB, textB, pointB, logB, openB, preemptedB, bufLeakB>>
    /\ UNCHANGED <<reqB, varsA>>

PopB(th) ==
    /\ B!Holds(th)
    /\ \/ B!PopHook(th) /\ UNCHANGED <<reqA, reqB>>
       \/ /\ B!PopTimer(th)
          /\ reqA' = "done"
          /\ UNCHANGED reqB
    /\ UNCHANGED varsA

\* The last wait of a domain stands for its command loop: it does not end
\* while the other domain may still ask (Idle, above).
AtLastB(th) == B!Top(th).kind = "thread" /\ B!Top(th).pc = Len(B!Top(th).prog)

FinishWaitB(th) ==
    /\ B!Holds(th) /\ ~B!AtEnd(th) /\ B!CurOp(th).op = "wait"
    /\ AtLastB(th) => (IdleA /\ reqA = "none")
    /\ B!FinishWait(th)
    /\ UNCHANGED <<reqA, reqB, varsA>>

OwnB(th) ==
    /\ \/ B!Holds(th) /\ ~B!AtEnd(th) /\ B!CurOp(th).op # "nop" /\ B!Exec(th)
       \/ B!Holds(th) /\ ~B!AtEnd(th)
          /\ (B!EditBegin(th) \/ B!EditPublish(th) \/ B!EditEnd(th))
       \/ B!Yield(th) \/ B!Release(th) \/ B!Acquire(th)
       \/ B!FinishJoin(th) \/ B!EndThread(th)
    /\ UNCHANGED <<reqA, reqB, varsA>>

StepB ==
    \E th \in Threads :
        \/ AskB(th) \/ CrossB(th) \/ TakeUpB(th) \/ PopB(th)
        \/ FinishWaitB(th) \/ OwnB(th)

TFinished ==
    /\ startedA = doneA /\ startedB = doneB
    /\ UNCHANGED <<varsA, varsB, reqA, reqB>>

TNext == StepA \/ StepB \/ TFinished
TSpec == TInit /\ [][TNext]_<<varsA, varsB, reqA, reqB>>

-----------------------------------------------------------------------------
(* Each domain, with the other hidden, against the reference: a request    *)
(* from the other side is an external callback that ran inside a wait.     *)
RA == INSTANCE Baseline WITH
        stack <- stackA,
        running <- runningA,
        started <- startedA,
        done <- doneA,
        arrived <- arrivedA,
        heap <- heapA,
        binds <- bindsA,
        global <- globalA,
        curbuf <- curbufA,
        text <- textA,
        point <- pointA,
        log <- logA,
        open <- openA,
        preempted <- preemptedA,
        bufLeak <- bufLeakA,
        armed <- armedA \cup (IF reqB = "pending" THEN {RQ} ELSE {}),
        Timers <- {RQ},
        External <- {RQ},
        Recurring <- {RQ},
        TimerProg <- [x \in {RQ} |-> ServeA],
        ThreadProg <- ProgA,
        BeforeHook <- BeforeA,
        AfterHook <- AfterA,
        Fallible <- {}

RB == INSTANCE Baseline WITH
        stack <- stackB,
        running <- runningB,
        started <- startedB,
        done <- doneB,
        arrived <- arrivedB,
        heap <- heapB,
        binds <- bindsB,
        global <- globalB,
        curbuf <- curbufB,
        text <- textB,
        point <- pointB,
        log <- logB,
        open <- openB,
        preempted <- preemptedB,
        bufLeak <- bufLeakB,
        armed <- armedB \cup (IF reqA = "pending" THEN {RQ} ELSE {}),
        Timers <- {RQ},
        External <- {RQ},
        Recurring <- {RQ},
        TimerProg <- [x \in {RQ} |-> ServeB],
        ThreadProg <- ProgB,
        BeforeHook <- BeforeB,
        AfterHook <- AfterB,
        Fallible <- {}

RefinesA == RA!Spec
RefinesB == RB!Spec

SafeA == /\ A!LockDiscipline /\ A!NoPreemptionOutsideWaits /\ A!EditsNotLost
         /\ A!HooksAccounted /\ A!BindingsUnwound /\ A!TimerBufferRestored
SafeB == /\ B!LockDiscipline /\ B!NoPreemptionOutsideWaits /\ B!EditsNotLost
         /\ B!HooksAccounted /\ B!BindingsUnwound /\ B!TimerBufferRestored
RunsWholeA == A!NoPreemptionOutsideWaits
RunsWholeB == B!NoPreemptionOutsideWaits
=============================================================================
