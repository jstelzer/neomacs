#!/usr/bin/env bash
# Fetch EWM at the commit issue #1743 was read against, build its module, and
# start it inside Neomacs the way EWM's own compositor/test.sh does.
#
# EWM takes over the display hardware.  Its README says: "Must run from TTY
# (no nested mode)".  Run this from a text console (Ctrl-Alt-F3), not from a
# terminal inside a desktop session.
#
#   research/wayland-window-system/ewm-start.sh fetch   # clone + build only, safe anywhere
#   research/wayland-window-system/ewm-start.sh check   # the first blocker, batch, safe anywhere
#   research/wayland-window-system/ewm-start.sh load    # load EWM and its module, batch, safe anywhere
#   research/wayland-window-system/ewm-start.sh start   # from a TTY
#
# Environment:
#   NEOMACS_BIN  Neomacs to run (default: target/release/neomacs).
#   EWM_DIR      Where EWM is cloned (default: ~/.cache/neomacs-research/ewm).
#                Must not be inside this repository.
set -euo pipefail

ewm_commit=cdc46d5a642a413cb6966c66f01965701c08c71f
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
neomacs="${NEOMACS_BIN:-$repo/target/release/neomacs}"
# Outside this repository: cargo refuses to build a package that sits under
# another workspace's root and is not a member of it.
ewm="${EWM_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/neomacs-research/ewm}"
log="$repo/tmp/ewm-neomacs.log"

fetch() {
  case "$ewm/" in
    "$repo"/*) echo "EWM_DIR must be outside $repo" >&2; exit 1 ;;
  esac
  mkdir -p "$(dirname "$ewm")"
  if [[ ! -d "$ewm/.git" ]]; then
    git clone https://codeberg.org/ezemtsov/ewm.git "$ewm"
  fi
  git -C "$ewm" fetch --quiet origin
  git -C "$ewm" checkout --quiet "$ewm_commit"
  [[ "$(git -C "$ewm" rev-parse HEAD)" == "$ewm_commit" ]]
  # PROTOTYPE: let EWM manage `neo' frames.  One list decides which window
  # systems EWM accepts (lisp/ewm-frame.el:111).  Reset first so this is
  # repeatable.  NO_NEO_PATCH=1 leaves EWM as published.
  git -C "$ewm" checkout --quiet -- lisp/ewm-frame.el
  if [[ -z "${NO_NEO_PATCH:-}" ]]; then
    sed -i.orig "s/^(defconst ewm--managed-window-systems '(pgtk pwayl)$/(defconst ewm--managed-window-systems '(pgtk pwayl neo)/" \
      "$ewm/lisp/ewm-frame.el"
    rm -f "$ewm/lisp/ewm-frame.el.orig"
    grep -q "'(pgtk pwayl neo)" "$ewm/lisp/ewm-frame.el" ||
      { echo "the EWM patch did not apply" >&2; exit 1; }
    echo "patched EWM to accept neo frames"
  fi
  (cd "$ewm/compositor" && cargo build --release --locked)
  ls -l "$ewm/compositor/target/release/libewm_core.so"
}

module="$ewm/compositor/target/release/libewm_core.so"

case "${1:-}" in
  fetch)
    fetch
    ;;
  check)
    # EWM's own test, copied from lisp/ewm-frame.el:111-122 at $ewm_commit, so
    # this needs neither the clone nor the module.
    "$neomacs" -Q --batch --eval '
(progn
  (require (quote seq))
  (princ (format "managed window systems EWM accepts: %S\n" (quote (pgtk pwayl))))
  (princ (format "feature this editor provides among them: %S\n"
                 (seq-find (function featurep) (quote (pgtk pwayl)))))
  (princ (format "(featurep (quote neo)): %S\n" (featurep (quote neo)))))'
    ;;
  load)
    # Load EWM's Lisp and its module without starting the compositor.  Safe
    # inside a desktop session.  Shows whether the module loads in Neomacs and
    # whether EWM now finds a window system it accepts.
    [[ -f "$module" ]] || fetch
    EWM_MODULE_PATH="$module" "$neomacs" -Q --batch -L "$ewm/lisp" --eval '
(progn
  (princ (format "(featurep (quote neo)) before load: %S\n" (featurep (quote neo))))
  (condition-case err
      (progn
        (require (quote ewm))
        (princ (format "ewm loaded, module feature ewm-core: %S\n" (featurep (quote ewm-core))))
        (princ (format "(ewm--window-system): %S\n"
                       (condition-case e (ewm--window-system) (error (list (quote signalled) e)))))
        (princ (format "(ewm-running): %S\n"
                       (condition-case e (ewm-running) (error (list (quote signalled) e))))))
    (error (princ (format "loading ewm signalled: %S\n" err)))))'
    ;;
  start)
    if [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then
      echo "a display server is running here; EWM has no nested mode. Use a TTY." >&2
      exit 1
    fi
    [[ -f "$module" ]] || fetch
    export EWM_MODULE_PATH="$module"
    export RUST_LOG="${RUST_LOG:-ewm=debug,smithay=warn}"
    echo "log: $log"
    exec "$neomacs" --fg-daemon -Q \
      -L "$ewm/lisp" \
      --eval '(setq load-prefer-newer t)' \
      -l ewm \
      -f ewm-start-module >"$log" 2>&1
    ;;
  *)
    sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
