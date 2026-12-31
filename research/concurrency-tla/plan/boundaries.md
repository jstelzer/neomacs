# Where the runtime already draws boundaries

[Research plan](README.md) · [GNU source and observations](evidence.md)

Source snapshot `86d8472bfe7081542d0ecd05dcb45d067e24a710`.
The findings below describe code paths and contracts inspected in this
checkout. Test links identify useful cases to translate. The tests
themselves were not run for this audit.

## Who may run

* **Ordinary Lisp threads.** [Admission](../../../crates/neovm-eval/src/emacs_core/runtime/eval/admission.rs) selects Green by
  default, with `NEOVM_THREADS=sim` as a separate simulated path.
  [Green](../../../crates/neovm-eval/src/emacs_core/runtime/eval/green/mod.rs) gives each Lisp thread a local
  [Context](../../../crates/neovm-eval/src/emacs_core/runtime/eval/mod.rs#L4147) over one [World](../../../crates/neovm-eval/src/emacs_core/runtime/eval/world.rs#L95). The Baton
  serializes Lisp in the group. [Yield and join](../../../crates/neovm-eval/src/emacs_core/runtime/eval/green/api.rs)
  interact with [scheduler waits](../../../crates/neovm-eval/src/emacs_core/runtime/eval/green/scheduler.rs#L127), which
  distinguish runnable, join, mutex, condition, select and host requests.
  **Model** a turn holder distinct from runnable and waiting executions.
  Counting OS threads would miss the common serialization point.
* **Opt-in parallel execution.** [Between-command admission](../../../crates/neovm-eval/src/emacs_core/runtime/eval/parallel_entry/between_commands.rs)
  distinguishes first interactive mid-command fallback, a pending upgrade
  and batch admission. The [contract](../../design/parallel-threads-contract.md)
  limits fairness at command boundaries. An [owner-local stretch](../../../crates/neovm-eval/src/emacs_core/runtime/eval/parallel_entry/owner_local.rs)
  may execute admitted bytecode between tickets. Access to the World
  goes through a [serial turn](../../../crates/neovm-eval/src/emacs_core/runtime/eval/parallel_entry/serial_turn.rs). A
  [WorldTurn](../../../crates/neovm-eval/src/emacs_core/runtime/eval/parallel_entry/world_turn.rs) for the Baton group holds
  parallel owners stopped. **Model** local work, serial re-entry and
  publication separately. This shared-World path supplies a useful control
  for F, whose isolated state is a different hypothesis.
* **Worker tasks.** [WorkerRuntime](../../../crates/neovm-worker/src/lib.rs)
  rejects a full or closed queue and unsupported main affinity in `spawn`.
  `try_start_workers` chooses one persistent owner for the Elisp executor
  even when host executor width exceeds one. `execute_elisp` reads source
  bytes from an [ABI payload](../../../crates/neovm-host-abi/src/lib.rs#L124).
  [The persistence test](../../../crates/neovm-worker/src/tests/lib_test.rs#L588)
  exercises state across tasks. **Model** admission, correlation and value
  transfer separately from the number of independently scheduled stores.
  This path alone establishes neither multi-heap concurrency nor a safe
  inter-domain data protocol.

## What may be shared

* **Locations and bindings.** World storage includes the heap, obarray,
  watchers and frames. [Owner bindings](../../../crates/neovm-eval/src/emacs_core/runtime/eval/owner_bindings.rs) overlay
  projected variable locations, with unwind records and rooted slabs.
  [BufferStorage and BufferSelection](../../../crates/neovm-edit/src/buffer/buffer.rs#L7421)
  separate live/dead buffers and defaults from the owner's current buffer.
  **Model** a shared base location, per-execution binding stack and
  current target. A buffer identifier alone cannot determine independence.
  See [thread cases](../../../crates/neovm-oracle-tests/tests/oracle_default_threads.rs#L500)
  and [alias retargeting](../../../crates/neovm-oracle-tests/tests/oracle_green_alias_corners.rs)
  for a later extension beyond fixed locations.
* **Snapshots and roots.** [BufferTextSnapshot](../../../crates/neovm-edit/src/buffer/buffer.rs#L2025)
  isolates text changes using copy-on-write while Lisp property values
  remain evaluator-owned. `TextPropertyRoots` is weak. The
  [overlay test](../../../crates/neovm-edit/src/buffer/overlay/tests/overlay_test.rs#L903)
  distinguishes cached copies and live objects.
  [Park and resume](../../../crates/neovm-eval/src/emacs_core/runtime/eval/green/switch.rs#L3997) publish and retire parked
  root batches. [Termination cleanup](../../../crates/neovm-eval/src/emacs_core/runtime/eval/green/root_registry.rs) handles
  outstanding leases. **Model** the transitive graph retained by a reader
  or suspended execution, separately from authorization to mutate it.
* **Effects and retirement.** [HostRequestKey](../../../crates/neovm-eval/src/host_effect/contracts.rs#L65)
  carries session, request and generation. [Host service](../../../crates/neovm-eval/src/emacs_core/runtime/eval/green/host_service.rs)
  separates metadata from World-owned roots. Its [transport](../../../crates/neovm-eval/src/emacs_core/runtime/eval/green/host_service/transport.rs)
  distinguishes suppression before dispatch from completion after
  cancellation. Terminal notification, consuming a reply and retiring the
  registration are distinct events. Its command channel uses `unbounded()`.
  **Model** bounded capacity as an experimental condition and define exactly
  which obligation ends at each step.

## Where Lisp can run again

* [The interactive loop](../../../crates/neovm-core/src/emacs_core/commands/keyboard/command_loop.rs#L630)
  services boundary work, synchronizes the current buffer with the selected
  window and handles input through command hooks and finalization.
  [Edit preparation and notification](../../../crates/neovm-edit/src/emacs_core/editing/editfns/mod.rs#L877)
  call through [EditHost](../../../crates/neovm-eval/src/emacs_core/runtime/eval/edit_host.rs#L122) into Lisp. **Model** nested
  execution in the caller's environment and make the time of edit visibility
  explicit. A whole-command transaction would bake in an answer to P3.
* [Wait service](../../../crates/neovm-system/src/emacs_core/system/wait/mod.rs#L2345)
  checks eligibility for timers. [Timer dispatch](../../../crates/neovm-system/src/emacs_core/system/timer/mod.rs#L312)
  roots the batch and invokes `timer-event-handler`. [Timer-chain coverage](../../../crates/neovm-oracle-tests/src/divergence/timer_eventloop.rs#L191)
  separates entry current buffer and window selection. **Model** becoming
  due, being serviced and returning as separate actions.
* [ThreadComms](../../../crates/neomacs-display-runtime/src/thread_comm.rs#L1566)
  separates bounded input, render commands and a [frame mailbox](../../../crates/neomacs-display-runtime/src/thread_comm/frame_mailbox.rs)
  that can replace an unacquired presentation. [Input conversion](../../../crates/neomacs/src/input_bridge.rs)
  handles frame targets and receipts. [FrameGlyphBuffer](../../../crates/neomacs-display-protocol/src/frame_glyphs.rs#L1401)
  carries presentation identity and shared scroll data.
  [MainThreadTask](../../../crates/neomacs-display-protocol/src/main_thread_task.rs)
  can carry a closure and a cooperative pump for synchronous re-entry.
  **Model** reliable obligations separately from supersedable views and
  exercise a waiting owner called back by its callee.

## How to use prior designs

The [modular VM draft](../../neovm-rfc-modular-multithread.md) proposes
isolation. The code above also has shared storage and serialized re-entry.
[Named daemon lifecycle](../../../crates/neomacs/src/daemon.rs) and
[client behavior](../../daemon.md) offer examples of independent instance
and frame lifetimes. [Issue #1](https://github.com/jstelzer/neomacs/issues/1)
suggests useful stresses such as unrelated work during a stall, stale
generation rejection and a shared presentation service. It does not turn
these seams into a cross-process compositor. The experiment varies logical
ownership independently of deployment.

The [existing Loom study](../../../crates/neovm-core/tests/e5-thread-control-loom/README.md)
pairs protocol races with deliberate faults and reachability observations.
Use the same discipline for abstract traces. A TLA+ result here cannot
certify those lower-level wake, memory ordering or root protocols.
