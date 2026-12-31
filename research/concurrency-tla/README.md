# Concurrency boundary study (jstelzer/neomacs#3)

Research only. Nothing here is built into Neomacs.

## Layout

- `plan/`: the earlier research plan for issue #3, a source inspection of
  where the runtime already draws boundaries, four GNU probes, and a small
  TLC calibration (`HookTrace.tla`, three configurations) of hook order
  against a second Lisp thread. Written before the models here and kept as
  it was. Where the two differ, this README is the later one: the plan
  lists six policies and proposes module names that were not used, records
  a different `tla2tools.jar`, and its Neomacs observations and line
  anchors are from the tree at `1e423c3031`. `run.sh` does not run it; its
  three configurations were rerun with the TLC pinned here and gave the
  verdicts and state counts in `plan/evidence.md`.
- `oracle/worker-pool.el`, `worker-pool.neo809.out`: probes of the worker
  pool in upstream draft PR #809, and their output on a build of it.
- `oracle/reentry.el`: probes for where GNU Emacs lets other Lisp run inside
  a command. `reentry.gnu.out` is the attested GNU Emacs 31.1 oracle
  (`macos-ns`), `reentry.neo.out` is Neomacs at `1e423c3031`.
- `baseline/Baseline.tla`: the serialized reference. Each rule names the probe
  it rests on.
- `baseline/MCTimer.tla`, `MCThreads.tla`, `MCObject.tla`, `MCHook.tla`,
  `MCError.tla`: five scenarios.
- `isolates/Isolates.tla`: the isolate-and-proposal design of
  `docs/neovm-rfc-modular-multithread.md`, laid over the reference.
  `MCIsolate.tla` (one worker), `MCRace.tla` (two workers, a hook that
  waits), `MCLoop.tla` (a command loop that never ends), `MCRetry.tla` (a
  worker that retries against a buffer that keeps changing), `MCStream.tla`
  (a worker that never stops proposing) and `MCPatchHook.tla` (change hooks
  that fail or wait under a proposal) are its scenarios.
- `owners/Owners.tla`: policy C of the issue, a single writer per resource:
  a second domain with its own buffer running beside the reference.
  `MCOwners.tla` holds its scenarios. `owners/Twin.tla` is the same policy
  with two full domains, each the whole reference; `MCTwin.tla` its scenarios.
- `lineages/Lineages.tla`: candidate G of the issue, forkable copy-on-write
  lineages. `MCLineages.tla` holds its scenarios.
- `pool/Pool.tla`: the worker pool of upstream draft PR eval-exec/neomacs#809
  as built (`neomacs-worker-run`, `neomacs-worker-wait`, the serial
  fallback). `MCPool.tla` holds its scenarios.
- `traces/`: seventeen counterexample traces, as TLC printed them, with local
  paths and timestamps removed.
- `UPSTREAM-SUMMARY.md`: a short draft of what to take upstream.
- `*/expected.txt`, `run.sh`: every configuration and the verdict TLC must
  give.

## Running

```bash
research/concurrency-tla/run.sh /path/to/tla2tools.jar [baseline] [isolates] [owners] [pool] [lineages]
```

TLC 2.19 from `tla2tools.jar` v1.7.4, sha256
`936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`.

Set `TLC_LOGS=/some/dir` to keep each configuration's TLC output, with its
counterexample trace, as `<directory>-<configuration>.log`.

## Reading the verdicts

- `*-reference`: the model with every control off. All invariants hold.
- `*-witness-*`: an invariant that says "this never happens", which TLC must
  violate. The violation is a trace to a state the oracle showed, so the
  model admits it.
- `*-control-*`: the model with one rule broken on purpose. TLC must violate
  the invariant that guards that rule, so the invariant is not vacuous.
- `isolates/compatible*`: the settings under which the design refines the
  reference.
- `isolates/open-*`: one choice the RFC leaves open, set the other way.
- `violates refinement`: TLC found a step of the main isolate that is not a
  step of the reference. `deadlock`: TLC found a state with no next step.
  `violates liveness`: TLC found a fair behaviour in which something that
  must eventually happen never does.

## What the reference assumes

Observed on the oracle:

- Timers and process filters run only inside `sit-for`, `sleep-for` and
  `accept-process-output`.
