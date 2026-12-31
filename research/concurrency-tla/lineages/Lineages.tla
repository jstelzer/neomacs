------------------------------ MODULE Lineages ------------------------------
(***************************************************************************)
(* Candidate G of jstelzer/neomacs#3: forkable copy-on-write lineages.     *)
(*                                                                         *)
(* A lineage is a Lisp world of its own.  A child starts from its parent's *)
(* world at a cut, and from then on each mutates its own view.  Objects    *)
(* are versions in a store that is never written in place; a lineage's     *)
(* view says which version each of its names refers to.  Lineages talk by  *)
(* messages, publish buffer text to the root against the revision they     *)
(* forked from, hand over one exclusive capability, and retire.            *)
(*                                                                         *)
(* This is the contract in the issue, made small.  It is not a design for  *)
(* pages, heaps or processes.  Within a lineage Lisp runs one operation at *)
(* a time: a lineage's own run is serialized by construction here, and is  *)
(* NOT checked against Baseline.tla.  The open choices are constants; the  *)
(* negative controls of the issue are constants too.                       *)
(***************************************************************************)
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS
    Lineages, Root,
    Parent,         \* [Lineages -> Lineages]: who each is forked from
    ForkPc,         \* [Lineages -> Nat]: the parent's pc from which it may fork
    Names,          \* the names Lisp code holds
    InitVid,        \* [Names -> version]: two names with one version are aliases
    InitStore,      \* Seq(value): the versions at the start
    Prog,           \* [Lineages -> Seq(Op)]
    \* Open: where a fork may cut.  "quiescent": only between commands.
    \* "anywhere": also between an edit and its after-change hook.
    ForkCut,
    \* Open: does a child forked in mid-command inherit the rest of it?
    ChildContinues,
    \* Open: who may perform an external effect.  "inherit": any lineage
    \* whose hook asks.  "owner": the root only.
    ExtPolicy,
    \* Open: how a value is sent.  "copy": the receiver gets a version of its
    \* own.  "handle": the receiver refers to the sender's version.
    MsgPolicy,
    \* Negative controls.
    TornFork,       \* the view and the text are copied at two moments
    AliasCopy,      \* a mutation reaches one alias only
    InPlace,        \* a mutation writes the shared version
    PublishChecked, \* FALSE: publication overwrites whatever the root has
    Reclaim,        \* "last-ref" | "eager": when its creator retires
    RootHookFails,  \* Open, not a control: the root's hook for a published
                    \* edit raises an error
    AcceptStale,    \* an old capability message is honoured
    Redeliver       \* a capability message may be delivered again

None == "none"
Op(o, a) == [op |-> o, arg |-> a]

VARIABLES
    live,       \* [Lineages -> "unborn" | "forking" | "live" | "retired"]
    pc,
    view,       \* [Lineages -> [Names -> version]]
    expect,     \* [Lineages -> [Names -> value]]: what its own history says
                \* each name holds (inherited, written here, or received)
    store,      \* Seq(value): version -> value
    creator,    \* Seq(Lineages): who made each version
    reclaimed,  \* versions whose storage has been given back
    text,       \* [Lineages -> Seq(token)]: its buffer
    hookdue,    \* [Lineages -> tokens]: edits whose after-change hook has
                \* not yet run there
    hooked,     \* [Lineages -> tokens]: edits whose hook has run there, or
                \* in an ancestor before the fork
    ext,        \* Seq([eff, by, ok]): hooks that acted outside every
                \* lineage, and whether each then returned
    rootrev, forkrev,
    pubres,     \* [Lineages -> "none" | "accepted" | "rejected"]
    acked,      \* tokens whose publication was acknowledged
    msgs,       \* values in flight: [to, vid, val]
    capmsgs,    \* capability transfers in flight: [to, epoch]
    has, seen,  \* who holds the capability; the newest epoch each has seen
    obs,        \* Seq([l, name, val]): what each lineage read
    hist,       \* [Lineages -> set of [view, text, due]]: every state it has
                \* been in
    origin      \* [Lineages -> set of [view, text]]: what it started from, once born

core == <<live, pc, view, expect, store, creator, reclaimed, text, hookdue,
          hooked, ext, rootrev, forkrev, pubres, acked, msgs, capmsgs, has,
          seen, obs, origin>>

Alive(l) == live[l] = "live"
Ended(l) == pc[l] > Len(Prog[l])
Cur(l)   == Prog[l][pc[l]]
\* What a fork takes: the values, the buffer, and which hooks are owed.
\* Bindings, handlers and the rest of a command are not in this model.
Snap(l)  == [view |-> view[l], text |-> text[l], due |-> hookdue[l]]
Toks(s)  == {s[i] : i \in 1..Len(s)}
Aliases(l, n) == {m \in Names : view[l][m] = view[l][n]}

Init ==
    /\ live = [l \in Lineages |-> IF l = Root THEN "live" ELSE "unborn"]
    /\ pc = [l \in Lineages |-> 1]
    /\ view = [l \in Lineages |-> InitVid]
    /\ expect = [l \in Lineages |-> [n \in Names |-> InitStore[InitVid[n]]]]
    /\ store = InitStore
    /\ creator = [i \in 1..Len(InitStore) |-> Root]
    /\ reclaimed = {}
    /\ text = [l \in Lineages |-> <<>>]
    /\ hookdue = [l \in Lineages |-> {}]
    /\ hooked = [l \in Lineages |-> {}]
    /\ ext = <<>>
    /\ rootrev = 0
    /\ forkrev = [l \in Lineages |-> 0]
    /\ pubres = [l \in Lineages |-> None]
    /\ acked = {}
    /\ msgs = {}
    /\ capmsgs = {}
    /\ has = [l \in Lineages |-> l = Root]
    /\ seen = [l \in Lineages |-> 0]
    /\ obs = <<>>
    /\ hist = [l \in Lineages |-> IF l = Root THEN {[view |-> InitVid, text |-> <<>>, due |-> {}]} ELSE {}]
    /\ origin = [l \in Lineages |-> {}]

-----------------------------------------------------------------------------
(* Fork. *)

CanCut(p) == ForkCut = "anywhere" \/ hookdue[p] = {}

\* The child's Lisp values: the parent's view, as it is now.
ForkValues(c) ==
    LET p == Parent[c] IN
    /\ c # Root /\ live[c] = "unborn" /\ Alive(p)
    /\ pc[p] >= ForkPc[c] /\ CanCut(p)
    /\ view' = [view EXCEPT ![c] = view[p]]
    /\ expect' = [expect EXCEPT ![c] = expect[p]]
    /\ IF TornFork
       THEN /\ live' = [live EXCEPT ![c] = "forking"]
            /\ UNCHANGED <<text, hookdue, hooked, forkrev, origin>>
       ELSE /\ live' = [live EXCEPT ![c] = "live"]
            /\ text' = [text EXCEPT ![c] = text[p]]
            /\ hookdue' = [hookdue EXCEPT ![c] = IF ChildContinues THEN hookdue[p] ELSE {}]
            /\ hooked' = [hooked EXCEPT ![c] = hooked[p]]
            /\ forkrev' = [forkrev EXCEPT ![c] = IF p = Root THEN rootrev ELSE forkrev[p]]
            /\ origin' = [origin EXCEPT ![c] = {Snap(p)}]
    /\ UNCHANGED <<pc, store, creator, reclaimed, ext, rootrev, pubres, acked,
                   msgs, capmsgs, has, seen, obs>>

\* Negative control: the buffer text is copied later.
ForkText(c) ==
    LET p == Parent[c] IN
    /\ live[c] = "forking" /\ Alive(p) /\ CanCut(p)
    /\ live' = [live EXCEPT ![c] = "live"]
    /\ text' = [text EXCEPT ![c] = text[p]]
    /\ hookdue' = [hookdue EXCEPT ![c] = IF ChildContinues THEN hookdue[p] ELSE {}]
    /\ hooked' = [hooked EXCEPT ![c] = hooked[p]]
    /\ forkrev' = [forkrev EXCEPT ![c] = IF p = Root THEN rootrev ELSE forkrev[p]]
    /\ origin' = [origin EXCEPT ![c] = {[view |-> view[c], text |-> text[p], due |-> hookdue[p]]}]
    /\ UNCHANGED <<pc, view, expect, store, creator, reclaimed, ext, rootrev,
                   pubres, acked, msgs, capmsgs, has, seen, obs>>

-----------------------------------------------------------------------------
(* Lisp inside one lineage. *)

Ready(l) == Alive(l) /\ ~Ended(l) /\ hookdue[l] = {}
Advance(l) == pc' = [pc EXCEPT ![l] = @ + 1]

\* (setcar NAME VAL).  Copy on write: a new version, seen through every
\* alias here and through no name anywhere else.
Set(l) ==
    /\ Ready(l) /\ Cur(l).op = "set"
    /\ LET n   == Cur(l).arg.n
           v   == Cur(l).arg.v
           new == Len(store) + 1
           who == IF AliasCopy THEN {n} ELSE Aliases(l, n)
       IN
       /\ IF InPlace
          THEN /\ store' = [store EXCEPT ![view[l][n]] = v]
               /\ UNCHANGED <<view, creator>>
          ELSE /\ store' = Append(store, v)
               /\ creator' = Append(creator, l)
               /\ view' = [view EXCEPT ![l] =
                             [m \in Names |-> IF m \in who THEN new ELSE @[m]]]
       /\ expect' = [expect EXCEPT ![l] =
                       [m \in Names |-> IF m \in Aliases(l, n) THEN v ELSE @[m]]]
    /\ Advance(l)
    /\ UNCHANGED <<live, reclaimed, text, hookdue, hooked, ext, rootrev,
                   forkrev, pubres, acked, msgs, capmsgs, has, seen, obs, origin>>

\* (setq M N): M now names what N names.
Alias(l) ==
    /\ Ready(l) /\ Cur(l).op = "alias"
    /\ view' = [view EXCEPT ![l][Cur(l).arg.m] = view[l][Cur(l).arg.n]]
    /\ expect' = [expect EXCEPT ![l][Cur(l).arg.m] = expect[l][Cur(l).arg.n]]
    /\ Advance(l)
    /\ UNCHANGED <<live, store, creator, reclaimed, text, hookdue, hooked, ext,
                   rootrev, forkrev, pubres, acked, msgs, capmsgs, has, seen, obs,
                   origin>>

Get(l) ==
    /\ Ready(l) /\ Cur(l).op = "get"
    /\ obs' = Append(obs, [l |-> l, name |-> Cur(l).arg,
                           val |-> store[view[l][Cur(l).arg]]])
    /\ Advance(l)
    /\ UNCHANGED <<live, view, expect, store, creator, reclaimed, text, hookdue,
                   hooked, ext, rootrev, forkrev, pubres, acked, msgs, capmsgs,
                   has, seen, origin>>

