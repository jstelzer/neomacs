------------------------------ MODULE MCTimer -------------------------------
(* A command that waits with a binding in force, and a timer due in it.    *)
(* The oracle probes it mirrors: timer-sees-dynamic-binding,               *)
(* timer-setq-inside-binding-is-undone-at-exit,                            *)
(* timer-set-buffer-does-not-leak, timer-edit-visible-after-wait.          *)
EXTENDS Baseline

MCThreads == {"main"}
MCTimers  == {"t1"}
MCBuffers == {"b1", "b2"}

MCThreadProg ==
    [t \in MCThreads |->
        << Op("arm", "t1"), Op("bind", "command"), Op("edit", "a"),
           Op("wait", None), Op("read", None), Op("edit", "b"),
           Op("unbind", None), Op("read", None) >>]

MCTimerProg ==
    [t \in MCTimers |->
        << Op("read", None), Op("set", "timer"), Op("edit", "T"),
           Op("setbuf", "b2") >>]

Reads(actor) == SelectSeq(log, LAMBDA e : e.kind = "read" /\ e.actor = actor)

\* Witnesses: each must be VIOLATED, which shows the state is reachable.
NoTimerSeesCommandBinding ==
    \A i \in 1..Len(log) :
        ~(log[i].kind = "read" /\ log[i].actor = "t1" /\ log[i].val = "command")

NoTimerSetHitsBinding ==
    \A i \in 1..Len(log) :
        ~(log[i].kind = "set" /\ log[i].actor = "t1" /\ log[i].aux = "binding")

\* The probe's result (timer global): inside the let the command reads the
\* timer's value, after it the global one.
NoSetUndoneAtExit ==
    ~(Len(Reads("main")) = 2
      /\ Reads("main")[1].val = "timer"
      /\ Reads("main")[2].val = GlobalInit)

NoEditInterleaved == text["b1"] # <<"a", "T", "b">>

\* Not a witness: the timer's set never reaches the global value here.
GlobalUntouched == global = GlobalInit
=============================================================================