- A timer runs on the waiting thread's stack: it reads and `setq`s that
  thread's innermost binding, starts in its current buffer, and its
  `set-buffer` is undone when it returns.
- Lisp threads change only at `thread-yield`, a wait, or `thread-join`. The
  next thread is not determined: twelve oracle runs gave two orders.
- A new thread starts in its creator's current buffer with none of its
  bindings. A global `setq` and object identity are shared between threads.
- A cons cell is one object to a command, a timer in its wait and a thread
  it starts: each reads what the other last stored.
- `after-change-functions` run inside the edit.
- An edit has three points a package can tell apart: before-change hooks
  run, the text changes, after-change hooks return. An error in a
  before-change hook prevents the edit; an error in an after-change hook
  leaves the edit in the buffer; either ends the code that made the edit.
- A hook that waits is a wait like any other: a timer runs inside it, and
  can edit the buffer between the before-change hook and the text change.
  Both edits are then in the buffer.
- An error in a timer ends the timer and not the code waiting on it.
- `condition-case`: the handler runs with the bindings made inside the
  protected form undone, and the code after it goes on.
- Text has positions. An insert at point leaves point after it; an insert at
  the end under `save-excursion` leaves point where it was, so the probe's
  `"axT"` comes out as in GNU: the command's token before the timer's.
- The thread probes that used sleeps now use a handshake or a bounded loop
  whose only yield is the call under test. The timer probes still rely on a
  timer set for time 0 being due within a 50 ms wait.

Assumed, not observed:

- A change hook does not change the current buffer for the code that made
  the edit, and a timer's activation can be cut short from outside before it
  has changed any text (`Abandon`, used only for a dropped proposal).

- A timer or process output the command did not arrange can come due at any
  moment (`Arrive`). No probe drives this; it is how the reference accounts
  for an event from outside.

- Timers do not run inside `thread-join`.
- A due timer may be skipped by a wait. GNU would run a timer that is due;
  the model allows both, so it admits more behaviours than GNU has.
- A process filter is treated as a timer. No separate filter scenario yet.

Not modelled: markers other than point, deletion other than emptying the
buffer, narrowing, that GNU sets a hook variable to nil after its function
fails, quit, `unwind-protect`, a handler inside a hook or a timer, mutexes and condition
variables, more than one variable, buffer-local variables, `eq` on objects
(the model has stored values, not identities), redisplay, GC.

## Neomacs differences seen while probing

`thread-interleaves-at-yield`: GNU gave `(m1 t1 t2 t3 m2 m3)` in 11 of 12 runs
and `(m1 m2 m3 t1 t2 t3)` once; Neomacs gave `(m1 t1 m2 t2 m3 t3)` in 12 of 12.
The reference admits all three orders. Whether GNU can produce the third is
not known from twelve runs.

## The isolate-and-proposal design

Sources read: `docs/neovm-rfc-modular-multithread.md` (whole file) and the
snapshot and patch types in `crates/neovm-host-abi/src/lib.rs`. Draft PR #809
was not read for this model.

Modelled as the RFC and ABI state it: a worker has its own copy of every Lisp
object and of the variable; it reads a buffer through a snapshot and changes it
by a proposal the main isolate applies; a proposal carries the revision it was
made against and is rejected when the buffer has moved on; `submit_patch`
returns the result to the worker.

The compatibility claim checked is refinement: with the workers hidden, every
step of the main isolate is a step of the reference, where a proposal is an
external callback that came due when it was submitted and ran inside a wait.

Results, one scenario, one worker, one buffer (`isolates/expected.txt`):

