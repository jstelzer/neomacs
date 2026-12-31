------------------------------ MODULE MCError -------------------------------
(* A command that edits inside a condition-case, with a binding outside it *)
(* and one inside, and an after-change hook that fails.  Mirrors           *)
(* condition-case-unwinds-inner-binding and after-change-error-leaves-edit *)
(* (which was run under a condition-case and went on to its handler).      *)
EXTENDS Baseline

MCThreads == {"main"}
MCTimers  == {}
MCBuffers == {"b1"}

MCThreadProg ==
    [t \in MCThreads |->
        << Op("bind", "outer"),
           Op("try", 7),
             Op("bind", "inner"), Op("edit", "x"), Op("unbind", None),
           Op("endtry", None),
           Op("read", None),
           Op("unbind", None) >>]

MCTimerProg == [t \in MCTimers |-> <<>>]
HookSignals == << Op("signal", None) >>

Reads == SelectSeq(log, LAMBDA e : e.kind = "read")

\* Whichever way the protected form ends, the code after it reads the
\* binding that was in force outside it.
HandlerRestoresBindings == \A i \in 1..Len(Reads) : Reads[i].val = "outer"

\* Witness: must be VIOLATED.  The hook failed, the edit is in the buffer,
\* and the command went on after its handler.
NoHandlerContinues ==
    ~("main" \in done /\ text["b1"] = <<"x">> /\ Len(Reads) = 1
      /\ \E i \in 1..Len(log) : log[i].kind = "hook-error")
=============================================================================