\* An edit: the text changes, and the after-change hook is owed.
Edit(l) ==
    /\ Ready(l) /\ Cur(l).op = "edit"
    /\ text' = [text EXCEPT ![l] = Append(@, Cur(l).arg)]
    /\ hookdue' = [hookdue EXCEPT ![l] = @ \cup {Cur(l).arg}]
    /\ rootrev' = IF l = Root THEN rootrev + 1 ELSE rootrev
    /\ Advance(l)
    /\ UNCHANGED <<live, view, expect, store, creator, reclaimed, hooked, ext,
                   forkrev, pubres, acked, msgs, capmsgs, has, seen, obs, origin>>

\* The hook runs.  It asks for an effect outside the lineage.
RunHook(l) ==
    /\ Alive(l) /\ hookdue[l] # {}
    /\ \E t \in hookdue[l] :
         /\ hookdue' = [hookdue EXCEPT ![l] = @ \ {t}]
         /\ hooked' = [hooked EXCEPT ![l] = @ \cup {t}]
         /\ ext' = IF ExtPolicy = "inherit" \/ l = Root
                   THEN Append(ext, [eff |-> t, by |-> l,
                                     ok |-> ~(RootHookFails /\ l = Root /\ t \in acked)])
                   ELSE ext
    /\ UNCHANGED <<live, pc, view, expect, store, creator, reclaimed, text,
                   rootrev, forkrev, pubres, acked, msgs, capmsgs, has, seen,
                   obs, origin>>

