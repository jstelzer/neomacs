------------------------------- MODULE MCRace -------------------------------
(* Two workers snapshot the same text and each proposes an append.  The    *)
(* buffer's before-change hook waits, so the main isolate can take up the  *)
(* second proposal after it has validated the first and before it has      *)
(* changed the text for it.                                                *)
EXTENDS Isolates

MCThreads == {"main"}
MCTimers  == {}
MCTasks   == {"w1", "w2"}
MCBuffers == {"b1"}
MCObjects == {}

MCThreadProg ==
    [t \in MCThreads |->
        << Op("nop", "w1"), Op("nop", "w2"), Op("edit", "a"),
           Op("wait", "w1"), Op("wait", "w2"), Op("wait", None) >>]

MCTimerProg == [t \in MCTimers |-> <<>>]
MCTaskProg  == [k \in MCTasks |-> << Op("snap", None), Op("submit", None) >>]
MCPatchBuf  == [k \in MCTasks |-> "b1"]
MCPatchKind == [k \in MCTasks |-> "append"]
MCPatchTok  == [k \in MCTasks |-> IF k = "w1" THEN "W1" ELSE "W2"]

HookWaits == << Op("wait", None) >>

\* Witness: must be VIOLATED.  Publish-time validation drops a proposal the
\* main isolate had already begun to apply.
NoPatchAborted == \A k \in MCTasks : pstate[k] # "aborted"
=============================================================================
