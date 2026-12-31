# Which Elisp workloads can make independent progress?

**TLA+ research plan for [jstelzer/neomacs#3](https://github.com/jstelzer/neomacs/issues/3) · 2026-12-30**

For each workload, find **where a second execution can make progress,
what it can publish, and which legacy observation first changes**.
[Issue #1](https://github.com/jstelzer/neomacs/issues/1) supplies the
blocked-neighbor and stale-generation examples. Isolation is one of six
hypotheses. A domain has no prescribed relationship to a thread, process,
heap, editor window or host.

**Status.** [Runtime inspection](boundaries.md) and
[GNU source, batch probes and a small TLC calibration](evidence.md)
are complete for the slices described there. The comparison below is
planned. No policy has been qualified or selected.

The calibration gives a useful test of any proposed boundary. In a
temporary buffer, an after-change hook logs the new text and signals an
error. A second Lisp thread also logs the text. Both can see `"x"`
and leave the same final buffer while the order is wrong.

| What the hook does before signaling | Allowed log suffix after the two hooks have logged |
| --- | --- |
| Continues without releasing the turn | Error, then reader |
| Joins the reader | Reader, then error |
| Yields | Either order |

These are the reference script's alternatives. The [direct runs](evidence.md#p3-insert-observe-signal-and-join)
saw one order for yield. [HookTrace.tla](HookTrace.tla) reaches both.
Treating an entire command as atomic loses the join case. Allowing a
switch after every primitive admits an extra observation in the first case.
Rolling back all errors loses the edit in every case.

## 1. Reference semantics

A **world** is a namespace of shared Lisp locations and identities. An
**execution** is a continuation with its own dynamic environment. A
**domain** controls scheduling or access according to the policy. A
**resource** is a buffer, mutable cell, symbol location or host service.
Its owner controls write access. A **command** is
a finite script with a logical invocation ID that survives retries.
A hook or timer has its own frame and a parent invocation. Several
executions can inhabit one world.

### Fixed legacy surface

Define two legacy workloads. **L0** is one execution in one world, including
nested hooks and a timer serviced inside a wait. **L1** adds ordinary
cooperative Lisp threads in that same world, sharing buffers, globals and
cons identity. Replay both under every policy. **X** labels separately
declared experiments with explicit transfers, versioned reads, retries,
asynchronous completion or retirement. A policy can support L0 and require
a fallback for L1. Record that distinction before examining results.
An X run cannot discharge an L1 obligation.

Use a serialized reference relation `R`, independent of each candidate's
admission and conflict checks. Its scripts are finite, with the following
rules grounded in the [pinned source and probes P1–P4](evidence.md).

1. **Dispatch.** Initially one shared store, empty stacks and queues except
   the scenario's inputs, live objects at generation zero, and at most one
   running execution. A foreground command targets the selected window's
   buffer at command input boundaries. Model ordinary successful dispatch
   as pre-command hook, body, post-command hook, completion. Background
   thread work does not receive those interactive hooks.
2. **Turns.** One execution runs Lisp until it returns, yields or enters a
   designated releasing wait. A live join parks until its target exits in
   the signal-free slice. A contended mutex, condition wait or blocking
   select may release the turn. A plain yield permits immediate reacquisition.
   No switch follows merely from a read, allocation, edit, hook entry or
   completion of a model step. Distinguish an owner stalled **holding** its
   turn from a parked execution **releasing** it. Event arrival can occur
   independently. It cannot execute Lisp by itself.
3. **Bindings.** Use a plain special `g` and a symbol `l` with an existing
   local slot in buffer `a` and only a default in `b`. Select the location
   first, using `current[e]` or the explicit default. Resolve that location
   to the top matching binding of execution `e`, else its shared base.
   `let` pushes a location/value pair, `setq` writes the resolved slot, and
   unwind pops it on return or error. A new thread starts with the parent's
   current buffer and its own empty dynamic stack. A resumed parent sees its
   bindings again. Popping them reveals intervening base writes (P1).
4. **Identity.** Slots point to objects. `eq` compares identities, `equal`
   compares payloads for the simple conses here. `setcar` changes what all
   aliases observe. Passing a result through join preserves the identity
   tested in P2. A fresh equal copy has its own mutation history.
5. **Edits and effects.** For one nonempty insert without deferral or hook
   inhibition, run the before hook, append a unique edit token to the
   authoritative buffer and advance its abstract revision, then run the
   after hook. The before hook observes the old text and the after hook
   can observe the new text. A signal after publication leaves that edit
   visible (P3). An emitted external effect, such as starting work, also
   survives error or retry. Track effect occurrences by invocation and
   call site independently of attempt number.
6. **Nested execution.** A synchronous hook runs on the caller's stack.
   It can itself reach an explicit release point. A due one-shot timer may
   run at an eligible service point in the waiting execution's environment.
   Save and restore the timer's entry current buffer while it remains live
   (P4). `set-buffer` changes the execution's target independently of window
   selection. Only explicit save/restore scopes restore it. Model a nested
   call returning to its waiting frame before the parent can finish.

The turn rules, scripts, logical revisions, non-replayable effect tokens
and service opportunities are abstractions. The edit revision counts
this script's publications, independent of actual modification tick values.
Exclude arbitrary Lisp, alias retargeting, buffer death during restoration,
indirect buffers, combined changes, full error recovery, weak references,
memory ordering, GC algorithms, JIT internals, GUI transport and networking.
Add a dimension only when a concrete trace depends on it.

### Observable refinement

For a fixed script, initial alias graph and external **input** sequence,
project a run onto the observations available to that script. Keep
invocation and visible completion order, results or error symbol and data,
ordered edit publications, callback entry/exit and reads, observable
binding/current/selected values, identity tests and irreversible effects.
Retain final reachable contents and alias relationships up to consistent
renaming of fresh IDs. Hide internal queues, grants, validation failures
and retries only when they have produced no visible event. Include any
visible refusal. Do not invent a global order between private observations
in separate worlds. Use an explicit common observer when order matters.

For each claimed legacy surface require **every** candidate prefix to
match **some** prefix of `R` for those inputs. At termination require a
matching completed reference state. Keep the same observation function
for all candidates. Check coverage of required inputs, completions and
distinguishing orders separately. Trace inclusion alone accepts a policy
that never runs. If claiming equivalence, check reverse inclusion too.

For small scripts, enumerate allowed words as in P3. For branching scripts
keep a set of possible reference states as an auxiliary monitor. Start
with the closure of reference initial states under invisible steps. For
each visible event, take every matching reference successor and close
again. Internal candidate steps leave the set unchanged. Flag an empty
set and retain the shortest unmatched prefix. Never use the monitor as a
guard. Pairing each run with just one arbitrary reference schedule would
reject valid interleavings. Compare progress separately from finite prefixes.

## 2. Common model and controlled changes

Keep a small state record per scenario. Start at the low bounds and
increase one dimension at a time. Store stable IDs in observable history
as inert data, so recording an observation cannot keep an object alive.

| State | Initial bounds and meaning |
| --- | --- |
| `domain, turn, pc, wait, stack` | 2 execution slots, 1–2 domains, 2 commands, 1 nested callback. Use a third domain or command only for a service, competing request or independent bystander. |
| `current, selected, base, dyn` | 1–2 buffers, one selected window per world, symbols `g,l`, at most 2 dynamic frames per execution. Values drawn from the P1 labels. |
| `owner, cells, refs, pins` | 2 cons IDs, 2 payloads, a third ID for copying if needed. Two buffers can alias one cons. Include a property reference in the snapshot case. |
| `editLog, rev, published, view` | Empty then at most two distinct append tokens per buffer, revisions 0–2. A view carries the resource, version and payload it read. |
| `pending, queue, timer, epoch` | At most one outstanding call per execution plus one nested call, one one-shot timer, FIFO capacity 1 then 2 per destination, one retirement and replacement (epochs 0,1). |
| `observations, effects, outcome` | One terminal slot per invocation. Count each effect occurrence through 2, where 2 means duplicate. Use finite script lengths for histories. |

An offer can be refused before admission. For admitted work use
**Admit → Run or Cancel → Settle → Observe**. Admission creates an
obligation to report rejection, cancellation, error or success exactly
once. Keep publication separate from settlement and delivery. For
example, a published edit can precede an error. A cancel request can
lose to dispatch. Late cleanup may release an old pin but cannot
authorize a reply to a new incarnation.

Only enable actions a policy needs. Include separate steps for sending,
dispatching and replying, acquiring and releasing authority, reading and
publishing a version, committing or aborting a staged change, and
retiring or reclaiming an object. Separate validation from installation
in a faulty variant to expose a check/use race. The common observer
records what actually happened, including a wrong write. It must never
filter out an unsafe transition.

### Six comparable hypotheses

Fix inputs, logical sharing requirements, observer, queue bounds and
scheduler profile. Change the access policy. Declare unsupported operations
and fallback routes in advance. Compare native and fallback runs separately.
These first variants make the families testable. Other variants can
produce different outcomes.

| Policy | First rule to check | Discriminating question |
| --- | --- | --- |
| A · Serialized | One shared world, one Lisp turn, releases as in `R`. Implement the turn guard independently of the reference monitor. | Does a parked owner let work through that a stalled holder prevents? |
| B · Isolated | Each domain serializes its own world. Copy value graphs preserving aliases within one message. Route mutation to the owner by correlated request. Refuse raw foreign references. | Which joins, hooks or shared identities require co-location or an explicit change in meaning? |
| C · Single writer | Only a resource's designated owner writes it. Reserve owners one at a time in script order and retain reservations through the joint update. | Do opposite requests or callbacks form a cycle? Rerun with a fixed resource order, then test re-entry separately. |
| D · Snapshots | Keep A's writer turn. Readers can pin immutable versions without it. A derived write must validate its base at publication or report conflict. | Can a reader finish while a writer stalls? Does a retained property alias invalidate an otherwise stable view? |
| E · Optimistic | Stage writes privately. Validate the full read and write dependencies, including aliased objects and symbols, and install atomically. Retry pure work once, then report conflict. | What if an effect must occur before validation? Compare refusal before emission with deferred emission and check hook order. |
| F · Hybrid | Keep all L0/L1 work on A. Explicit X work uses private state. Only requests through the legacy turn can affect legacy state. | Can a worker finish pure work while legacy execution stalls? What if completion needs a legacy hook or write? |

Compare C's ordered variant with the same inputs and one fewer possible
source of circular waits. Check callbacks even if the simple case passes.
For E, separately force a conflict after an already issued effect and
allow no automatic replay in the guarded variant. Record any exposed
partial outcome. For B and F, run the identical shared-alias input before
trying a value-only workload. Quietly replacing the alias with two copies
changes the question. Compare combinations only after a trace identifies
an unresolved trade-off.

[SQLite's snapshot upgrade example](https://sqlite.org/isolation.html)
motivates D's stale-write case. [Clojure's transaction guidance](https://clojure.org/reference/refs)
motivates E's replay test. Both inform experiment design. GNU evidence
defines the legacy observations.

## 3. Properties and progress assumptions

### Safety on every run, without fairness

* **S1 · References and authority.** Every usable reference reaches an
  unreclaimed allocation of the right generation. Retirement forbids
  new grants. Existing pins can retain read access. Recompute
  reachability from buffers, symbols, bindings, active and parked frames,
  snapshots, in-flight payloads, callbacks and undelivered results. Check
  this independently of the policy's root bookkeeping. Only a current
  grant or owner can write. A copied value grants no source authority.
* **S2 · History and settlement.** Replaying authoritative append tokens
  reconstructs the buffer. Every acknowledged edit occurs exactly once,
  in publication order. Every required commit precedes its success.
  No rejected or aborted attempt reports success. A declared atomic abort
  exposes no staged write. No effect site fires twice for one logical call.
  An irreversible effect cannot be erased by cancellation or abort.
  Check versions and authorizations at the actual write. For a promised
  atomic pair, no observer can see half.
* **S3 · Execution state.** Every binding read matches the active
  execution's location and stack. On resume keep its continuation and
  current buffer, allowing only scripted changes. Check proper nesting
  of callback entry, exit and unwind.
* **S4 · Lifetime and capacity.** Every accepted reply matches a live request ID,
  domain generation and attempt. Revoked grants cannot publish. Only
  the matching release discharges a pin. No accepted item disappears
  on overflow, cancellation or retirement. Check capacity and an
  explicit full-queue outcome, including for blocked senders.

**K · Conditional compatibility** checks the reference projection for
L0 and L1 even when a divergence is expected. X has an explicit contract
and an accompanying account of the first changed legacy observation.
Do not weaken S1–S4 for X. An older version read within its advertised
scope differs from an invalid write to the current version.

### Progress in separate configurations

| Check | Obligation and assumptions |
| --- | --- |
| P · Deadlock | Keep TLC deadlock detection enabled. Give fully settled states a self-loop, including explicit failure. Find closed sets of mutually waiting calls with no escape even if a bystander can run. Diagnose absence of environmental input separately. |
| Q · Settlement | For each logical ID, `Accepted(i) ~> Terminal(i)`. Check observation by a live requester and retirement of unneeded pins separately. Require live services, returned external waits, bounded callback work and delivery of queued replies. No assumption that a desired commit occurs. |
| I · Independence | Hold one unrelated domain stopped indefinitely. For a promised independent, valid, uncancelled script require `Ready(j) ~> Successful(j)` with admission included. Repeat from already accepted work. Do not assume recovery of the stopped owner. |
| W · Backpressure | Under sustained fullness, an offered item gets the advertised refusal or waits without disappearing. Under eventual drain, check progress of each blocked sender. Test starvation of a particular ID even when aggregate throughput continues. |

Define independence from the script **before** assigning owners. Expand
reads and writes through aliases, hooks and required services. Neither
command may write a location the other reads or writes, depend on the
other's reply or require the stalled service. A policy that sends both
through one new gate has introduced a dependency. Keep that outcome
visible in I. Apply Q to responsive environments and I to the healthy
workload in the permanent-stall run. A permanent stall can disable
every transition. Retain that trace and classify which work was owed.
Test nonblocking reads of an already pinned version as a separate,
explicit progress promise even if the current version is contested.

Run an unfair control first. Then add weak fairness per continuously
enabled local step, service/dequeue and delivery for each **live**
participant. For instance, `WF_vars(Deliver(i))` covers a continuously
deliverable reply. It cannot force a blocked service to create the reply.
Specify the release of finite environment waits separately.
Keep the permanently blocked participant outside those assumptions.
Use strong fairness on a particular intermittently enabled grant only
as a labeled sensitivity test. A claim that needs it is conditional.
Never assume fairness of success or use fairness of `Next` as a substitute
for serving a particular caller. See [Lamport on starvation and fairness](https://lamport.azurewebsites.net/tla/tutorial/session9.html).

Use a cyclic model for repeated contention. Keep one distinguished
pending caller, a replenished competitor and a `stale` flag set by
an intervening write and cleared by a fresh read. Replace unbounded
histories with finite monitors. Do not wrap versions or identities
while old references survive. Run finite retry budgets and unlimited
retry cycles separately. Confirm the abstraction preserves the conflict
being studied against a two-attempt trace. A finite cap must not force
the success or failure used to argue starvation freedom.

## 4. Experiment matrix

Run each row against A–F with the common safety checks. Keep the script
and its input contract fixed across each comparison. A refusal, fallback
or inability to express the input gets its own result. The last column
gives a deliberate fault or contrasting run to establish sensitivity.

| ID | Schedule or distinguishing input | Additional checks | Control |
| --- | --- | --- | --- |
| 00 | L0 read, bind, select and insert plus P4. L1 adds P1–P3 with the same initial aliases across policies. | K, Q | Preempt before the after hook or roll back its error as in the calibration |
| 01 | Two disjoint edits. Stall one execution before publication, first holding its authority, then parked. Repeat with a shared service. | I, Q | Force every publish through one stopped owner |
| 02 | Two writers target one initially empty buffer. Each reports the text it read and requests a distinct append. | K, Q | Overwrite from a stale base after a competing acknowledgement |
| 03 | Read revision 0, advance to 1, re-read and attempt a derived write. Include a fresh reader after acknowledgement and a pinned reader during a writer stall. | K, read progress | Omit the base check or yield between check and installation |
| 04 | Buffers alias a cell. Retain a view, mutate through the other buffer, drop the last ordinary root, collect, read, release, collect again. | K, Q | Omit a suspended or snapshot root. Also run with equal distinct cells. |
| 05 | Bind in `a`, switch to `b`, service a timer during a wait, invoke a hook and resume. A peer updates the base. | K, Q | Use the scheduler's last binding or registration-time buffer |
| 06 | Request resources `a,b` and `b,a`. Try a read between publications. Distinguish a legacy two-step script from an X atomic-pair promise. | P, K, Q | Retain the first grant while waiting in opposite order |
| 07 | Caller waits on service, service synchronously calls caller back. Add a third runnable bystander. | P, K, Q | Disable re-entry while waiting, then allow one nested dispatch |
| 08 | Hook emits a unique external token, another command invalidates a dependency, first command attempts to finish. | K, Q | Blindly retry the effectful prefix, then defer the effect and check its order |
| 09 | Cancel or retire before dispatch, after effect, before commit or before reply. Reuse a request slot in epoch 1, deliver old reply and release. | Q, P | Match only the slot or let the old release free the replacement's pin |
| 10 | Fill a mailbox, slow or stop the consumer, then drain. Repeat with continual contention and a selected victim. | W, I, P, Q | Drop accepted work, run an unfair sender, or force perpetual invalidation |

Treat contested schedules as reachability targets. For example, in 02
offer both `ReadBase → Append → Acknowledge` scripts at revision 0.
Expose the saved text at completion, keeping revision numbers internal.
Look for both reads before either publication. If unreachable, locate the
serialization point. If reachable, distinguish two preserved appends,
an explicit conflict, and two successes with only one token. The last
case fails S2. Check K separately because some histories preserving both
tokens may still expose an impossible pair of reads. Run the same test
with `Yield` inserted after each read to isolate the scheduling rule.

### Evidence of concurrency

For each script distinguish **possible** from **guaranteed under assumptions**.
Check admission and whether the disputed race is reachable. Search for two domains
simultaneously authorized to take distinct useful steps. Record whether
each step remains enabled after the other and whether both orders reach
equivalent resource states. Preserve observable ordering differences in K.
For disjoint work, freeze the first owner and record the furthest phase
the second can reach without its participation.

Report separate witnesses for local computation, reading a published
version, independent mutation, publication and observed success. Identify
every shared grant, commit, callback, host or reclamation dependency on
that path. Report concurrent authority counts by phase and required
coordination events per witness. Two pending commands, serialized turns
that alternate, or successful enqueue followed by refusal establish no
independent completion. A reachability witness alone cannot prove I.
There is no timing or speedup inference.

## 5. Execution and reporting plan

1. **Calibrate.** Reproduce the [P3 TLC run and controls](evidence.md#tlc-calibration-for-p3).
   Extend the independent reference words to P1, P2 and P4. Require
   each observed word, intended branch and broken variant to be reachable
   before comparing policies.
2. **Build the common experiment.** Proposed modules are `Scripts.tla`
   for inputs, `Reference.tla` for `R`, `Policies.tla` for A–F,
   `Checks.tla` for projections and properties, and `Experiment.tla` for
   composition. Begin with 00–02. Enumerate `Next` over actor and action,
   with no production code. Add 03–05, then 06–09, then cyclic 10.
   A shared configuration names the scenario, bounds, surface and fault.
   Vary the policy constant, then the scheduler profile in separate runs.
3. **Check in passes.** Use `INIT Init` and `NEXT Next` for invariants
   and reachability. To obtain a witness, check the negation of a target
   predicate as a separate invariant and retain the violating trace.
   If a witness is absent, distinguish structural exclusion from
   missing stimulus by replaying the input with the disputed guard
   removed. Never count an unreachable antecedent as positive evidence.
   Use `SPECIFICATION FairSpec`
   and `PROPERTY` for each progress obligation. Define
   `FairSpec == Init /\ [][Next]_vars /\ Environment /\ Fairness`.
   Check for reachable fair behavior under each environment. Avoid symmetry
   reduction on liveness runs and constraints that prune full queues or
   bad outcomes. See [TLC model settings](https://tla.msr-inria.inria.fr/tlatoolbox/doc/model/overview-page.html)
   and [Lamport and Merz on refinement and auxiliary variables](https://lamport.azurewebsites.net/pubs/auxiliary.pdf).
4. **Retain evidence.** Use the [calibration command](evidence.md#tlc-calibration-for-p3)
   with the proposed `Experiment.tla` and one saved `.cfg` per run.
   Record source revision, jar hash, JVM, invocation, constants, input,
   coverage, exit, generated/distinct states, depth, first failing
   prefix or looping suffix, and final observations. Minimize a failure
   one dimension at a time and replay against A and the unchanged control.
   Change only the disputed assumption and rerun. Label the explanation
   policy-specific, scheduler-dependent, bound-dependent or unresolved.

Create one record per **policy × scenario × property × surface × profile**.
Separate support (`native / coordinated / fallback / rejected / unspecified`)
from evidence (`witness / holds within bounds / violated / vacuous /
inconclusive / not run`). Include a link to the trace, first divergence,
affected operation and observer, local or global scope, reversibility,
detectability, who opts in, assumptions and operational costs. Preserve
timeouts and state-space exhaustion as inconclusive.

| Consequence | Example classification rule |
| --- | --- |
| T0 · Transparent | No relevant observable change on the stated surface with the required progress. |
| T1 · Operational cost | Same semantics with copying, pinned history, coordination or serial fallback. Record where work queues. |
| T2 · Explicit compromise | A caller knowingly requests a stale-capable read, async result or bounded conflict response. |
| T3 · Legacy break | A legacy alias, synchronous hook order or supported operation requires adaptation or disappears. |
| T4 · Invalid variant | Safety fails, or deadlock or starvation violates a promised progress contract under its own assumptions. |

Classify consequences per observation. For example, a stale read might be
T2 in X and T3 in L1. Silently publishing against an invalid revision is
T4 under the checked-write contract. A refusal can settle an obligation
without delivering useful work. No aggregate score follows from these labels.

**Exit criterion.** Publish the matrix, replayable controls and minimal
counterexamples, then a short synthesis of which workloads can overlap,
what still serializes, what each preservation strategy costs and which
questions remain open. Compare Pareto trade-offs only for equal workloads
and assumptions. State which variants are invalid, under-specified or too
expensive to explore. A clean finite run cannot establish full Elisp
compatibility, unbounded progress, real-world performance or a preferred
architecture.
