------------------------------ MODULE MCOwners ------------------------------
(* Two domains, one buffer each, and shared cells.  Each configuration     *)
(* picks a pair of programs.                                               *)
EXTENDS Owners

MCThreads == {"main"}
MCTimers  == {}
MCBuffers == {"b1"}
MCTimerProg == [t \in MCTimers |-> <<>>]
P(prog) == [t \in MCThreads |-> prog]

E(tok) == Op("edit", tok)
W      == Op("wait", None)

\* Each domain edits its own buffer.
MainOwn == P(<< E("a"), E("b"), W >>)
PeerOwn == << E("p"), E("q"), W >>

\* The main domain asks the peer to edit; nothing comes back the other way.
MainAsks == P(<< E("a"), X("xedit", "m"), W >>)

\* Each asks the other to edit, in the middle of a run.
PeerAsks == << E("p"), Op("xedit", "n"), W >>
ServeEdit == << Op("append", "n") >>

\* The main domain reads the peer's buffer twice in one run, while the peer
\* runs two commands.
MainReadsTwice       == P(<< X("xread", None), X("xread", None), W >>)
MainLeasesReadsTwice == P(<< X("lease", None), X("xread", None),
                            X("xread", None), W >>)
PeerTwoCommands == << E("p"), W, E("q"), W >>

\* Read, compute, edit: the peer reads the main domain's buffer and writes
\* what it saw into its own, twice in one run, while the main domain runs
\* two commands.
MainTwoCommands == P(<< E("a"), W, E("b"), W >>)
PeerCopiesTwice == << Op("xread", None), Op("editlast", None),
                      Op("xread", None), Op("editlast", None), W >>
PeerLeasesCopiesTwice == << Op("lease", None) >> \o PeerCopiesTwice

\* Each takes the other's buffer after touching its own.
MainThenLease == P(<< E("a"), X("lease", None), W >>)
PeerThenLease == << E("p"), Op("lease", None), W >>

\* The peer takes the main domain's buffer and writes to it.
MainIdle        == P(<< E("a"), W >>)
PeerLeaseWrites == << Op("lease", None), Op("xwrite", "n"), W >>

\* The peer asks the main domain to edit; the main domain only waits.
MainWaits    == P(<< W >>)
PeerAsksOnly == << Op("xedit", "n"), W >>
HookWaits    == << Op("wait", None) >>
HookSignals  == << Op("signal", None) >>

\* Two commands in different buffers that share one global variable: the
\* main domain reads it on either side of an edit, the peer sets it.
MainReadsGlobal == P(<< E("a"), X("cread", "g"), E("b"), X("cread", "g"), W >>)
PeerSetsGlobal  == << E("p"), Op("cset", CSet("g", "peer")), W >>

\* Two shared cells, used in opposite orders.
MainTwoCells == P(<< E("a"), X("cset", CSet("g", "m")), X("cset", CSet("h", "m")), W >>)
PeerTwoCells == << E("p"), Op("cset", CSet("h", "p")), Op("cset", CSet("g", "p")), W >>
\* The same, in one order.
PeerTwoCellsSameOrder ==
    << E("p"), Op("cset", CSet("g", "p")), Op("cset", CSet("h", "p")), W >>

\* A loop that never ends: the main domain's command loop, and a peer that
\* asks to read again as soon as it has been answered.
MainLoop == P(<< W, Op("set", "x"), Op("loop", 1) >>)
PeerAsksForEver == << Op("xread", None), W, Op("loop", 1) >>
AtCommand == Len(stack["main"]) = 1 /\ stack["main"][1].pc = 2
LoopTurns == []<>AtCommand

\* Witness: must be VIOLATED.  Both domains are in the middle of a run.
NoOverlap == ~(open # None /\ popen)
\* Witness: must be VIOLATED.  The main domain's request was carried out.
NoCrossEdit == ~(PDone /\ \E i \in 1..Len(ptext) : ptext[i] = "m")

\* Witness: must be VIOLATED.  A run that started again did its edit twice.
NoRepeatedEffect == Len(ptext) <= 1

\* What the peer is told about its request matches the main domain's text.
InMain(tok) == \E i \in 1..Len(text["b1"]) : text["b1"][i] = tok
ServeAckMatches ==
    /\ pres \in {"applied", "hookfailed"} => InMain("n")
    /\ pres = "failed" => ~InMain("n")
\* Witnesses: must be VIOLATED.
NoServeFailed     == pres # "failed"
NoServeHookFailed == pres # "hookfailed"
=============================================================================
