# Evidence for the serialized reference

[Research plan](README.md) · [Neomacs boundaries](boundaries.md)

## GNU Emacs source contract

These readings use GNU Emacs 31.1 at mirror commit
`a360712c9d272d950d8d8255ef74570f7e90b7d9` from `parity-reference.toml`.
The probes below sample specific executions. Other branches and universal
scheduling claims remain **UNATTESTED**.

* [thread.c, creation](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/thread.c#L785-L821)
  and [Fmake_thread](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/thread.c#L885-L951)
  give the child the current buffer and a fresh binding stack. The child
  acquires the global lock before invoking Lisp. [Switching](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/thread.c#L86-L153)
  swaps variable bindings and reinstalls the current buffer. [Yield](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/thread.c#L725-L740)
  drops and reacquires the lock without selecting a successor. A [join of
  a live target](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/thread.c#L1101-L1145) waits in a loop, absent
  a signal. See also [contended mutex](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/thread.c#L197-L243),
  [condition wait](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/thread.c#L450-L475) and
  [select](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/thread.c#L612-L659). Internal evaluation steps do
  not each imply a scheduling opportunity.
* [eval.c, specbind](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/eval.c#L3637-L3716),
  [unwind](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/eval.c#L3848-L3887) and
  [specpdl_unrewind](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/eval.c#L4134-L4220) distinguish ordinary,
  default and buffer-specific locations. See [data.c, lookup](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/data.c#L1619-L1657)
  and [default-value](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/data.c#L2019-L2033). For conses,
  [eq](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/data.c#L168-L175) observes identity,
  [equal](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/fns.c#L2904-L2923) compares contents and
  [setcar](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/data.c#L695-L704) mutates the cell.
* [set-buffer](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/buffer.c#L2417-L2436) changes the editing
  target. [select-window](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/window.c#L616-L642) also changes
  selection. [command_loop_1](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/keyboard.c#L1364-L1432)
  synchronizes the current buffer with the selected window around input,
  then [runs the ordinary successful command path](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/keyboard.c#L1497-L1565)
  with pre- and post-command hooks.
* For ordinary string insertion, [insdel.c](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/insdel.c#L979-L1086)
  prepares the change, changes text and modification state, then calls
  `signal_after_change`. [Preparation](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/insdel.c#L2187-L2202)
  calls [before-change functions](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/insdel.c#L2310-L2356).
  [After-change processing](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/insdel.c#L2381-L2451)
  includes inhibition and deferral cases. Use only the immediate path with
  one hook in each list. [Hook dispatch](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/eval.c#L2999-L3056)
  can call Lisp synchronously.
* [process.c, wait_reading_process_output](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/process.c#L5478-L5500)
  services timers for eligible waits. [keyboard.c, timer_check_2 and timer_check](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/keyboard.c#L4852-L4946)
  select due entries from copied lists. [timer-event-handler](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/lisp/emacs-lisp/timer.el#L284-L340)
  checks cancellation and wraps the callback in `save-current-buffer`.
  [GC root marking](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/alloc.c#L5859-L5871) includes
  [thread stacks and current buffers](https://github.com/emacs-mirror/emacs/blob/a360712c9d272d950d8d8255ef74570f7e90b7d9/src/thread.c#L662-L714).
  Retaining suspended references is a model obligation. No GC algorithm is inferred.

## Direct batch observations

From the checkout root, the installed oracle passed the following check.

```sh
prefix="$PWD/tmp/gnu-emacs-oracle"
scripts/ci/check-gnu-oracle.sh "$prefix/bin/emacs" \
  "$(awk -F'"' '/^emacs_version = / {print $2}' parity-reference.toml)" \
  "$prefix/share/gnu-emacs-oracle/build-manifest" \
  "$(awk -F'"' '/^mirror_commit = / {print $2}' parity-reference.toml)"
```

```text
oracle profile: macos-ns
oracle features: ACL GLIB GNUTLS LCMS2 LIBXML2 MODULES NOTIFY KQUEUE NS PDUMPER RSVG SQLITE3 THREADS TOOLKIT_SCROLL_BARS TREE_SITTER WEBP XIM ZLIB
```

Each `form` below was run in a fresh process with `NEOVM_THREADS` unset.
These were direct invocations, outside the Rust oracle harness. The existing
`target/release/neomacs --version` reported 0.0.23,
`1e423c3031f561e5661a3beb0636964d2637fe1f (dirty)` on macOS arm64.
The Neomacs observations apply to that binary. The [source audit](boundaries.md)
uses the checkout revision separately.

```sh
"$prefix/bin/emacs" -Q --batch --eval "(prin1 $form)"
target/release/neomacs -Q --batch --eval "(prin1 $form)"
```

### P1. A child writes through two parent bindings

```elisp
(progn
  (defvar nm-g 'base)
  (defvar nm-l 'default)
  (with-temp-buffer
    (setq-local nm-l 'local)
    (list
     (let ((nm-g 'parent) (nm-l 'bound))
       (list (thread-join
              (make-thread
               (lambda ()
                 (prog1 (list nm-g nm-l (default-value 'nm-l))
                   (setq nm-g 'new nm-l 'changed)))))
             nm-g nm-l))
     nm-g nm-l (default-value 'nm-l))))
```

```text
GNU      (((base local default) parent bound) new changed default)
Neomacs  (((base local default) parent bound) new changed default)
```

The child sees the shared locations. The parent's dynamic values survive the
join. Popping the bindings exposes the child's writes.

### P2. A joined result carries identity

```elisp
(progn
  (defvar nm-cell (list 0))
  (let ((alias nm-cell) (copy (list 0)))
    (list (equal alias copy) (eq alias copy)
          (eq alias (thread-join
                     (make-thread
                      (lambda () (setcar nm-cell 1) nm-cell))))
          (car alias) (car copy))))
```

```text
GNU      (t nil t 1 0)
Neomacs  (t nil t 1 0)
```

An equal copy at entry fails the identity and mutation observations if
substituted for the returned cell.

### P3. Insert, observe, signal and join

Substitute each expression in the table for `ACTION` before running.

```elisp
(progn
  (defvar nm-log nil)
  (with-temp-buffer
    (let ((reader (make-thread
                   (lambda () (push (list 'read (buffer-string)) nm-log)))))
      (setq-local before-change-functions
                  (list (lambda (&rest _)
                          (push (list 'before (buffer-string)) nm-log))))
      (setq-local after-change-functions
                  (list (lambda (&rest _)
                          (push (list 'after (buffer-string)) nm-log)
                          ACTION
                          (error "after"))))
      (condition-case err (insert "x") (error (push err nm-log)))
      (thread-join reader)
      (list (nreverse nm-log) (buffer-string)))))
```

| `ACTION` | GNU | Neomacs |
| --- | --- | --- |
| `nil` | `(((before "") (after "x") (error "after") (read "x")) "x")` | `(((before "") (after "x") (error "after") (read "x")) "x")` |
| `(thread-join reader)` | `(((before "") (after "x") (read "x") (error "after")) "x")` | `(((before "") (after "x") (read "x") (error "after")) "x")` |
| `(thread-yield)` | `(((before "") (after "x") (read "x") (error "after")) "x")` | `(((before "") (after "x") (read "x") (error "after")) "x")` |

One observed yield order does not guarantee a handoff. The reader appends
to a shared log, so its position is observable. All three executions leave
the inserted text in place despite the error.

### P4. A due callback runs in a wait

```elisp
(progn
  (defvar nm-tag 'outer)
  (defvar nm-seen nil)
  (with-temp-buffer
    (let ((b (current-buffer)))
      (run-at-time 0 nil
                   (lambda ()
                     (setq nm-seen (list nm-tag (eq (current-buffer) b)))
                     (set-buffer (window-buffer))))
      (let ((nm-tag 'waiting))
        (accept-process-output nil 0.05)
        (list nm-seen (eq (current-buffer) b)
              (eq b (window-buffer)) nm-tag)))))
```

```text
GNU      ((waiting t) t nil waiting)
Neomacs  ((waiting t) t nil waiting)
```

This execution distinguishes the binding at dispatch from the one at
registration, and the temporary current buffer from the window's buffer.
The timer fired in this sample. The model has no 50 ms delivery guarantee.

## TLC calibration for P3

[HookTrace.tla](HookTrace.tla) fixes two executions, a writer already
holding the turn, one pending reader, one buffer, one insert, one error,
and three possible hook bodies. The reader's observation and log push form
one step. The model excludes asynchronous thread signals, other callbacks
and other releases.
`Allowed` is a hand-enumerated language independent of the transition
guards. `TraceOK` checks prefixes and exact terminal logs. `EditPersists`
also checks the buffer between log events. Only a completed pair stutters
explicitly. Default TLC deadlock checking stays on.

Run from this directory with `TLA2TOOLS` set to an absolute jar path. The run
used TLC 2.19 (5a47802), Temurin 27.0.1.1 and `tla2tools.jar` SHA-256
`7a081106cccc86a6f739bfc1f79c0240758b08fd863b3ee9cb5634f958da73f6`.
The last two configurations **should** return invariant violations. Check
the invariant name and trace, since a tool failure also exits nonzero.

```sh
run_dir=$(mktemp -d)
for cfg in HookTrace EarlyRead UndoOnError; do
  java -XX:+UseParallelGC -Xmx512m -cp "$TLA2TOOLS" tlc2.TLC \
    -workers 1 -fp 0 -metadir "$run_dir/$cfg" -dump "$run_dir/$cfg-states" \
    -config "$cfg.cfg" HookTrace.tla
  echo "$cfg status $?"
done
```

| Configuration | Generated / distinct | Exit | Observation |
| --- | ---: | ---: | --- |
| [HookTrace](HookTrace.cfg) | 28 / 23 | 0 | Search exhausted at depth 7. Both invariants held. |
| [EarlyRead](EarlyRead.cfg) | 11 / 11 | 12 | `TraceOK` failed at state 4. |
| [UndoOnError](UndoOnError.cfg) | 13 / 13 | 12 | `EditPersists` failed at state 5. |

The positive dump (`HookTrace-states.dump`) has four terminal states with
`pc = "caught"` and `readDone = TRUE`. After `before("") · after("x")`,
continue permits only error then read, join only read then error, and
yield permits both. In particular the two yield branches are reachable.

Compact counterexamples, both with `mode = "continue"`, start at
`pc = "before"`, empty text and log, and a pending reader.

* **EarlyRead** — `Before("") → Insert("x") → Read("x")`. The second log
  entry is a read where the after hook must appear. The value alone looks
  correct. The new scheduling point breaks the legacy trace.
* **UndoOnError** — `Before("") → Insert("x") → After("x") → Catch(error "after")`.
  The log still matches a valid prefix, but the buffer has reverted to `""`.
  Checking only the event log at that prefix would miss the change.

These are faults injected into a model. No candidate policy or runtime is
implicated. This finite check covers neither liveness nor the rest of the
reference language.
