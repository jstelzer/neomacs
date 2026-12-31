# Concurrency boundary study (jstelzer/neomacs#3)

Research only. Nothing here is built into Neomacs.

## Layout

- `oracle/reentry.el`: probes for where GNU Emacs lets other Lisp run inside
  a command. `reentry.gnu.out` is the attested GNU Emacs 31.1 oracle
  (`macos-ns`), `reentry.neo.out` is Neomacs at `1e423c3031`.
- `baseline/Baseline.tla`: the serialized reference. Each rule names the probe
  it rests on.
- `baseline/MCTimer.tla`, `MCThreads.tla`: two scenarios.
- `baseline/expected.txt`, `run.sh`: every configuration and the verdict TLC
  must give.

## Running

```bash
research/concurrency-tla/baseline/run.sh /path/to/tla2tools.jar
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
- `after-change-functions` run inside the edit.

Assumed, not observed:

- Timers do not run inside `thread-join`.
- A due timer may be skipped by a wait. GNU would run a timer that is due;
  the model allows both, so it admits more behaviours than GNU has.
- A process filter is treated as a timer. No separate filter scenario yet.

Not modelled: quit and signals, `unwind-protect`, mutexes and condition
variables, more than one variable, buffer-local variables, object identity,
redisplay, GC.

## Neomacs differences seen while probing

`thread-interleaves-at-yield`: GNU gave `(m1 t1 t2 t3 m2 m3)` in 11 of 12 runs
and `(m1 m2 m3 t1 t2 t3)` once; Neomacs gave `(m1 t1 m2 t2 m3 t3)` in 12 of 12.
The reference admits all three orders. Whether GNU can produce the third is
not known from twelve runs.
