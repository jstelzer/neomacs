---------------------------- MODULE MCPatchHook -----------------------------
(* A worker proposes an append to a buffer whose change hooks wait or      *)
(* fail.  The command makes no edit of its own, so only the proposal meets *)
(* the hooks.                                                              *)
EXTENDS Isolates

MCThreads == {"main"}
MCTimers  == {}
MCTasks   == {"w1"}
MCBuffers == {"b1"}
MCObjects == {}

MCThreadProg ==
    [t \in MCThreads |-> << Op("nop", "w1"), Op("wait", "w1"), Op("wait", None) >>]

MCTimerProg == [t \in MCTimers |-> <<>>]
MCTaskProg  == [k \in MCTasks |-> << Op("snap", None), Op("submit", None) >>]
MCPatchBuf  == [k \in MCTasks |-> "b1"]
MCPatchTok  == [k \in MCTasks |-> "W"]
MCPatchKind == [k \in MCTasks |-> "append"]

\* The same worker, written to try again when it is not told "applied".
MCTaskProgRetry ==
    [k \in MCTasks |-> << Op("snap", None), Op("submit", None), Op("retry", 1) >>]

HookWaits   == << Op("wait", None) >>
HookSignals == << Op("signal", None) >>

InText(k) == \E i \in 1..Len(text["b1"]) : text["b1"][i] = MCPatchTok[k]

\* What the worker is told matches what happened to the text.
AckMatchesEffect ==
    \A k \in MCTasks :
        /\ pstate[k] \in {"applied", "hookfailed"} => InText(k)
        /\ pstate[k] \in {"failed", "rejected", "aborted"} => ~InText(k)

\* One logical operation changes the text once.
PublishedOnce == Cardinality({i \in 1..Len(text["b1"]) : text["b1"][i] = "W"}) <= 1

\* Witnesses: each must be VIOLATED.
NoPatchFailed     == pstate["w1"] # "failed"
NoPatchHookFailed == pstate["w1"] # "hookfailed"
=============================================================================
