----------------------------- MODULE MCIsolate ------------------------------
(* A command that starts a worker, edits, waits, mutates a cons cell the   *)
(* worker was given, makes two edits with nothing between them, awaits the *)
(* worker and returns to the command loop (the last wait).  The worker     *)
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
           Set("command"), Get, Op("edit", "b"), Op("edit", "c"),
           Op("wait", "w1"),
           Op("wait", None) >>]

MCTimerProg == [t \in MCTimers |-> <<>>]

MCTaskProg ==
    [k \in MCTasks |->
        << Set("worker"), Get, Op("read", None), Op("snap", None),
           Op("submit", None) >>]

MCPatchBuf == [k \in MCTasks |-> "b1"]
MCPatchTok == [k \in MCTasks |-> "W"]
MCPatchKind == [k \in MCTasks |-> "append"]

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

\* No GNU Lisp runs between the command's edits "b" and "c", so none can
\* see text with "b" in it and no "c".  The value task-await returns must
\* not have been computed from such text.
Has(r, x) == \E i \in 1..Len(r) : r[i] = x
ResultsNotTorn ==
    \A k \in awaited : Has(results[k], "b") => Has(results[k], "c")
=============================================================================
