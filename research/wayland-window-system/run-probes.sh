#!/usr/bin/env bash
# Run probe.el in every editor available on this Linux machine and write one
# record per editor and display backend to OUT (default: ./out next to this
# script).  Each GUI run opens a window for about a second and closes it.
#
#   research/wayland-window-system/run-probes.sh
#
# Environment:
#   NEOMACS_BIN  Neomacs to probe (default: target/release/neomacs).
#   GNU_EMACS    A GNU Emacs to compare with (default: `emacs` on PATH).
#                A distribution's Emacs is a hint, not the pinned oracle:
#                its record names its own version and configuration.
#   OUT          Output directory.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
out="${OUT:-$here/out}"
neomacs="${NEOMACS_BIN:-$repo/target/release/neomacs}"
gnu="${GNU_EMACS:-$(command -v emacs || true)}"
mkdir -p "$out"

probe() { # label, then the command
  local label="$1"; shift
  local file="$out/$label.txt"
  rm -f "$file"
  if WSPROBE_OUT="$file" timeout 60 "$@" -Q -l "$here/probe.el" >"$out/$label.log" 2>&1 &&
    [[ -s "$file" ]]; then
    echo "ok      $label"
  else
    echo "FAILED  $label (see $out/$label.log)"
  fi
}

batch() {
  local label="$1"; shift
  if timeout 60 "$@" -Q --batch -l "$here/probe.el" >"$out/$label.txt" 2>"$out/$label.log"; then
    echo "ok      $label"
  else
    echo "FAILED  $label (see $out/$label.log)"
  fi
}

have_wayland=0; [[ -n "${WAYLAND_DISPLAY:-}" ]] && have_wayland=1
have_x=0; [[ -n "${DISPLAY:-}" ]] && have_x=1
echo "session: XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-} wayland=$have_wayland x11=$have_x"

if [[ -x "$neomacs" ]]; then
  batch neomacs-batch "$neomacs"
  ((have_wayland)) && probe neomacs-wayland "$neomacs"
  # Xwayland, when the session offers it.  docs/faq.md gives this form.
  ((have_x)) && probe neomacs-x11 env -u WAYLAND_DISPLAY -u WAYLAND_SOCKET "$neomacs"
else
  echo "skipped neomacs: $neomacs not found (cargo xtask fresh-build --release)"
fi

if [[ -n "$gnu" && -x "$gnu" ]]; then
  batch gnu-batch "$gnu"
  ((have_wayland || have_x)) && probe gnu-gui "$gnu"
else
  echo "skipped GNU Emacs: none on PATH (set GNU_EMACS)"
fi

echo
echo "records in $out"
for pair in "gnu-gui neomacs-wayland" "neomacs-x11 neomacs-wayland"; do
  set -- $pair
  if [[ -s "$out/$1.txt" && -s "$out/$2.txt" ]]; then
    echo
    echo "== $1 (<) against $2 (>)"
    diff "$out/$1.txt" "$out/$2.txt" || true
  fi
done
