# Concurrency boundary study (jstelzer/neomacs#3)

Research only. Nothing here is built into Neomacs.

## Layout

- `oracle/reentry.el`: probes for where GNU Emacs lets other Lisp run inside
  a command. `reentry.gnu.out` is the attested GNU Emacs 31.1 oracle
  (`macos-ns`), `reentry.neo.out` is Neomacs at `1e423c3031`.
- `baseline/Baseline.tla`: the serialized reference. Each rule names the probe
  it rests on.
- `baseline/MCTimer.tla`, `MCThreads.tla`, `MCObject.tla`: three scenarios.
- `isolates/Isolates.tla`: the isolate-and-proposal design of
  `docs/neovm-rfc-modular-multithread.md`, laid over the reference.
  `MCIsolate.tla` is its scenario.
- `*/expected.txt`, `run.sh`: every configuration and the verdict TLC must
  give.

## Running

```bash
research/concurrency-tla/run.sh /path/to/tla2tools.jar [baseline] [isolates]
```

TLC 2.19 from `tla2tools.jar` v1.7.4, sha256
`936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`.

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

Assumed, not observed:

- A timer or process output the command did not arrange can come due at any
  moment (`Arrive`). No probe drives this; it is how the reference accounts
  for an event from outside.

- Timers do not run inside `thread-join`.
- A due timer may be skipped by a wait. GNU would run a timer that is due;
  the model allows both, so it admits more behaviours than GNU has.
- A process filter is treated as a timer. No separate filter scenario yet.

Not modelled: quit and signals, `unwind-protect`, mutexes and condition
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
| Proposals applied only inside a wait, change hooks run, revision checked | Refines the reference; all its invariants hold |
| Revision check off (negative control) | An edit is lost; not a refinement |
| Proposals applied at any safepoint (RFC 8.4.3) | Lisp runs inside a wait-free run of the command; not a refinement |
| Applying a patch does not run change hooks | An edit with no hook; not a refinement |
| Snapshot allowed mid-command | Still a refinement. The worker holds a state no GNU Lisp could observe |
| `task-await` is not a wait, `submit_patch` blocks | Deadlock: the worker waits for a result the awaiting main isolate never produces |
| `task-await` is not a wait, `submit_patch` queues | No deadlock; refines the reference |

Witnesses that are properties of the design, not defects: a proposal can be
applied; a proposal can be rejected; the worker's cell and the command's cell
hold different values at once; the worker reads the variable's old value after
the command's `setq`. The last two are what `thread-shares-object-identity`
and `thread-setq-of-global-is-shared` rule out for `make-thread`, so a GNU Lisp
thread cannot be run as a worker isolate.

Limits of this model:

- A patch is "append one token to the snapshot". Real deltas, point, markers,
  text properties and narrowing are not modelled.
- A worker's result reaches the main isolate only as a patch. The value
  `task-await` returns is not modelled.
- No cancellation, deadlines, channels or `select` (RFC 8.4.4, 8.4.5).
- A rejected proposal is dropped; the rebase and retry the ABI comment
  describes is not modelled.
- Safety and deadlock only. No liveness property is checked, so "a proposal is
  eventually applied or rejected" is not established.
- The reference lets a wait skip a due timer, so the refinement would also
  pass a design that starved proposals.
