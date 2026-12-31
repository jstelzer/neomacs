------------------------------- MODULE MCAba --------------------------------
(* The buffer changes and changes back: the command types "u", waits,      *)
(* empties the buffer, types "u" again.  A worker that snapshotted the     *)
(* first "u" proposes against the second.                                  *)
EXTENDS Isolates

MCThreads == {"main"}
MCTimers  == {}
MCTasks   == {"w1"}
MCBuffers == {"b1"}
MCObjects == {}

MCThreadProg ==
    [t \in MCThreads |->
        << Op("nop", "w1"), Op("edit", "u"), Op("wait", None),
           Op("erase", None), Op("edit", "u"),
           Op("wait", "w1"), Op("wait", None) >>]

MCTimerProg == [t \in MCTimers |-> <<>>]
MCTaskProg  == [k \in MCTasks |-> << Op("snap", None), Op("submit", None) >>]
MCPatchBuf  == [k \in MCTasks |-> "b1"]
MCPatchTok  == [k \in MCTasks |-> "W"]
MCPatchKind == [k \in MCTasks |-> "append"]
=============================================================================
