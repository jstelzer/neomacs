----------------------------- MODULE MCObject -------------------------------
(* One cons cell reached by a command, a timer due in its wait, and a      *)
(* thread it starts.  Mirrors timer-mutates-shared-object,                 *)
(* thread-shares-object-identity and thread-mutation-visible-after-yield.  *)
EXTENDS Baseline

MCThreads == {"main", "th1"}
MCTimers  == {"t1"}
MCBuffers == {"b1"}
MCObjects == {"o1"}

Set(v) == Op("oset", [obj |-> "o1", val |-> v])
Get    == Op("oread", "o1")

MCThreadProg ==
    [t \in MCThreads |->
        IF t = "main"
        THEN << Set("command"), Op("wait", None), Get,
                Op("spawn", "th1"), Op("yield", None), Get,
                Op("join", "th1"), Get >>
        ELSE << Get, Set("thread") >>]

MCTimerProg == [t \in MCTimers |-> << Get, Set("timer") >>]

Reads(actor) == SelectSeq(log, LAMBDA e : e.kind = "oread" /\ e.actor = actor)

\* Witnesses: each must be VIOLATED.
\* timer-mutates-shared-object printed (command 2): the timer read the
\* command's value and the command read the timer's.
NoTimerMutationSeen ==
    ~(Len(Reads("t1")) = 1 /\ Reads("t1")[1].val = "command"
      /\ Len(Reads("main")) >= 1 /\ Reads("main")[1].val = "timer")

\* thread-mutation-visible-after-yield printed (1 2): no join needed.
NoThreadMutationSeenBeforeJoin ==
    ~(Len(Reads("main")) = 2 /\ Reads("main")[2].val = "thread")

\* The other order is allowed too: the main thread may get the lock back
\* before the new thread has run.
NoReadBeforeThreadRuns ==
    ~(Len(Reads("main")) = 2 /\ Reads("main")[2].val # "thread")
=============================================================================
