#!/usr/bin/env bash
# Exhaustive check of the session-messaging model with TLC. Run by hand before
# and after a change to the flow; it needs Java.
#   bash formal/session-messaging/quint/full.sh
#
# Unlike check.sh this explores every reachable state of a small instance
# (cur_s: 2 sessions, 3 sent messages; about 21 million states, 10 minutes)
# and checks the liveness properties on a smaller one (cur_l: 2 sent
# messages; about 5 minutes each).
# Do not run two copies at once, nor together with the permission-flow one:
# Quint's TLA+ export uses a fixed local port.
set -u
cd "$(dirname "$0")" || exit 1
command -v java > /dev/null || { echo "Java is required for the TLC backend."; exit 1; }

q() { bash ../../quint.sh "$@"; }
F=instances.qnt
OUT=out/full
rm -rf "$OUT"; mkdir -p "$OUT"
FAILED=0

SAFETY="S1_noDuplicate S2_conserved S3_noSilentDrop S4_replyOnce S5_activeInTurn S6_owedHanded S7_goneClean S8_links S9_limit S10_failureOnStop S11_noResteerOnReject"

verify() { # log, quint verify arguments...
  local log=$1; shift
  q verify $F --backend tlc "$@" 2>&1 | grep -v protobuf > "$log"
  # The export to TLA+ occasionally fails under load; one retry.
  grep -qE '^\[(ok|violation)\]' "$log" || q verify $F --backend tlc "$@" 2>&1 | grep -v protobuf > "$log"
  if grep -q '^\[ok\]' "$log"; then echo ok
  elif grep -q '^\[violation\]' "$log"; then echo violation
  else echo error; fi
}
expect() { # label, expected, actual, log
  local states; states=$(grep -E 'distinct states found, 0 states left' "$4" | tail -1 | sed -E 's/.* ([0-9]+) distinct.*/\1 states/')
  if [ "$2" = "$3" ]; then echo "ok   $1: $3 ${states}"
  else echo "FAIL $1: expected $2, got $3 (see formal/session-messaging/quint/$4)"; FAILED=1; fi
}

echo "== safety, every reachable state"
# shellcheck disable=SC2086
r=$(verify "$OUT/cur_s.safety.txt" --main cur_s --invariants $SAFETY)
expect "cur_s safety" ok "$r" "$OUT/cur_s.safety.txt"

echo "== seeded regressions are still caught"
while read -r inst prop; do
  r=$(verify "$OUT/$inst.$prop.txt" --main "$inst" --invariant "$prop")
  expect "$inst $prop" violation "$r" "$OUT/$inst.$prop.txt"
done <<'LIST'
m1_s S11_noResteerOnReject
m2_s S1_noDuplicate
m3_s S10_failureOnStop
m4_s S3_noSilentDrop
LIST

echo "== liveness (expected results in expected-liveness.tsv)"
while IFS=$'\t' read -r inst prop want _note; do
  case "$inst" in ''|'#'*) continue ;; esac
  r=$(verify "$OUT/$inst.$prop.txt" --main "$inst" --temporal "$prop")
  expect "$inst $prop" "$want" "$r" "$OUT/$inst.$prop.txt"
done < expected-liveness.tsv

[ $FAILED -eq 0 ] && echo "OK" || echo "FAILED"
exit $FAILED
