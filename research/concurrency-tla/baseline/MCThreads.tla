----------------------------- MODULE MCThreads ------------------------------
(* Two Lisp threads that read and yield.  Mirrors thread-interleaves-at-   *)
(* yield, thread-does-not-run-until-yield and                              *)
(* thread-let-binding-is-thread-local.                                     *)
EXTENDS Baseline

MCThreads == {"main", "th1"}
MCTimers  == {}
MCBuffers == {"b1"}

MCThreadProg ==
    [t \in MCThreads |->
        IF t = "main"
        THEN << Op("spawn", "th1"), Op("read", None), Op("yield", None),
                Op("read", None), Op("yield", None), Op("read", None),
                Op("join", "th1") >>
        ELSE << Op("bind", "thread"), Op("read", None), Op("yield", None),
                Op("read", None), Op("yield", None), Op("read", None),
                Op("unbind", None) >>]

MCTimerProg == [t \in MCTimers |-> <<>>]

Order == [i \in 1..Len(log) |-> log[i].thread]
M == "main"
T == "th1"

\* Witnesses: each must be VIOLATED.  The first two are the orders the
\* oracle produced, the third the one Neomacs produced.
NoRunToCompletionAfterYield == Order # <<M, T, T, T, M, M>>
NoMainFirstThroughout       == Order # <<M, M, M, T, T, T>>
NoStrictAlternation         == Order # <<M, T, M, T, M, T>>
=============================================================================
