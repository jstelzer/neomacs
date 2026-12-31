------------------------------ MODULE MCOwners ------------------------------
(* Two domains, one buffer each.  Each configuration picks a pair of       *)
(* programs.                                                               *)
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

\* Each takes the other's buffer after touching its own.
MainThenLease == P(<< E("a"), X("lease", None), W >>)
PeerThenLease == << E("p"), Op("lease", None), W >>

\* The peer takes the main domain's buffer and writes to it.
MainIdle        == P(<< E("a"), W >>)
PeerLeaseWrites == << Op("lease", None), Op("xwrite", "n"), W >>

\* Witness: must be VIOLATED.  Both domains are in the middle of a run.
NoOverlap == ~(open # None /\ popen)
\* Witness: must be VIOLATED.  The main domain's request was carried out.
NoCrossEdit == ~(PDone /\ \E i \in 1..Len(ptext) : ptext[i] = "m")
=============================================================================