| Setting | Result |
|---|---|
| Proposals applied only inside a wait, change hooks run, revision checked, a wait does not end with a proposal pending | Refines the reference; all its invariants hold; every proposal is eventually applied or rejected |
| Revision check off (negative control) | An edit is lost; not a refinement |
| Proposals applied at any safepoint (RFC 8.4.3) | Lisp runs inside a wait-free run of the command; not a refinement |
| Applying a patch does not run change hooks | An edit with no hook; not a refinement |
| Snapshot allowed mid-command | Still a refinement. `task-await` returns a value computed from text no GNU Lisp could see |
| `task-await` is not a wait, `submit_patch` blocks | Deadlock: the worker waits for a result the awaiting main isolate never produces |
| `task-await` is not a wait, `submit_patch` queues | No deadlock, refines, proposals settle. `task-await` returns while the proposal is still pending |
| `submit_patch` queues, `task-await` is a wait that drains | `task-await` returns only after the proposal is applied or rejected |
| A wait may end with a proposal pending, command loop runs for ever | Refines the reference. A proposal stays pending for ever while the loop keeps waiting. Still so under weak fairness for each proposal; settles only under strong fairness |
| A wait may not end with a proposal pending, command loop runs for ever | Every proposal settles, with no fairness assumed beyond the system not stopping |
| Revision checked only when a proposal is taken up, before-change hook waits, two workers | The second proposal is applied inside the first one's hook; the first then overwrites it. An edit is lost; not a refinement |
| Same, revision checked again when the text is changed | The first proposal is dropped with no change. Refines the reference |
| Same as the lost-edit row, no hook that waits | No loss: nothing can run between validation and the text change |
| A worker retries after each rejection, the user keeps changing the buffer | Refines the reference. The proposal can be rejected for ever, under strong fairness for the proposal and for the worker: it is never current when the main isolate is in a wait |
| Same, a proposal whose revision moved is applied as a delta to the present text | Always applied, and refines the reference. The worker's delta was computed from text that is no longer there |
| A worker proposes again as soon as its last proposal settles; a wait may not end with a proposal pending | Refines the reference. The command loop never leaves its wait and a due timer never runs, under weak fairness for both. Both hold under strong fairness, and under weak fairness when the worker proposes once |
| A before-change hook fails under a proposal | The text does not change and the worker is told so ("failed"). Refines the reference |
| An after-change hook fails under a proposal | The text has changed and the worker is told that the hook failed ("hookfailed"), not that all went well |
| Either, with the acknowledgment not tied to the outcome (negative control; this was the model until a review caught it) | The worker is told "applied" and the buffer is unchanged |
| A worker that retries after anything but a clean success, an after-change hook fails | The text went in, the worker is told the hook failed, it retries, and the text goes in twice |
| Same, retrying only where the text did not change | Once |
| "Applied" said of a proposal whose after-change hook failed (negative control) | Caught by a check that the hooks returned. The earlier check, which looked only for the token in the text, passes it |
| Two attempts by one task, the first clean, the second published with a failed hook and called "applied" (negative control) | Caught when completion is recorded by attempt. A record by task is satisfied by the first attempt and misses it |
| A before-change hook does something visible and then fails; the worker retries where the text did not change | The hook's effect happens twice, with no text published |
| Same, retrying only on a revision conflict | Once |
| Two workers, a before-change hook that does something visible and then waits, the revision checked at the text change, workers retry on any conflict | The proposal dropped at the text change had already run the hook; its retry runs it again |
| Same, retrying only a proposal refused before any hook | The hook acts once per operation |
| Buffer snapshot taken some time after the Lisp values are copied (as the RFC has it) | The task starts from Lisp values and text that the parent never held at once |
| Buffer snapshot taken with the copy, at the spawn | One moment of the parent. In this scenario the proposal is then always rejected: the parent has moved on |

Three things the refinement alone does not show:

- It hides the workers. What a worker saw reaches GNU-visible Lisp through
  the value `task-await` returns, and that value is checked separately
  (`ResultsNotTorn`).
- With a queued `submit_patch` the worker learns that its proposal was
  submitted, not that it was committed. Only the main isolate's `task-await`
  can tell the two apart, and only if it applies pending proposals before it
  returns (`AwaitedTaskSettled`).
- It is a safety property over a reference that lets a wait skip what is due,
  so it holds of a main isolate that never applies a proposal. `Settles` is
  the liveness property that fails there. Under weak fairness of the whole
  next-state relation the system does not stop while a step is possible,
  which says nothing for one proposal. `MCLoop` therefore checks it in a loop
  that never ends, with weak and with strong fairness for each proposal. A
  proposal can be settled only while the main isolate is in a wait, so it is
  enabled again and again but not continuously: weak fairness does not
  settle it, strong fairness does. The rule that a wait does not end with a
  proposal pending needs neither.
- The drain rule that makes proposals settle is also what lets a stream of
  them hold a wait open. The model shows the two pull against each other; it
  does not choose a bound (drain what was pending when the wait began, a
  count, a time budget).
