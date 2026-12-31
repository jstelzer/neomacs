#!/usr/bin/env bash
# Run every configuration and compare TLC's verdict with expected.txt.
# Usage: run.sh /path/to/tla2tools.jar [directory ...]   (v1.7.4,
# sha256 936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88)
# Set TLC_LOGS to a directory to keep each configuration's TLC output there,
# counterexample traces included, as <directory>-<configuration>.log.
set -euo pipefail
jar="${1:?path to tla2tools.jar}"
shift
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ $# -gt 0 ]] || set -- baseline isolates owners pool lineages
out="$(mktemp -d)"
[[ -z "${TLC_LOGS:-}" ]] || mkdir -p "$TLC_LOGS"
status=0
for dir in "$@"; do
  while read -r name verdict detail; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    module="$(cat "$here/$dir/$name.module")"
    log="$out/$dir-$name.log"
    (cd "$here/$dir" && java -XX:+UseParallelGC -DTLA-Library="$here/baseline" \
        -cp "$jar" tlc2.TLC -workers 1 -metadir "$out/states-$dir-$name" \
        -config "$name.cfg" "$module.tla") >"$log" 2>&1 || true
    if grep -q "Model checking completed. No error has been found." "$log"; then
      got="pass"
    elif violated="$(grep -o "Invariant [A-Za-z]* is violated" "$log" | head -1)"; [[ -n "$violated" ]]; then
      got="violates $(awk '{print $2}' <<<"$violated")"
    elif grep -q "Action property .* is violated" "$log"; then
      got="violates refinement"
    elif grep -q "Temporal properties were violated" "$log"; then
      got="violates liveness"
    elif grep -q "Deadlock reached" "$log"; then
      got="deadlock"
    else
      got="ERROR"
    fi
    [[ -z "${TLC_LOGS:-}" ]] || cp "$log" "$TLC_LOGS/"
    want="$verdict${detail:+ $detail}"
    states="$(grep -o "[0-9]* distinct states found" "$log" | tail -1 | awk '{print $1}' || true)"
    if [[ "$got" == "$want" ]]; then mark=ok; else mark=MISMATCH; status=1; fi
    printf '%-9s %-42s %-40s %s distinct states\n' "$mark" "$dir/$name" "$got" "${states:-?}"
    [[ "$mark" == ok ]] || tail -25 "$log"
  done <"$here/$dir/expected.txt"
done
exit $status
