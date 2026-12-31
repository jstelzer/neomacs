# Notes for upstream: worker isolates and the RFC's snapshot/patch protocol

Draft, not yet sent. Written against upstream `docs/neovm-rfc-modular-multithread.md`
and draft PR #809 at `ea7f5e8904`.

This is a small TLA+ study of where concurrent Elisp can and cannot keep GNU
Emacs's observable behaviour. It is offered as constraints and questions for
the design, with the models and counterexamples attached. It proposes no
architecture and requests no change.

**What kind of evidence this is.** Small models, checked exhaustively by
TLC. The reference they are compared with is a small serialized model of GNU
Lisp execution built from 28 batch probes run on the attested GNU Emacs 31.1
oracle (`macos-ns`). A passing check is consistency with that reference on
that scenario. It is not proof of GNU compatibility. Part 1 was also run on
a build of #809; parts 2 and 3 are models only, of a protocol that is not
built.

## 1. The pool in #809, as built

Read: the description, `lisp.rs`, `isolate.rs` (`run_call`), `transfer.rs`
(the walk and its header), `docs/neovm-worker-isolates.md`,
`lisp/neomacs-worker.el`, `maybe_quit`. Not read: `lib.rs`, the tests, the
benchmarks.

**As modelled, it does not change what legacy Lisp observes.** The API is
opt-in, nothing comes back but the value the wait returns, and the wait is
an ordinary blocking call. On the legacy observations the reference covers
(order of edits, hooks, timers, bindings), the main isolate with the pool
beside it does what the reference does.

Fifteen probes were then run on a release build of `ea7f5e8904` with
`--features worker-isolates` (macOS 27.3.1, arm64, `-Q --batch`, pool of two),
four times. The four runs agree on every probe but the owner-state one. They are `oracle/worker-pool.el`; the output is
`oracle/worker-pool.neo809.out`. Each compares
`neomacs-worker-call`/`neomacs-worker-wait*` on a worker with the same form
under `neomacs-worker--force-serial`.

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

What that says:

1. *The serial fallback is equivalent only for some functions.* The
   description says the fallback returns the same values. That needs a
   function that depends only on the values of its arguments: not on global
   state, not on their identity, not on when they are captured, and whose
   arguments and result can all be copied.
