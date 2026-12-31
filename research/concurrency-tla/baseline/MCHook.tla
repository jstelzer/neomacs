------------------------------ MODULE MCHook --------------------------------
(* A command that makes two edits and reads, with change hooks that wait   *)
(* or fail, an external timer that edits and one that fails.  Mirrors      *)
(* after-change-error-leaves-edit, before-change-error-prevents-edit,      *)
(* after-change-hook-wait-runs-timer, before-change-hook-wait-timer-edit   *)
(* and timer-error-is-contained.                                           *)
EXTENDS Baseline

MCThreads == {"main"}
MCTimers  == {"t1", "t2", "t3"}
MCBuffers == {"b1"}

MCThreadProg ==
    [t \in MCThreads |->
        << Op("edit", "a"), Op("wait", None), Op("read", None) >>]

MCTimerProg ==
    [t \in MCTimers |->
        IF t = "t1" THEN << Op("edit", "T") >>
        ELSE IF t = "t3" THEN << Op("append", "E") >>
        ELSE << Op("read", None), Op("signal", None), Op("read", None) >>]

HookWaits   == << Op("wait", None) >>
HookSignals == << Op("signal", None) >>

Reads(actor) == SelectSeq(log, LAMBDA e : e.kind = "read" /\ e.actor = actor)
Kinds == [i \in 1..Len(log) |-> <<log[i].kind, log[i].val>>]
IsPrefix(p, q) == Len(p) <= Len(q) /\ SubSeq(q, 1, Len(p)) = p

\* Holds in every configuration: nothing runs after a signal.
SignalEndsActivation == Len(Reads("t2")) <= 1

\* Witnesses: each must be VIOLATED.
\* (signalled "x" nil): the text changed, the command did not go on.
NoEditLeftByFailedHook ==
    ~("main" \in done /\ text["b1"] = <<"a">> /\ Reads("main") = <<>>)

\* (signalled "" nil): the text did not change.
NoEditPreventedByHook ==
    ~("main" \in done /\ text["b1"] = <<>> /\ Reads("main") = <<>>)

\* (before hook-start timer hook-end after): the timer's whole edit lies
\* between the command's edit and the end of its hook.
NoTimerInsideAfterHook ==
    ~IsPrefix(<< <<"edit", "a">>, <<"edit", "T">>, <<"hook", "T">>,
                 <<"hook", "a">> >>, Kinds)

\* (t "axT"): a timer's edit lands after the before-change hook has been
\* called and before the text changes, and both edits are in the buffer.
NoTimerEditBeforePublish ==
    ~(Len(text["b1"]) = 2 /\ text["b1"][1] = "T" /\ text["b1"][2] = "a")

\* The same probe with the positions: the command's "a" went in at point,
\* the timer added "E" at the end under save-excursion, so point is still
\* before "E" when the hook returns.  Here the command's own token is the
\* "x" of the probe and "E" its "T": the buffer reads a, then E.
NoEditBeforeTimersAppend ==
    ~("main" \in done /\ text["b1"] = <<"a", "E">> /\ point["b1"] = 1
      /\ Kinds[1] = <<"edit", "E">>)

\* (before timer-start after)
NoTimerErrorContained ==
    ~(Len(Reads("t2")) = 1 /\ Len(Reads("main")) = 1)
=============================================================================
