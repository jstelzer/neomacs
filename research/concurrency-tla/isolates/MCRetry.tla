------------------------------ MODULE MCRetry -------------------------------
(* A buffer the user keeps changing: the command loop empties it, waits,   *)
(* types into it, waits, for ever.  A worker snapshots it, proposes an     *)
(* append, and on a rejection snapshots again and tries again.             *)
EXTENDS Isolates

MCThreads == {"main"}
MCTimers  == {}
MCTasks   == {"w1"}
MCBuffers == {"b1"}
MCObjects == {}

MCThreadProg ==
    [t \in MCThreads |->
        << Op("nop", "w1"),
           Op("wait", None), Op("erase", None),
           Op("wait", None), Op("edit", "u"),
           Op("loop", 2) >>]

MCTimerProg == [t \in MCTimers |-> <<>>]
MCTaskProg ==
    [k \in MCTasks |-> << Op("snap", None), Op("submit", None), Op("retry", 1) >>]
MCPatchBuf  == [k \in MCTasks |-> "b1"]
MCPatchTok  == [k \in MCTasks |-> "W"]
MCPatchKind == [k \in MCTasks |-> "append"]
=============================================================================