\* Publish this lineage's buffer to the root, against the revision it
\* forked from.  The root owes its own hook for what arrives.
Publish(l) ==
    /\ Ready(l) /\ Cur(l).op = "publish" /\ l # Root
    /\ Alive(Root) /\ hookdue[Root] = {}
    /\ IF PublishChecked /\ rootrev # forkrev[l]
       THEN /\ pubres' = [pubres EXCEPT ![l] = "rejected"]
            /\ UNCHANGED <<text, hookdue, rootrev, forkrev, acked>>
       ELSE LET new == Toks(text[l]) \ Toks(text[Root]) IN
            /\ pubres' = [pubres EXCEPT ![l] = "accepted"]
            /\ text' = [text EXCEPT ![Root] = text[l]]
            /\ hookdue' = [hookdue EXCEPT ![Root] = new]
            /\ rootrev' = rootrev + 1
            /\ forkrev' = [forkrev EXCEPT ![l] = rootrev + 1]
            /\ acked' = acked \cup new
    /\ Advance(l)
    /\ UNCHANGED <<live, view, expect, store, creator, reclaimed, hooked, ext,
                   msgs, capmsgs, has, seen, obs, origin>>

\* Send what NAME holds to another lineage.
Send(l) ==
    /\ Ready(l) /\ Cur(l).op = "send"
    /\ msgs' = msgs \cup {[to |-> Cur(l).arg.to, vid |-> view[l][Cur(l).arg.n],
                           val |-> store[view[l][Cur(l).arg.n]]]}
    /\ Advance(l)
    /\ UNCHANGED <<live, view, expect, store, creator, reclaimed, text, hookdue,
                   hooked, ext, rootrev, forkrev, pubres, acked, capmsgs, has,
                   seen, obs, origin>>

