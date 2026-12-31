#!/usr/bin/env bash
# Run every configuration and compare TLC's verdict with expected.txt.
# Usage: run.sh /path/to/tla2tools.jar   (v1.7.4,
# sha256 936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88)
set -euo pipefail
jar="${1:?path to tla2tools.jar}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="$(mktemp -d)"
status=0
while read -r name verdict invariant; do
  [[ -z "$name" || "$name" == \#* ]] && continue
  module="$(cat "$here/$name.module")"
  log="$out/$name.log"
  (cd "$here" && java -XX:+UseParallelGC -cp "$jar" tlc2.TLC -workers 1 \
      -metadir "$out/states-$name" -config "$name.cfg" "$module.tla") >"$log" 2>&1 || true
  if grep -q "Model checking completed. No error has been found." "$log"; then
    got="pass"
  elif violated="$(grep -o "Invariant [A-Za-z]* is violated" "$log" | head -1)"; [[ -n "$violated" ]]; then
    got="violates $(awk '{print $2}' <<<"$violated")"
  else
    got="ERROR"
  fi
  want="$verdict${invariant:+ $invariant}"
  states="$(grep -o "[0-9]* distinct states found" "$log" | tail -1 | awk '{print $1}')"
  if [[ "$got" == "$want" ]]; then mark=ok; else mark=MISMATCH; status=1; fi
  printf '%-9s %-36s %-40s %s distinct states\n' "$mark" "$name" "$got" "${states:-?}"
  [[ "$mark" == ok ]] || tail -25 "$log"
done <"$here/expected.txt"
exit $status
