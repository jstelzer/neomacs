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
#   research/wayland-window-system/ewm-start.sh start   # from a TTY
#
# Environment:
#   NEOMACS_BIN  Neomacs to run (default: target/release/neomacs).
#   EWM_DIR      Where EWM is cloned (default: tmp/ewm in this repository).
set -euo pipefail

ewm_commit=cdc46d5a642a413cb6966c66f01965701c08c71f
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
neomacs="${NEOMACS_BIN:-$repo/target/release/neomacs}"
ewm="${EWM_DIR:-$repo/tmp/ewm}"
log="$repo/tmp/ewm-neomacs.log"

fetch() {
  if [[ ! -d "$ewm/.git" ]]; then
    git clone https://codeberg.org/ezemtsov/ewm.git "$ewm"
  fi
  git -C "$ewm" fetch --quiet origin
  git -C "$ewm" checkout --quiet "$ewm_commit"
  [[ "$(git -C "$ewm" rev-parse HEAD)" == "$ewm_commit" ]]
  (cd "$ewm/compositor" && cargo build --release --locked)
  ls -l "$ewm/compositor/target/release/libewm_core.so"
}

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
  start)
    if [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then
      echo "a display server is running here; EWM has no nested mode. Use a TTY." >&2
      exit 1
    fi
    [[ -f "$ewm/compositor/target/release/libewm_core.so" ]] || fetch
    export EWM_MODULE_PATH="$ewm/compositor/target/release/libewm_core.so"
    export RUST_LOG="${RUST_LOG:-ewm=debug,smithay=warn}"
    echo "log: $log"
    exec "$neomacs" --fg-daemon -Q \
      -L "$ewm/lisp" \
      --eval '(setq load-prefer-newer t)' \
      -l ewm \
      -f ewm-start-module >"$log" 2>&1
    ;;
  *)
    sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
