# What Neomacs tells Lisp about its window system on Wayland

Working notes and probes for upstream issue
[#1743](https://github.com/eval-exec/neomacs/issues/1743) (EWM, the Emacs
Wayland Manager, does not work) and the wider question behind it. This branch
is a staging area on a fork. Nothing here is proposed for upstream as it
stands.

Every statement below is marked with how it is known:

- **read**: from source I opened, at the commit named.
- **run (macOS)**: executed on macOS 27.3, arm64, Neomacs 0.0.24 and the GNU
  oracle (`macos-ns`). Batch mode only.
- **run (Linux)**: executed on one Arch Linux machine with one output. The
  probes ran inside its COSMIC session (Wayland with Xwayland); EWM was
  built and loaded there, and started from a text console.
- **not run**: not executed.

## The question

GNU Emacs picks its window system when it is configured. An X build provides
the feature `x` and `window-system` is `x`. A pure-GTK build (`--with-pgtk`),
the one that runs natively on Wayland, provides `pgtk` and `window-system` is
`pgtk`. Packages test either one to learn where they are running.

Neomacs is one Linux binary. It picks Wayland or X11 when it starts
(`docs/faq.md`: Wayland first when `WAYLAND_DISPLAY` or `WAYLAND_SOCKET` is
set). On Wayland its window system is `neo`; on X11 it is `x` (observed, see
the next section).

So a package that asks "is this the Wayland build?" in GNU's terms gets "no"
from Neomacs, also when Neomacs is on Wayland.

## Observed on Linux (first run)

Arch Linux, COSMIC, a Wayland session with Xwayland. `run-probes.sh`, all five
records written. The GNU Emacs is the distribution's PGTK build (its feature
line has `PGTK`, `GTK3`, `NATIVE_COMP`), so it is a hint and not the oracle.

| | GNU PGTK | Neomacs on Wayland | Neomacs on X11 |
|---|---|---|---|
| `window-system`, `framep`, `terminal-live-p` | `pgtk` | `neo` | `x` |
| `(featurep 'pgtk)`, `'gtk`, `'cairo` | `t` | `nil` | `nil` |
| `pgtk-*` functions and variables probed | bound | unbound | unbound |
| `x-selection-*`, `x-window-property`, `x-send-client-message` | unbound | bound | bound |
| `(x-server-vendor)` | not fboundp | signals `error` | `"The X.Org Foundation"` |
| `window-id` frame parameter | string | symbol | string |
| `terminal-name` | | `wayland-*` | `:N` |

What this changes:

- **Neomacs already answers with a GNU window system when one fits.** On X11
  it is `x`. On Wayland it is `neo`. I had written that it is `neo`
  everywhere; that was wrong.
- **On Wayland, Neomacs is shaped like GNU's X build with no X server.** The
  `x-*` functions are bound and the `pgtk-*` ones are not. `x-server-vendor`
  is callable and signals.
- **The `window-id` frame parameter is not a string on Wayland.** Both GNU
  PGTK and Neomacs on X11 give a string. EWM reads it (`ewm.el:714`), behind
  its GTK check.

Values that matched across the records, from a second look at the files:

- `emacs-version` is `"31.1"` in all five. The GNU build is the same release
  as the oracle, configured differently, so still a hint.
- `(featurep 'neo)` is `nil` in all five, including the Neomacs GUI session
  on Wayland. No package can detect Neomacs with `featurep`.
- `(featurep 'x)` is `nil` in all five. **On X11, Neomacs has `window-system`
  `x` without the feature `x`.** Neomacs's own table
  (`c_features.rs`, row `x`) records that GNU provides `x` at
  `src/xfns.c:10498` under `HAVE_X_WINDOWS` and that this port does not. I
  have not opened `xfns.c` myself. If the table is right, no GNU build can be
  in that state.
- `(fboundp 'x-create-frame)` is `t` in all five, GNU PGTK included.
- GNU PGTK's `outer-window-id` is not a string; only its `window-id` is.

## What is established

1. **EWM refuses any window system but `pgtk` and `pwayl`.** Read:
   `lisp/ewm-frame.el:111-126` at EWM `cdc46d5`:

   ```elisp
   (defconst ewm--managed-window-systems '(pgtk pwayl) ...)
   (defun ewm--window-system ()
     (or (seq-find #'featurep ewm--managed-window-systems)
         (error "EWM requires a pgtk or native-Wayland Emacs build")))
   ```

   The same list decides which frames EWM manages
   (`ewm--output-managed-p`, by `framep-on-display`) and which frames and
   terminals it deletes at exit (`ewm.el:786-800`).