2. *Owner state and placement* (the PR's question 2). A task's value
   depended on which owner it landed on, and differed between runs.
   Starting each task from the image would remove that.
3. *A result that cannot be copied back is found after the function ran.*
   With `:fallback t` the function ran twice and the file got two lines.
   Without it the caller gets a transfer error and the effect has still
   happened once. An argument that cannot be copied is refused before
   anything runs.
4. *`neomacs-worker-wait` is not a wait in GNU's sense.* It ran no timer.
   That is harmless today and matters in part 2.
5. *`neomacs-worker-pmap` runs one task at a time.* It waits for each task
   inside the loop that starts it. The primitives underneath do run in
   parallel.
6. *A string with text properties is refused*, where the description says
   the properties are dropped.

One platform, one machine, batch mode only. The timings are two single
measurements and are there to show sequential against parallel, nothing
finer.

## 2. The snapshot/patch protocol the RFC describes

#809 does not build this, and says so. These are constraints for when it is
built, each with a failing configuration and the passing one beside it.

**Where a proposal may be applied.** In the probed cases (timers, process
filters, Lisp threads), GNU lets that other Lisp run only where the running
code waits or yields. A VM safepoint is not such a place. Applying a proposal
at a safepoint puts Lisp inside a stretch of a command that GNU never
interrupts. Applying only inside a wait keeps the reference.
(`open-apply-at-safepoint`, `compatible`)

**Applying a proposal runs the buffer's change hooks.** Otherwise the buffer
changes with no `after-change-functions` call. (`open-patch-without-hooks`)

**Check the revision where the text changes, not where the proposal is
taken up.** A before-change hook may wait. Another proposal is applied
inside that wait, and the first then overwrites it. This happens with the
main isolate fully serialized. (`race-validate-at-begin-only`,
`race-validate-at-publish`)

**Failing to complete is not failing to commit.** This is the result we
think matters most. A proposal can end four ways once it is taken up: the
text changed and the hooks returned; the text changed and an after-change
hook raised; a before-change hook raised and the text did not change; the
revision had moved. `PatchResult` has `Applied` and `Rejected`.
- A worker that retries on anything but a clean success, where an
  after-change hook raises, puts its text in twice.
  (`patchhook-retry-any-failure-republishes`)
- A worker that retries only where the text did not change can still repeat
  whatever the before-change hook did before it raised.
  (`before-effect-retry-unpublished`)
- A revision conflict is not one thing either. Found before any hook ran, a
  retry repeats nothing. Found at the text change, the before-change hook
  has already run, and a retry repeats what it did.
  (`race-abort-retry-repeats-hook-effect`, `race-retry-rejected-only`)
So: a rejection before any effectful code has run is retryable. Anything
later may need reconciliation, not a blind retry. A caller needs to learn
three things: did the text change, did hooks run, did they return.

**`task-await` and `submit_patch`.** #809's wait polls for quit and runs no
timers (observed, part 1). That is fine today. If a proposal can only be applied inside a wait,
and `task-await` is not one, then a blocking `submit_patch` deadlocks
against it, and a queued one lets the await return before the proposal is
settled. (`open-await-not-a-wait`,
`open-queued-submit-await-not-a-wait-unsettled`)

**Proposals and the command loop compete.** With a worker that proposes
continuously:

| A wait | A one-shot proposal settles | Command loop turns, timers run |
|---|---|---|
| drains every pending proposal, any order | no | no |
| drains every pending proposal, in order | yes | no |
| takes at most one, any order | no | yes |
| takes at most one, in order | yes | yes |

A bound gives the loop its turn; an order gives each proposal its turn.
Assumptions: workers are strongly fair, the loop and timers weakly; waits are
not nested (a wait inside a hook resets the count in this model); a bound on
count is not a bound on time; "a timer runs" means it is dispatched.

**`make-thread` is not a worker.** GNU threads share objects and global
variables (probes `thread-shares-object-identity`,
`thread-setq-of-global-is-shared`). Lowering `make-thread` directly onto an
isolate with copied state fails both. #809 already leaves `make-thread`
alone; this is the reason to keep doing so.

## 3. Appendix: two other boundaries, for comparison

Explored to see whether the constraints above belong to the RFC or to Elisp.
No winner is proposed.

**One writer per resource.** Two domains, each the only writer of its own
buffers. Independent work runs in parallel unchanged. A request across
domains from code that is not in a wait either blocks, and reciprocal
requests deadlock, or is served while blocked, and foreign Lisp runs inside
a wait-free stretch. That is the same pair of failures as `submit_patch`
against `task-await`. A global variable two domains touch has no owner to
ask: used freely it changes in the middle of a command; locked, it brings a
lock order.

**Forkable copy-on-write worlds.** A child inherits a coherent copy of its
parent's Lisp world and diverges. With the fork between commands, checked
publication and one owner for external effects, the model's checks hold. A
fork inside a command either drops the rest of the command or runs its
hooks in two worlds. Publication back to the parent has the same four
outcomes as a proposal. It does not give `make-thread` either.

What recurred under all three: the asynchronous callbacks and cooperative
thread switches we modelled can enter only at waits; the
owner's hooks must run with the owner; completion and commit are separate;
serving others competes with the owner's own loop.

## Reproducing

```
research/concurrency-tla/run.sh /path/to/tla2tools.jar
```

TLC 2.19, `tla2tools.jar` v1.7.4, sha256
`936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`. 191
configurations, each with an expected verdict in `*/expected.txt`: a pass, or
a named violation for a negative control or a witness. Seventeen
counterexample traces are in `traces/`. `README.md` has every table, the
oracle provenance and the limits of each model.

The runs were made by the author on one machine. Nobody has reproduced them
independently.