- An optimistic revision check gives a retrying worker no progress guarantee
  against a buffer that keeps changing. Applying the delta to the present
  text does, at the price of a delta computed from stale text.
- "Applied" has to mean the text changed and the hooks returned. A proposal
  can end three other ways once the main isolate has taken it up, and the
  ABI's `PatchResult` has two cases.
- Failing to complete is not failing to commit. A caller has to be able to
  tell "the text changed and a hook failed" from "nothing changed", because
  retrying is safe only for the second. A before-change hook that failed
  may itself have had effects; retrying repeats those, and this model has
  no effect in a hook to show it.
- Validation and the text change are separate steps, with the before-change
  hooks between them. They must be indivisible to the proposal, or the
  revision must be checked at the text change.

Witnesses that are properties of the design, not defects: a proposal can be
applied; a proposal can be rejected; the worker's cell and the command's cell
hold different values at once; the worker reads the variable's old value after
the command's `setq`. The last two are what the probes
`thread-shares-object-identity` and `thread-setq-of-global-is-shared` show
`make-thread` not doing in the cases probed, so a GNU Lisp thread run as a
worker isolate would fail those two probes.

The last two rows of the table are a property for candidate G (copy-on-write
lineages), not a finding against the RFC: `CoherentCut` says what a task
starts from is one moment of its parent. Candidate G itself is not modelled.

Limits of this model:

- A patch is "the snapshot with one token appended" or "empty the buffer".
  A patch does not move point. Real deltas, markers, text properties and
  narrowing are not modelled.
- The value `task-await` returns is the worker's snapshot, nothing else.
- A task the main isolate never awaits is not in the scenario. Its proposal
  settles only if the main isolate reaches another wait.
- No cancellation, deadlines, channels or `select` (RFC 8.4.4, 8.4.5).
- A rejected or dropped proposal is gone; the rebase and retry the ABI comment
  describes is not modelled.
- The reference itself still lets a wait skip a due timer. Tightening it
  needs a probe for when GNU runs a due timer and when it does not.
- `Settles` says nothing about how long a proposal waits.
- The timer result in `MCStream` assumes a wait does not end while a timer is
  due. That is not observed beyond the probed waits and the reference does
  not make it; without it the timer is skipped whether or not there is a
  stream, which shows nothing.
- In `MCRetry` and `MCStream` the log is off so the state stays finite; the
  log-based invariants say nothing there. The retry scenario's buffer goes
  empty, one token, empty; the stream's patch empties the buffer.
- Most configurations tell the revision by text equal to the snapshot
  (`Stamp = "text"`), because a counter makes the looping scenarios infinite.
  `MCAba` shows the difference: the buffer goes "u", empty, "u", and the text
  check takes up a proposal the counter refuses (`aba-*`). In that scenario
  the accepted proposal still refines the reference; what it loses is the
  ABI's promise that a stale revision is rejected.
- No bound on rebasing.
- Every statement about GNU here rests on the named probes, one run each on
  one build (`macos-ns`), except the thread order, which was run twelve times.

### What a wait owes pending proposals

`MCStream` has a worker that proposes for ever and one that proposes once.
`DrainPolicy` is what a wait owes them, `Fifo` whether they are taken up in
the order submitted. Weak fairness for the command loop, the timer and the
workers; none for a proposal by itself.

| Policy | The one-shot proposal settles | The command loop turns, the timer runs |
|---|---|---|
| A wait may not end while any is pending, any order | No: the stream is always chosen | No |
| Same, in order submitted | Yes | No |
| A wait takes up at most one and may then end, any order | No | Yes |
| Same, in order submitted | Yes | Yes |
| The first row, with strong fairness assumed for every action (the only policy tried that way) | Yes | Yes |

Fairness, exactly: each worker action is strongly fair, leaving a wait and
running a timer are weakly fair, a proposal by itself has none. The count of
proposals served is one number that is reset whenever any wait is left, so a
wait inside a hook resets the budget of the wait around it: the result is
for waits that are not nested. "The timer runs" means it is dispatched.

So in this scenario the bound gives the command loop and the timer their
turn, and the order gives each proposal its turn. Neither does the other's
job. A batch of one is the only bound tried; nothing here says what a good
bound is, and a bound on count is not a bound on time.

