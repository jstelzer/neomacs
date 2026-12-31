------------------------------- MODULE MCPool -------------------------------
EXTENDS Pool

CONSTANT MCTimers0

MCThreads == {"main"}
MCBuffers == {"b1"}
MCTimerProg == [t \in MCTimers0 |-> << Op("edit", "T") >>]
Prog(p) == [t \in MCThreads |-> p]

\* A function of its argument alone.
MainPure  == Prog(<< Op("set", "x"), P("run", "A"), Op("edit", "a"),
                     P("wait", "A"), Op("wait", None) >>)
TasksPure == [k \in {"A"} |-> << Op("arg", None) >>]

\* A function that reads a variable the command has set.
TasksReadGlobal == [k \in {"A"} |-> << Op("wread", None) >>]
\* A function that sets a variable.
TasksSetGlobal  == [k \in {"A"} |-> << Op("wset", "y"), Op("arg", None) >>]

\* Two tasks: one sets a variable in its worker, the other returns it.
MainTwo  == Prog(<< P("run", "A"), P("run", "B"),
                    P("wait", "A"), P("wait", "B"), Op("wait", None) >>)
TasksTwo == [k \in {"A", "B"} |->
                IF k = "A" THEN << Op("wset", "y") >> ELSE << Op("wread", None) >>]

\* pmap with :fallback t.  The function writes a file and returns a
\* buffer, which cannot be copied back.
MainFb  == Prog(<< P("runfb", "A"), P("waitfb", "A"), Op("wait", None) >>)
TasksFx == [k \in {"A"} |-> << Op("fx", "file"), Op("badret", None) >>]
\* The same function, given something that cannot be copied in.
TasksFxArg == [k \in {"A"} |-> << Op("fx", "file"), Op("arg", None) >>]

\* The second task's value does not depend on where it landed.
BSeesImage == \A i \in 1..Len(obs) : obs[i].task = "B" => obs[i].got.res = "global"

\* Witness: must be VIOLATED.  The task ran while the command was mid-run.
NoOverlap == ~(open # None /\ \E k \in Tasks : tstate[k] = "running")
=============================================================================