2. **Neomacs provides neither feature, and no `neo` feature.** Run (macOS),
   `ewm-start.sh check`:

   ```
   managed window systems EWM accepts: (pgtk pwayl)
   feature this editor provides among them: nil
   (featurep (quote neo)): nil
   ```

   Read: `crates/neovm-value/src/system_vocab/c_features.rs` lists `pgtk` as
   `NotBuilt`, for the reason "this port has no X/GTK/PGTK/W32/NS/Haiku/Android
   terminal -- ledger 189 measured GNU's seventh-window-system branch and
   declined it". Run (Linux): before the prototype, `(featurep 'neo)` was
   `nil` in a Neomacs GUI session on Wayland too (first-run section above).

3. **EWM already supports a second window system.** Read: `pwayl` is "a
   native-Wayland (+ Skia) Emacs build". GTK-only steps are behind
   `ewm--gtk-backed-p`, which is `(featurep 'pgtk)`. So the list is EWM's
   extension point, and a third entry is a change of the kind EWM has made
   before.

4. **EWM's Lisp calls nothing that Neomacs lacks and GNU has.** Run (macOS): I
   read all 3,610 lines of `lisp/*.el` as data, collected every symbol in
   function position, and compared `fboundp` in Neomacs and in the oracle. The
   two lists of unbound names are identical. This is the macOS surface; the
   Linux surface is not run. It says nothing about EWM's module, which is
   Rust; that was built and loaded later (prototype section below).

5. **On Linux, Neomacs exposes GNU's X function surface without the `x`
   feature.** Read: `crates/neovm-eval/src/emacs_core/lisp/provide_coupled_vars/mod.rs`.
   The `x-*` C variables are bound "because the oracle reference binary is
   built with X", and `(fboundp 'x-create-frame)` is `t`. The same comment
   calls the resulting contradiction with `lisp/cus-start.el` "ledger 179/189's
   open structural item". Upstream knows this question is open.

6. **The Linux oracle cannot observe PGTK.** Read:
   `scripts/ci/build-gnu-oracle.sh` configures `--with-x-toolkit=gtk3`
   (profile `linux-gtk3`). `scripts/ci/check-gnu-oracle.sh` lists `PGTK` among
   the features it forbids. Anything said about how a PGTK Emacs behaves is
   therefore UNATTESTED under AGENTS.md section 1, until the project has a
   PGTK profile.

7. **EWM cannot be run inside a desktop session.** Read: its README, "Must run
   from TTY (no nested mode)". The probe runs under COSMIC. EWM itself needs a
   text console.

## What to run on a Wayland machine

Build first (Arch packages are in `docs/building.md`):

```bash
cargo xtask fresh-build --release
```

**Step 1, inside the desktop session.** Records what each editor reports.

```bash
research/wayland-window-system/run-probes.sh
```

It probes Neomacs on Wayland, Neomacs forced to X11 (if the session has
Xwayland), and the `emacs` on `PATH` if there is one. Each GUI run opens a
window for about a second. Records go to `out/`, and the script prints the
differences.

The GNU Emacs a distribution ships is a hint, not the oracle. Its record
starts with its version and configuration, so the comparison names what it
was made with. Arch's `emacs-wayland` package should be a PGTK build (from
memory, not checked); its version is whatever the distribution carries.

**Step 2, batch, anywhere.** The first blocker, with no EWM needed:

```bash
research/wayland-window-system/ewm-start.sh check
```

**Step 3, from a text console.** Builds EWM at the pinned commit and starts
it in Neomacs the way EWM's own `compositor/test.sh` does:

```bash
research/wayland-window-system/ewm-start.sh fetch    # clone and build, any terminal
research/wayland-window-system/ewm-start.sh start    # Ctrl-Alt-F3, log in, run this
```

The log is `tmp/ewm-neomacs.log`. `fetch` now applies the prototype's patch
to EWM by default, and with it `start` gets past the error in item 1; the
results are in the prototype section below. With `NO_NEO_PATCH=1`, EWM as
published should stop at that error (not run on Linux; `check` shows the same
test failing). `fetch` needs EWM's build dependencies (Smithay: libseat,
libinput, udev, GBM and friends). It built on the Arch machine; the package
list is not written down.

## Prototype: option A, far enough to see what breaks next

Two changes, both marked `PROTOTYPE` where they are made:

- **Neomacs:** `lisp/term/neo-preload.el` gains `(provide 'neo)`. That file is
  in the dump, so the feature exists in every session, batch included, as
  GNU's C-provided window-system features do. It adds an entry to `features`
  that GNU does not have; whether an oracle test compares that list is not
  checked.
- **EWM:** `ewm-start.sh fetch` adds `neo` to `ewm--managed-window-systems` in
  its clone (`NO_NEO_PATCH=1` leaves EWM as published).

A third change came later, from the issue thread, and is not in the results
below:

- **EWM, at load:** `ewm-start.sh load` and `start` load `ewm-neo.el` before
  EWM. It replaces EWM's private `ewm--on-make-frame` so that a hidden frame
  is not paired with a surface, the rule EWM applies to pgtk only. It is the
  workaround posted in the issue, which its author ran with EWM's suite. It
  needs a Neomacs with upstream #1775; `NO_NEO_SNIPPET=1` leaves it out. Not
  run through this script.

Rebuild (`cargo xtask fresh-build --release`), then in order:

```bash
research/wayland-window-system/ewm-start.sh fetch   # clone, patch, build the module
research/wayland-window-system/ewm-start.sh load    # batch: does the module load, does EWM accept neo
research/wayland-window-system/ewm-start.sh start   # from a TTY
```

`load` does not start the compositor and is safe inside a desktop session.
Run on macOS: the changed Lisp file loads and `(featurep 'neo)` is then `t`;
the EWM patch changes the one line. Run on Linux: all three stages, results
below.

### Result so far (Arch Linux, same machine as the probe run)

`ewm-start.sh fetch` built EWM's module at `cdc46d5` with the one-line patch.
Arch's libdisplay-info is 0.4.0 and EWM's locked bindings ask for less than
0.4.0, so the script presented it as 0.3.99; the build and link succeeded.
That shows the 0.3 bindings link against 0.4. It does not show that EWM reads
monitor data correctly through them: the one check so far is that the single
output below came up at its own mode.

`ewm-start.sh load`, batch, on the rebuilt Neomacs:

```
(featurep (quote neo)) before load: t
ewm loaded, module feature ewm-core: t
(ewm--window-system): neo
(ewm-running): nil
```

So: the `neo` feature is in the dump, **EWM's Rust dynamic module loads in
Neomacs**, all of EWM's Lisp loads, and EWM now accepts the window system.
The first blocker from the issue is gone with one line on each side.

### EWM runs in Neomacs

`ewm-start.sh start` from a text console on the same machine (one 3840x2160
output on DP-1). The compositor started inside the Neomacs process, took the
display, and Neomacs drew a frame on it. A browser (Vivaldi) was then
launched in the session and appeared inside it, as reported by the person at
the machine. From the session's journal, for the Neomacs process:

```
Starting EWM with DRM backend (module mode)
libseat session opened, seat: seat0
Wayland socket: wayland-1
Connecting display: DP-1 3840x2160@60Hz
Notified systemd that compositor is ready
Tracking Emacs PID: ...
New toplevel 1 (neomacs)
Surface 1 is an Emacs surface
Placed Emacs frame 1 on DP-1 as FramePlacement { output: "DP-1", ... floating: false, ... }
New toplevel 2 (vivaldi-stable)
```

54 journal lines in the first two minutes. The ones that read like problems:

- `error spawning xwayland-satellite, disabling integration`: that program is
  not installed on the machine. EWM's X11 client support, unrelated to Neomacs.
- `Unable to become drm master, assuming unprivileged mode`, and
  `Failed to destroy old mode property blob`: one each, at DRM start.
- `surface missing from known popups`: twice, after the browser opened.
- `output DP-1 running faster than expected, throttling vblanks`: once.

None of these is attributed yet. They have not been compared with the same
session under GNU PGTK.

Not exercised: keyboard focus moving between Neomacs and a client, EWM's
prefix-key interception, input methods, clipboard, multiple outputs, floating
frames, frame creation and deletion, and a clean exit.

## The decision this is heading for

Not mine to make here, and not made. The options as I see them:

- **A. Neomacs stays `neo`, and provides the feature `neo`.** Packages that
  want to support it add it to their list, as EWM did for `pwayl`. Honest, and
  in line with the recorded decision in item 2. Costs a patch per package.
- **B. Neomacs answers `pgtk` when it is on Wayland.** Packages work
  unchanged, and every GTK assumption behind `(featurep 'pgtk)` becomes a lie
  Neomacs has to keep up. EWM would call GDK through `window-id`
  (`ewm.el:708-716`). The issue thread already rejects this for EWM.
- **C. Neomacs answers a runtime question GNU never had to ask.** Something
  like a function that says which display protocol this frame is on, in
  addition to A. New surface, so it needs a name nothing else uses.

A and C are compatible. Step 1's records decide how much B would have to
fake.

## Not done

- Everything on Linux has run on one machine, with one output.
- EWM in Neomacs is started, not used: the list under "Not exercised" above
  is all still open.
- The same EWM commit has not been run under GNU PGTK on that machine, so
  the journal lines above have no baseline.
- EWM as published (`NO_NEO_PATCH=1`) has not been started on Linux.
- Whether an oracle test compares `features`, which `(provide 'neo)` changes,
  is not checked.
- The GNU PGTK source (`src/pgtkterm.c`, `src/pgtkfns.c`, `lisp/term/pgtk-win.el`
  at the pinned commit) has not been read yet. Items 1 to 7 cite Neomacs and
  EWM source only.
- No internet search for prior art yet (AGENTS.md section 4).