## Single writer per resource (policy C)

Two domains run Lisp at once, each under its own lock, each the only writer
of its own buffer. The main domain is the reference, unchanged. The peer is a
small machine of the same shape: runs of operations between waits. An
operation on the other domain's buffer is either a request (the owner does it
on its own stack and the asker blocks) or a lease (the asker takes the buffer
for the rest of its run and acts on it directly). A shared cell (a global
variable, a cons both can reach) belongs to neither: it is either used freely
or locked by its first use in a run until the run ends.

Two checks.

Locally, with the peer hidden, the main domain refines the reference: a
request from the peer is an external callback that ran inside a wait, and the
main domain's own operation outside itself is Lisp with no effect it can see.

Globally, `Serializable`: what both domains read, and what the buffers and
cells hold at the end, is what the two programs would have produced running
one whole run at a time, in some order, in one address space. That is what
the reference's `NoPreemptionOutsideWaits` gives two commands that share an
Emacs. This second reference is a recursive operator in `Owners.tla` with no
hooks, bindings or errors. TLC does not check it against `Baseline.tla`; it
is my reading of what the Baseline implies. `RepeatableReads` is kept as the
narrower check.

Results (`owners/expected.txt`):

| Scenario | Result |
|---|---|
| Each domain edits its own buffer | Both are in the middle of a run at once. Refines the reference; serializable |
| The main domain asks the peer to edit, nothing comes back | Works: the edit is made when the peer next waits |
| Each asks the other to edit in the middle of a run | Deadlock: each serves requests only in a wait, and neither reaches one |
| Same, a blocked domain serves requests | No deadlock. The peer's edit runs inside the main domain's wait-free run; not a refinement |
| The main domain reads the peer's buffer twice in one run, by request | Two different texts. Not serializable. The local refinement passes |
| Same, under a lease | Same text twice; serializable. The peer's own edits wait for the run to end |
| The peer reads the main buffer and writes what it saw into its own, twice in one run, by request | Its buffer ends holding two moments of the main buffer that no order of whole runs gives. The local refinement passes |
| Same, under a lease | Serializable |
| Each takes a lease on the other's buffer after touching its own | Deadlock |
| The peer leases the main domain's buffer and writes to it | The edit runs none of the buffer's change hooks; not a refinement |
| The peer's request runs change hooks that wait | Refines the reference |
| The peer's request meets a change hook that fails | The peer is told which of three things happened; the text matches what it is told |
| A shared global, used freely: one command reads it on either side of an edit, the other sets it | The reader sees it change in the middle of a run with no wait. Not serializable. The local refinement passes |
| Same, locked from first use to the end of the run | Serializable |
| Two shared cells taken in opposite orders, blocking | Deadlock |
| Same cells, same order | Serializable |
| Opposite orders, the peer gives up and starts its run again | The run's own edit is made twice; with a bound on retries the deadlock returns |
| Opposite orders, the peer abandons the run | No deadlock; the rest of the run does not happen |
| A peer that asks for ever, a command loop that may leave its wait with a request pending | The request is never served under weak fairness; served under strong |
| Same, a wait may not end with a request pending | The request is served; the command loop never turns |
| The peer serves a request in the middle of a run (negative control) | The peer's run is interrupted |

What this says about the policy:

- Work that stays inside one owner runs in parallel and is unchanged.
- A request across owners, made by code that is not in a wait, has two
  answers and both cost something: block, and two domains asking each other
  deadlock; or serve while blocked, and foreign Lisp runs inside a run that
  GNU never interrupts.
- A request gives one operation, not a consistent view. Reads in one run can
  differ, a write can be built on them, and nothing in either domain's own
  trace shows it. The per-domain refinement is not the compatibility claim.
- A lease gives the consistent view and reintroduces lock order. It does not
  carry the owner's change hooks, so a write still has to go to the owner.
- A global variable that two domains touch is the same problem with no
  owner to ask. Used freely it breaks the wait-free run directly. Locked for
  the run it is serializable and has the lock-order problem. Of the three
  ways out of a lock conflict, blocking deadlocks, starting the run again
  repeats effects that are not undone, and abandoning the run is a failure
  legacy Lisp has no place to handle.