\* Receive into NAME.  Blocks until something has come.
Recv(l) ==
    /\ Ready(l) /\ Cur(l).op = "recv"
    /\ \E m \in msgs :
         /\ m.to = l
         /\ msgs' = msgs \ {m}
         /\ IF MsgPolicy = "handle"
            THEN /\ view' = [view EXCEPT ![l][Cur(l).arg] = m.vid]
                 /\ expect' = [expect EXCEPT ![l][Cur(l).arg] = m.val]
                 /\ UNCHANGED <<store, creator>>
            ELSE /\ store' = Append(store, m.val)
                 /\ creator' = Append(creator, l)
                 /\ view' = [view EXCEPT ![l][Cur(l).arg] = Len(store) + 1]
                 /\ expect' = [expect EXCEPT ![l][Cur(l).arg] = m.val]
    /\ Advance(l)
    /\ UNCHANGED <<live, reclaimed, text, hookdue, hooked, ext, rootrev, forkrev,
                   pubres, acked, capmsgs, has, seen, obs, origin>>

\* Hand the capability to another lineage.
Xfer(l) ==
    /\ Ready(l) /\ Cur(l).op = "xfer" /\ has[l]
    /\ has' = [has EXCEPT ![l] = FALSE]
    /\ capmsgs' = capmsgs \cup {[to |-> Cur(l).arg, epoch |-> seen[l] + 1]}
    /\ Advance(l)
    /\ UNCHANGED <<live, view, expect, store, creator, reclaimed, text, hookdue,
                   hooked, ext, rootrev, forkrev, pubres, acked, msgs, seen, obs,
                   origin>>

\* Wait until the capability is held.
Hold(l) ==
    /\ Ready(l) /\ Cur(l).op = "hold" /\ has[l]
    /\ Advance(l)
    /\ UNCHANGED <<live, view, expect, store, creator, reclaimed, text, hookdue,
                   hooked, ext, rootrev, forkrev, pubres, acked, msgs, capmsgs,
                   has, seen, obs, origin>>

Retire(l) ==
    /\ Ready(l) /\ Cur(l).op = "retire"
    /\ live' = [live EXCEPT ![l] = "retired"]
    /\ has' = [has EXCEPT ![l] = FALSE]
    /\ Advance(l)
    /\ UNCHANGED <<view, expect, store, creator, reclaimed, text, hookdue, hooked,
                   ext, rootrev, forkrev, pubres, acked, msgs, capmsgs, seen, obs,
                   origin>>

-----------------------------------------------------------------------------
(* The world between lineages. *)

DeliverCap ==
    \E m \in capmsgs :
        /\ Alive(m.to)
        /\ capmsgs' = IF Redeliver THEN capmsgs ELSE capmsgs \ {m}
        /\ IF AcceptStale \/ m.epoch > seen[m.to]
           THEN /\ has' = [has EXCEPT ![m.to] = TRUE]
                /\ seen' = [seen EXCEPT ![m.to] = IF m.epoch > @ THEN m.epoch ELSE @]
           ELSE /\ Redeliver = FALSE /\ UNCHANGED <<has, seen>>
        /\ UNCHANGED <<live, pc, view, expect, store, creator, reclaimed, text,
                       hookdue, hooked, ext, rootrev, forkrev, pubres, acked,
                       msgs, obs, origin>>

