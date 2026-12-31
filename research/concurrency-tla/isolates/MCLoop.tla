------------------------------- MODULE MCLoop -------------------------------
(* A command loop that never ends: wait, run a command, go round.  Two     *)
(* workers each propose an append.  Nothing here terminates, so a proposal *)
(* left pending is one a running editor never gets to.                     *)
EXTENDS Isolates

MCThreads == {"main"}
MCTimers  == {}
MCTasks   == {"w1", "w2"}
MCBuffers == {"b1"}
MCObjects == {}

MCThreadProg ==
    [t \in MCThreads |->
        << Op("nop", "w1"), Op("nop", "w2"),
           Op("wait", None), Op("nop", None), Op("loop", 3) >>]

MCTimerProg == [t \in MCTimers |-> <<>>]
MCTaskProg  == [k \in MCTasks |-> << Op("snap", None), Op("submit", None) >>]
MCPatchBuf  == [k \in MCTasks |-> "b1"]
MCPatchKind == [k \in MCTasks |-> "append"]
MCPatchTok  == [k \in MCTasks |-> IF k = "w1" THEN "W1" ELSE "W2"]
=============================================================================