- The liveness trade-off between serving requests and turning the command
  loop is the one the isolate model has between proposals and the loop.

Limits of this model:

- `Owners.tla` is not symmetric: its peer has no hooks, bindings, errors or
  timers, and only the main domain is checked against the reference.
  `Twin.tla` (below) is symmetric and covers requests only. Leases, shared
  cells, the serial check and liveness have been run on the asymmetric model
  alone.
- `Serializable` is checked at the end of terminating scenarios only, and
  against a reference TLC did not derive from the Baseline.
- The buffer lease is one value for the whole system. Shared cells are held
  one by one; buffers are not. No authority that goes stale.
- Starting a run again is modelled for the peer only, with no undo. Rollback
  is not modelled, so nothing here says what a transactional run would give.
- A shared cell holds one value. Aliasing, `eq`, and structure reachable from
  both domains are not modelled.
- No timeout and no lock order imposed by the system.
- The liveness scenario has one peer and reads only.
- How much real Lisp stays inside one owner is the question that decides
  whether this policy is useful, and a model cannot answer it.

### Two full domains

`owners/Twin.tla` instantiates the reference twice, with separate locks,
buffers, bindings and hooks, and checks each domain against the reference
with the other hidden. The two halves of the module are the same text with A
and B exchanged. Requests only.

| Scenario | Result |
|---|---|
| One domain asks from the middle of a run, the other only waits (both ways round) | Both domains refine the reference; the edit lands in the owner's buffer; the runs overlap |
| Same, every change hook waits | Both refine |
| Same, the owner's before-change hook fails | Both refine |
| Each asks the other once, one of them after a wait | Deadlock, on the timing where the second leaves its wait before the first asks |
| Each asks the other in the middle of a run | Deadlock |
| Same, a blocked domain serves requests | Each domain's wait-free run is broken, and neither refines |

So the request results of `Owners.tla` do not depend on which side is the
reference. The fourth row is new: a pair of programs that is fine on most
schedules and deadlocks on one.

## The worker pool as built (upstream draft PR #809)

Read at `ea7f5e8904`: the pull request's description,
`crates/neovm-worker/src/lisp.rs`, `docs/neovm-worker-isolates.md`,
`lisp/neomacs-worker.el`, and `maybe_quit` in
`crates/neovm-eval/src/emacs_core/runtime/eval/command_loop.rs`. Not read:
`isolate.rs`, `lib.rs`, `transfer.rs`, the tests, the benchmarks.

What it builds, against what `Isolates.tla` models:

- Tasks, a copy boundary, wait, cancel. No buffer snapshot or patch, no
  channels: the pull request says so. Every proposal result in
  `Isolates.tla` is therefore about a protocol the RFC describes and nobody
  has built. None of them is a statement about this code.
- `neomacs-worker-wait` blocks in 50 ms slices and calls `maybe_quit`
  between them. It runs no timers and no process filters. In the terms of
  `Isolates.tla` that is `AwaitRunsCallbacks = FALSE`.
