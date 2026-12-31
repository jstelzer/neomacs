----------------------------- MODULE HookTrace -----------------------------
EXTENDS Sequences

\* A calibration of one serialized script. The writer has the turn at
\* entry. The already-created reader has just one observation to make.
CONSTANT Fault
ASSUME Fault \in {"None", "Preempt", "Rollback"}

VARIABLES mode, pc, buf, readDone, log
vars == <<mode, pc, buf, readDone, log>>

Init ==
    /\ mode \in {"continue", "yield", "join"}
    /\ pc = "before"
    /\ buf = ""
    /\ readDone = FALSE
    /\ log = <<>>

Before ==
    /\ pc = "before"
    /\ log' = Append(log, <<"before", buf>>)
    /\ pc' = "insert"
    /\ UNCHANGED <<mode, buf, readDone>>

Insert ==
    /\ pc = "insert"
    /\ buf' = "x"
    /\ pc' = "after"
    /\ UNCHANGED <<mode, readDone, log>>

After ==
    /\ pc = "after"
    /\ log' = Append(log, <<"after", buf>>)
    /\ pc' = IF mode = "continue" THEN "signal" ELSE "released"
    /\ UNCHANGED <<mode, buf, readDone>>

Read ==
    /\ ~readDone
    /\ \/ pc \in {"released", "caught"}
       \/ (Fault = "Preempt" /\ pc = "after")
    /\ log' = Append(log, <<"read", buf>>)
    /\ readDone' = TRUE
    /\ UNCHANGED <<mode, pc, buf>>

Resume ==
    /\ pc = "released"
    /\ mode = "yield" \/ readDone
    /\ pc' = "signal"
    /\ UNCHANGED <<mode, buf, readDone, log>>

Catch ==
    /\ pc = "signal"
    /\ log' = Append(log, <<"error", "after">>)
    /\ buf' = IF Fault = "Rollback" THEN "" ELSE buf
    /\ pc' = "caught"
    /\ UNCHANGED <<mode, readDone>>

\* The final join is satisfied once both sides have finished.
Done == pc = "caught" /\ readDone
Next == Before \/ Insert \/ After \/ Read \/ Resume \/ Catch
        \/ (Done /\ UNCHANGED vars)

\* Independent, finite reference language for the logged events.
\* A yield offers the turn. A join requires the reader to finish.
Start == << <<"before", "">>, <<"after", "x">> >>
R == <<"read", "x">>
E == <<"error", "after">>
Allowed ==
    CASE mode = "continue" -> {Start \o <<E, R>>}
      [] mode = "yield"    -> {Start \o <<E, R>>, Start \o <<R, E>>}
      [] mode = "join"     -> {Start \o <<R, E>>}

TraceOK ==
    \E s \in Allowed :
        /\ log = SubSeq(s, 1, Len(log))
        /\ (Done => log = s)

EditPersists == pc \in {"after", "released", "signal", "caught"} => buf = "x"
=============================================================================
