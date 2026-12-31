----------------------------- MODULE MCIsolate ------------------------------
(* A command that starts a worker, edits, waits, mutates a cons cell the   *)
(* worker was given, edits again and awaits the worker.  The worker        *)
(* mutates its cell, reads the variable, snapshots the buffer and proposes *)
(* an append.                                                              *)
EXTENDS Isolates

MCThreads == {"main"}
MCTimers  == {}
MCTasks   == {"w1"}
MCBuffers == {"b1"}
MCObjects == {"o1"}

Set(v) == Op("oset", [obj |-> "o1", val |-> v])
Get    == Op("oread", "o1")

MCThreadProg ==
    [t \in MCThreads |->
        << Op("nop", "w1"), Op("set", "command"), Op("edit", "a"),
           Op("wait", None),
           Set("command"), Get, Op("edit", "b"),
           Op("wait", "w1") >>]

MCTimerProg == [t \in MCTimers |-> <<>>]

MCTaskProg ==
    [k \in MCTasks |->
        << Set("worker"), Get, Op("read", None), Op("snap", None),
           Op("submit", None) >>]

MCPatchBuf == [k \in MCTasks |-> "b1"]
MCPatchTok == [k \in MCTasks |-> "W"]

\* Witnesses: each must be VIOLATED.
NoPatchApplied  == pstate["w1"] # "applied"
NoPatchRejected == pstate["w1"] # "rejected"

\* The cell the worker holds and the cell the command holds have parted.
\* thread-shares-object-identity is the GNU behaviour this is not.
NoHeapDivergence ==
    ~(WDone("w1") /\ wheap["w1"]["o1"] = "worker"
      /\ heap["main"]["o1"] = "command")

\* The worker read the variable after the command's setq and saw the old
\* value.  thread-setq-of-global-is-shared is the GNU behaviour this is not.
NoStaleGlobal ==
    \A i \in 1..Len(wlog) :
        ~(wlog[i].kind = "read" /\ wlog[i].val # wlog[i].aux)
=============================================================================