- A worker sees none of the main isolate's variables or buffers; an owner
  keeps what earlier tasks set (the pull request's question 2).
- Without the capability, `neomacs-worker-wait*` applies the function on the
  main isolate at the time of the wait.

`pool/Pool.tla` models that and nothing more. Results (`pool/expected.txt`):

| Scenario | Result |
|---|---|
| A function of its argument alone, run while the command goes on, a timer due | The main isolate refines the reference; the task and the command overlap; pool and fallback agree |
| A function that reads a variable the command has set | The pool returns the image's value, the fallback the command's |
| A function that sets a variable | The fallback changes the main isolate's variable; the pool does not |
| Either of those, the main isolate alone against the reference | Refines: the difference is between the two modes, not from GNU |
| Two tasks, one sets a variable in its worker, the other returns it, two owners | The second task's value depends on which owner it lands on |
| Same, each task starts from the image | It does not |

What this says:

- As built, the pool cannot change what legacy Lisp sees: nothing comes back
  but a return value, and the wait is an ordinary blocking call. In the
  issue's terms it is T2. That is by construction of the model from the
  reading above, and TLC confirms the model, not the Rust.
- "Run serially and return the same values" holds for functions of their
  arguments. It does not hold for a function that reads or sets global
  state, and nothing stops a package passing one.
- Owner state that persists makes a task's value depend on placement.
- The wait not being a wait is harmless today. It decides two rows of the
  isolate table as soon as proposals exist: with a blocking `submit_patch`
  the pair deadlocks, and with a queued one the wait returns before the
  proposal is settled.

Added after reading `isolate.rs` (`run_call`) and the walk in `transfer.rs`:

| Scenario | Result |
|---|---|
| With `:fallback t`, a function acts outside its heap and returns something that cannot be copied back | It runs in the worker, the result is refused, and it runs again on the main isolate: the effect happens twice |
| Same function, an argument that cannot be copied | Refused before anything runs; it runs once, serially |

### Run on a build of #809

`oracle/worker-pool.el`, fifteen probes, run four times on a release build of
`ea7f5e8904` with `--features worker-isolates` (macOS 27.3.1, arm64,
`-Q --batch`, a pool of two). Output: `oracle/worker-pool.neo809.out`. There is
no GNU side: the API is Neomacs's own.

| Probe | On a worker | Serially |
|---|---|---|
| `(+ 20 22)` | `42` | `42` |
| `(eq c c)`, one cons passed twice | `nil` | `t` |
| `eq` of shared structure inside one argument | `nil` | `t` |
| `car` of a cons changed between the call and the wait | `before` | `after` |
| A function that reads a variable the caller set | `unbound` | `set-by-caller` |
| A function that sets a variable; the caller's value afterwards | `untouched` | `set-by-task` |
| `:fallback t`, the function appends a line to a file and returns a buffer; lines written | `2` | `1` |
| `:fallback t`, an argument that cannot be copied; lines written | `1` | `1` |

| Probe | Result |
|---|---|
| One task sets a variable in its worker; twelve later tasks report it, two owners | `(fresh left-by-first)` in two runs of four, `(left-by-first)` in the other two |
| The file-and-buffer function without `:fallback` | `neomacs-worker-transfer-error`, one line written |
| A string with text properties as an argument | `neomacs-worker-transfer-error` |
| A timer due at once, during `neomacs-worker-wait` of a 0.3 s task | Not run during the wait; run by the `sit-for` after it |
| Four 0.4 s tasks through `neomacs-worker-pmap`, two owners | 1.6 s |
| The same four, all started and then waited for | 0.8 s |

Every prediction made from the source held. The four runs agree except on
owner state, which is the probe that is supposed to vary: two runs saw both
values and two saw only `left-by-first`. The saved output is one of the
runs that saw both. The model's `fallback-reads-global`,
`fallback-sets-global`, `owner-state-persists` and
`fallback-result-refused-reruns` each now have an observation beside them.

One platform, one machine, batch mode. The two timings are single
measurements.

Limits: no errors, cancellation, timeouts or quit; one
variable; a task is at most two operations. Cancelling a running task
leaves whatever it had set in its owner, which is the persistence case and
is not separately modelled.

Noticed while reading, outside the model, and not checked by running it:
`neomacs-worker-pmap` in `lisp/neomacs-worker.el` waits for each chunk's
task inside the loop that starts it, so as written it runs one task at a
time. Since confirmed by running it (below).

## Forkable copy-on-write lineages (candidate G)

`lineages/Lineages.tla`. A lineage is a Lisp world of its own. Objects are
versions in a store that is never written in place; a lineage's view says
which version each of its names refers to. A child starts from its parent's
view and buffer at a cut. Lineages send values, publish buffer text to the
root against the revision they forked from, hand over one exclusive
capability, and retire.

Checks: `CoherentCut` (a child starts from a state its parent was actually
in: the parent's states are recorded and the child's origin must be one of
them), `LocalPhysics` (every name holds what that lineage's own history says
it holds: inherited, written there, or received), `AliasesHold`, `NoDangling`,
`NoDuplicateEffect`, `HooksAccounted`, `NoLostPublished`, `OneHolder`.

Results (`lineages/expected.txt`):

| Scenario | Result |
|---|---|
| A child writes through one of two aliases; parent and sibling read | The child sees the write through both; nobody else sees it. Every check holds |
| Negative controls: the write reaches one alias only; the write goes into the shared version | Aliases split; a sibling's name changes under it |
| GNU `make-thread` lowered onto a lineage | The parent does not see what the child set. Fails `thread-shares-object-identity` and `thread-setq-of-global-is-shared`, as the isolate lowering does |
| Fork while the parent changes a value and its buffer | The child starts from a state the parent was in |
| Negative control: values and text copied at two moments | It starts from a pair the parent never held |
| Fork between an edit and its after-change hook, only between commands allowed | The fork waits for the hook; every check holds |
| Same, allowed anywhere, the child does not inherit the rest of the command | The child's buffer has an edit whose hook never ran there |
| Same, the child inherits it, any lineage may act outside itself | The hook's external effect happens twice |
| Same, only the root may act outside itself | Every check holds; the child's hook ran without its effect |
| Two siblings edit the inherited buffer and publish, revision checked | One is accepted, one is told it was rejected; nothing acknowledged is lost |
| Negative control: publication unchecked | An acknowledged edit is overwritten |
| Same checked publication, any lineage may act outside itself | The hook's effect happens in the child and again in the root when the edit arrives |
| A lineage makes a value, sends it and retires; copy | The receiver reads it; the sender's storage is given back |
| Same, by handle, storage given back at the last reference | Every check holds |
| Negative control: by handle, storage given back when its maker retires | A handle in flight points at reclaimed storage |
| The capability goes root to child to child; messages may be delivered again | One holder at a time, by epoch |
| Negative control: an old message is honoured | Two holders |
| One lineage blocks on a message that never comes | Its sibling can finish; with each lineage's own steps weakly fair it does finish, and without that assumption it need not |
| An alias made after the fork (`setq z x`), written through one name | Seen through all three names in that lineage, nowhere else |
| A publication is accepted and the root's hook for it then fails | The text is in and nothing acknowledged is lost. "Accepted" does not mean the root's hook returned |

What this says about the candidate:

- The contract in the issue is consistent: with the cut between commands,
  copy on write, checked publication, effects owned by the root, storage
  held to the last reference and epochs on the capability, every check
  holds, and each negative control the issue asks for fails its check.
- The fork point is the hard part, as the issue expected. A cut inside a
  command has no good answer for the rest of that command: drop it and the
  child has an edit with no hook, keep it and the hook runs in two worlds.
  Only a rule about who may act outside a lineage makes the second
  tolerable, and that rule changes what a hook does in a child.
- Publication has the same shape as the RFC's proposals: a revision check,
  a rejection the loser has to handle, and the owner's hooks running again
  for text that already had its hooks run where it was written. External
  effects in hooks are therefore the same question under G as under the
  RFC, and the same answer (one owner for effects) is needed.
- G does not rescue `make-thread`. Divergence is the point of a lineage and
  shared mutation is the point of a Lisp thread.
- What G adds over isolates is the coherent inherited world with aliases
  intact. That is checked here. What it costs (memory, the fork itself) is
  not something a model of this kind can say.

Limits of this model:

- A lineage's own run is one operation at a time by construction. It is
  NOT checked against `Baseline.tla`: no waits, timers, bindings or errors
  inside a lineage, so "each lineage refines the reference from its fork
  snapshot" is assumed, not shown.
- One buffer per lineage, three names, two cells, no cycles. An object is
  one value: no cons structure, so "aliases through a cyclic graph" is not
  covered.
- Publication is the whole buffer against one revision, to the root only.
  No sibling-to-sibling publication, no merge, no retry.
- A child forked mid-command inherits pending hooks, not a continuation:
  bindings, handlers and the rest of the command are not modelled. "Between
  commands" here means only that no edit's hook is owed. A cut is the
  values, the buffer and the owed hooks, and the two mid-command policies
  tried (drop them, inherit them) are not every policy.
- "Only the root acts outside" silently drops the effect a child's hook
  asked for. Refusing it, or sending the request to the root, are not
  compared.
- `OneHolder` is at most one holder. It says nothing about the capability
  being available, and there is no recovery if its holder retires.
- One capability, no external resource behind it, no effect through it.
- Messages are never lost and never reordered in a way that matters here;
  only capability messages can be delivered twice. No bounded queues, no
  cancellation, no authorization.
- Reclamation is a set of versions marked as given back. Nothing about when
  a collector could know.
- No liveness property; a lineage blocked for ever is allowed.
