---------------------------- MODULE MCLineages -----------------------------
EXTENDS Lineages

MCLineages == {"p", "c1", "c2"}
MCNames == {"x", "y", "z"}
\* x and y are two names for one cons; z is another.
MCInitVid == [n \in MCNames |-> IF n = "z" THEN 2 ELSE 1]
MCInitStore == << "init", "init" >>
MCParent == [l \in MCLineages |-> "p"]
At(a, b) == [l \in MCLineages |-> IF l = "c1" THEN a ELSE IF l = "c2" THEN b ELSE 0]
Progs(p, c1, c2) == [l \in MCLineages |-> IF l = "p" THEN p ELSE IF l = "c1" THEN c1 ELSE c2]
S(n, v) == Op("set", [n |-> n, v |-> v])
G(n) == Op("get", n)
E(t) == Op("edit", t)

Reads(l, n) == {obs[i].val : i \in {j \in 1..Len(obs) : obs[j].l = l /\ obs[j].name = n}}

\* Aliases: the child writes through x and reads through y; the parent and
\* the sibling read.
AliasProgs == Progs(<< G("x"), S("z", "pz"), G("y") >>,
                    << S("x", "c1"), G("y"), G("x") >>,
                    << G("x"), G("y") >>)
AliasFork == At(1, 1)

\* An alias made after the fork: the child points z at the cons x names,
\* writes through z and reads through x and y.
DynProgs == Progs(<< G("x") >>,
                  << Op("alias", [m |-> "z", n |-> "x"]), S("z", "v"), G("x"), G("y") >>,
                  << G("x") >>)
DynFork == At(1, 1)
\* Witness: must be VIOLATED.
NoDynamicAliasWrite == ~("v" \in Reads("c1", "x") /\ "v" \in Reads("c1", "y"))

\* A fork while the parent is changing a value and its buffer.
CutProgs == Progs(<< S("x", "a"), E("t1"), S("x", "b"), E("t2") >>, << G("x") >>, <<>>)
CutFork == At(1, 99)

\* A fork between an edit and its hook.
MidProgs == Progs(<< E("t1"), G("x") >>, << G("x") >>, <<>>)
MidFork == At(2, 99)

\* Siblings edit the buffer they inherited and both publish.
PubProgs == Progs(<< E("base") >>,
                  << E("one"), Op("publish", None) >>,
                  << E("two"), Op("publish", None) >>)
PubFork == At(2, 2)

\* A lineage makes a value, sends it, and retires; the receiver reads it.
SendProgs == Progs(<<>>,
                   << S("z", "made"), Op("send", [to |-> "c2", n |-> "z"]),
                      Op("retire", None) >>,
                   << Op("recv", "z"), G("z") >>)
SendFork == At(1, 1)

\* The capability goes from the root to c1 and on to c2.
CapProgs == Progs(<< Op("xfer", "c1") >>,
                  << Op("hold", None), Op("xfer", "c2") >>,
                  << Op("hold", None) >>)
CapFork == At(1, 1)

\* One lineage waits for a message that never comes; its sibling works.
BlockProgs == Progs(<<>>, << Op("recv", "z") >>, << S("x", "c2"), G("x") >>)
BlockFork == At(1, 1)


\* The sibling that has work to do finishes it.
SiblingFinishes == <>(pc["c2"] > Len(Prog["c2"]))

\* Witnesses: must be VIOLATED.
\* The child saw its own write through the other alias.
NoLocalAliasWrite == "c1" \notin Reads("c1", "y")
\* A sibling finished while the other was blocked.
NoSiblingProgress == ~(pc["c2"] > Len(Prog["c2"]) /\ live["c1"] = "live" /\ pc["c1"] = 1)
\* A publication was rejected.
NoRejection == \A l \in Lineages : pubres[l] # "rejected"
\* The receiver read what was sent.
NoReceipt == "made" \notin Reads("c2", "z")
\* Storage was given back.
NoReclaim == reclaimed = {}
\* The capability reached c2.
NoHandover == ~has["c2"]

\* GNU's make-thread, lowered onto a lineage: the parent sees what the
\* child set (oracle probes thread-shares-object-identity and
\* thread-setq-of-global-is-shared).
ParentSeesChild ==
    (pc["c1"] > Len(Prog["c1"]) /\ live["c1"] = "live") => store[view["p"]["x"]] = "c1"
=============================================================================