Referenced(v) ==
    \/ \E l \in Lineages, n \in Names : live[l] \in {"forking", "live"} /\ view[l][n] = v
    \/ \E m \in msgs : m.vid = v /\ MsgPolicy = "handle"

ReclaimVersion ==
    \E v \in (1..Len(store)) \ reclaimed :
        /\ IF Reclaim = "eager" THEN live[creator[v]] = "retired" ELSE ~Referenced(v)
        /\ reclaimed' = reclaimed \cup {v}
        /\ UNCHANGED <<live, pc, view, expect, store, creator, text, hookdue,
                       hooked, ext, rootrev, forkrev, pubres, acked, msgs,
                       capmsgs, has, seen, obs, origin>>

Step ==
    \/ \E l \in Lineages :
          \/ ForkValues(l) \/ ForkText(l)
          \/ Set(l) \/ Alias(l) \/ Get(l) \/ Edit(l) \/ RunHook(l) \/ Publish(l)
          \/ Send(l) \/ Recv(l) \/ Xfer(l) \/ Hold(l) \/ Retire(l)
    \/ DeliverCap \/ ReclaimVersion

\* Every state a lineage is in goes into its history.
Remember ==
    hist' = [l \in Lineages |->
               IF live'[l] = "live"
               THEN hist[l] \cup {[view |-> view'[l], text |-> text'[l],
                                   due |-> hookdue'[l]]}
               ELSE hist[l]]

Next ==
    \/ Step /\ Remember
    \/ ~ENABLED Step /\ UNCHANGED <<core, hist>>

\* One lineage's own steps, its birth included.
Own(l) ==
    \/ ForkValues(l) \/ ForkText(l)
    \/ Set(l) \/ Alias(l) \/ Get(l) \/ Edit(l) \/ RunHook(l) \/ Publish(l)
    \/ Send(l) \/ Recv(l) \/ Xfer(l) \/ Hold(l) \/ Retire(l)

LSpec == Init /\ [][Next]_<<core, hist>>

\* Each lineage that can step does.  Nothing is assumed about messages.
FairLSpec == LSpec /\ \A l \in Lineages : WF_<<core, hist>>(Own(l) /\ Remember)

-----------------------------------------------------------------------------
(* What the issue asks to be checked. *)

\* A child starts from a state its parent was actually in.
CoherentCut ==
    \A c \in Lineages : origin[c] \subseteq hist[Parent[c]]

\* Local physics and noninterference in one statement: every name holds
\* what this lineage's own history says it holds.
LocalPhysics ==
    \A l \in Lineages, n \in Names :
        (Alive(l) /\ view[l][n] \notin reclaimed) => store[view[l][n]] = expect[l][n]

\* Names that began as aliases still are.
AliasesHold ==
    \A l \in Lineages, m, n \in Names :
        (Alive(l) /\ InitVid[m] = InitVid[n]) => view[l][m] = view[l][n]

\* No live lineage, and no handle in flight, refers to reclaimed storage.
NoDangling ==
    /\ \A l \in Lineages, n \in Names : Alive(l) => view[l][n] \notin reclaimed
    /\ \A m \in msgs : MsgPolicy = "handle" => m.vid \notin reclaimed

\* No effect outside the lineages happens twice.
NoDuplicateEffect ==
    \A i, j \in 1..Len(ext) : ext[i].eff = ext[j].eff => i = j

\* Between commands, every edit in a lineage's buffer has had its hook
\* run there, or in an ancestor before the fork.
HooksAccounted ==
    \A l \in Lineages :
        (Alive(l) /\ hookdue[l] = {}) => Toks(text[l]) \subseteq hooked[l]

\* An acknowledged publication is in the root's buffer.  "Acknowledged"
\* here means the text was accepted.  It is said before the root's hook
\* for that text has run.
NoLostPublished == acked \subseteq Toks(text[Root])

\* The stronger reading of an acknowledgment: the root's hook for the text
\* ran and returned.
AcceptedMeansCompleted ==
    hookdue[Root] = {} =>
        \A t \in acked : \E i \in 1..Len(ext) :
            ext[i].eff = t /\ ext[i].by = Root /\ ext[i].ok

OneHolder == Cardinality({l \in Lineages : has[l]}) <= 1

=============================================================================
