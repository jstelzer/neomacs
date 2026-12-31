------------------------------- MODULE MCTwin -------------------------------
EXTENDS Twin

MCThreads == {"main"}
MCBuffers == {"b1"}
P(prog) == [t \in MCThreads |-> prog]
XE == Op("nop", [x |-> "xedit"])
E(tok) == Op("edit", tok)
W == Op("wait", None)

\* Each asks the other from the middle of a run; the other is in a wait
\* when it does.
AsksThenWaits  == P(<< E("a"), XE, E("b"), W >>)
WaitsThenAsks  == P(<< E("p"), W, XE, E("q"), W >>)
\* A domain that only edits its own buffer and waits.
OnlyWaits == P(<< E("p"), W >>)
\* A domain that makes no edit of its own.
JustWaits == P(<< W >>)
\* Each asks the other in the middle of a run, at once.
AsksMidRun == P(<< E("a"), XE, W >>)

ServeEdit   == << Op("append", "n") >>
HookWaits   == << Op("wait", None) >>
HookSignals == << Op("signal", None) >>

InText(t, tok) == \E i \in 1..Len(t) : t[i] = tok
\* Witnesses: must be VIOLATED.  Each domain's buffer got the other's edit.
NoEditInA == ~InText(textA["b1"], "n")
NoEditInB == ~InText(textB["b1"], "n")
\* Both are in the middle of a run.
NoOverlap == ~(openA # None /\ openB # None)
=============================================================================
