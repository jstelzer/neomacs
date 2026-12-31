------------------------------ MODULE MCStream ------------------------------
(* A command loop that never ends, a timer that comes due once, a worker   *)
(* that proposes again as soon as its last proposal is settled, and one    *)
(* that proposes once.  A patch empties the buffer, so the state stays     *)
(* finite.                                                                 *)
EXTENDS Isolates

MCThreads == {"main"}
MCTimers  == {"t1"}
MCTasks   == {"w1", "w2"}
MCBuffers == {"b1"}
MCObjects == {}

MCThreadProg ==
    [t \in MCThreads |->
        << Op("nop", "w1"), Op("nop", "w2"),
           Op("wait", None), Op("nop", None), Op("loop", 3) >>]

MCTimerProg == [t \in MCTimers |-> << Op("nop", None) >>]
MCTaskProg ==
    [k \in MCTasks |->
        IF k = "w1"
        THEN << Op("snap", None), Op("submit", None), Op("again", 1) >>
        ELSE << Op("snap", None), Op("submit", None) >>]
\* The control: one proposal and no more.
MCTaskProgOnce ==
    [k \in MCTasks |-> << Op("snap", None), Op("submit", None) >>]
MCPatchBuf  == [k \in MCTasks |-> "b1"]
MCPatchTok  == [k \in MCTasks |-> None]
MCPatchKind == [k \in MCTasks |-> "erase"]

\* The command loop keeps coming round to its next command.
AtCommand == Len(stack["main"]) = 1 /\ stack["main"][1].pc = 4
LoopTurns == []<>AtCommand
=============================================================================
