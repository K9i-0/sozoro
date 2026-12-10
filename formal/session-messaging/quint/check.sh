#!/usr/bin/env bash
# Fast check of the session-messaging model. Run from anywhere:
#   bash formal/session-messaging/quint/check.sh
#
# 1. typecheck
# 2. random simulation of every safety property and reachability witness in
#    every instance, compared against expected-violations.tsv (a property
#    listed there must still be violated; every other property must hold)
# 3. traces generated from the model, replayed on the real SessionMessenger
#
# After a deliberate change of behaviour: UPDATE=1 bash .../check.sh, then
# review the diff of expected-violations.tsv.
#
# Simulation is sampling, not proof: "holds" here means "no violation in
# $SAMPLES runs". The exhaustive check is full.sh (needs Java).
set -u
cd "$(dirname "$0")" || exit 1

q() { bash ../../quint.sh "$@"; }
F=instances.qnt
EXPECTED=expected-violations.tsv
SAMPLES=${SAMPLES:-20000}
STEPS=25
SEED=1
VITEST=../../../packages/bridge/node_modules/.bin/vitest
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAILED=0
fail() { echo "FAIL: $*"; FAILED=1; }

SAFETY="S1_noDuplicate S2_conserved S3_noSilentDrop S4_replyOnce S5_activeInTurn S6_owedHanded S7_goneClean S8_links S9_limit S10_failureOnStop S11_noResteerOnReject"
# Reachability: each W_* must be violated in cur, or the model no longer gets
# to the situations the properties are about.
WITNESS="W_steered W_softOwed W_hardOwed W_held W_deliverNowAwait W_failure W_link"
INSTANCES="cur m1 m2 m3 m4"
props() { case "$1" in cur) echo "$SAFETY $WITNESS" ;; *) echo "$SAFETY" ;; esac; }

# ---- 1. typecheck ----
q typecheck $F > "$TMP/typecheck.txt" 2>&1 || { cat "$TMP/typecheck.txt"; fail "typecheck"; exit 1; }
echo "typecheck: ok"

# ---- 2. simulation against the expected results ----
sim() { # instance, log, invariant names...
  local inst=$1 log=$2; shift 2
  q run --main "$inst" --invariants "$@" --max-samples "$SAMPLES" --max-steps $STEPS --seed $SEED $F > "$log" 2>&1
}
# UPDATE=1 rewrites the expected results from a fresh simulation of every cell.
# Review the diff: a line that disappears is a fix, a new line is a regression.
if [ -n "${UPDATE:-}" ]; then
  : > "$TMP/expected.tsv"
  for inst in $INSTANCES; do
    rest=$(props "$inst")
    while [ -n "${rest// /}" ]; do
      # shellcheck disable=SC2086
      sim "$inst" "$TMP/u.txt" $rest
      grep -q '^\[ok\]' "$TMP/u.txt" && break
      # One violating trace names the properties it breaks; drop them and look again.
      broken=$(sed -nE 's/^ *❌ +([A-Za-z0-9_]+).*/\1/p' "$TMP/u.txt" | tr '\n' ' ')
      [ -n "${broken// /}" ] || { echo "simulator error: $inst"; tail -3 "$TMP/u.txt"; exit 1; }
      next=""
      for p in $rest; do
        case " $broken " in *" $p "*) printf '%s\t%s\n' "$inst" "$p" >> "$TMP/expected.tsv" ;; *) next="$next $p" ;; esac
      done
      rest=$next
    done
  done
  sort "$TMP/expected.tsv" > $EXPECTED
  echo "rewrote $EXPECTED ($(wc -l < $EXPECTED | tr -d ' ') expected violations)"
  exit 0
fi

runs=0
for inst in $INSTANCES; do
  known=$(awk -F'\t' -v i="$inst" '$1==i{print $2}' $EXPECTED | tr '\n' ' ')
  holds=""
  for p in $(props "$inst"); do
    case " $known " in *" $p "*) ;; *) holds="$holds $p" ;; esac
  done
  if [ -n "$holds" ]; then
    # shellcheck disable=SC2086
    sim "$inst" "$TMP/$inst.holds.txt" $holds; runs=$((runs + 1))
    if ! grep -q '^\[ok\]' "$TMP/$inst.holds.txt"; then
      fail "$inst: a property that should hold is violated (or the run failed)"
      grep -E '❌|error' "$TMP/$inst.holds.txt" | head -5
      echo "  reproduce: bash formal/quint.sh run --main $inst --invariants$holds --max-samples $SAMPLES --max-steps $STEPS --seed $SEED formal/session-messaging/quint/$F --verbosity 3"
    fi
  fi
  for p in $known; do
    sim "$inst" "$TMP/$inst.$p.txt" "$p"; runs=$((runs + 1))
    if grep -q '^\[ok\]' "$TMP/$inst.$p.txt"; then
      fail "$inst $p: listed in $EXPECTED but no violation found. If the code was fixed, remove the line."
    elif ! grep -q '^\[violation\]' "$TMP/$inst.$p.txt"; then
      fail "$inst $p: simulator error"; tail -3 "$TMP/$inst.$p.txt"
    fi
  done
done
echo "simulation: $runs runs, $(wc -l < $EXPECTED | tr -d ' ') expected violations"

# ---- 3. replay model traces on the real SessionMessenger ----
if [ ! -x "$VITEST" ]; then
  fail "vitest not found: run npm ci in the repository root"
else
  replay() { # instance, trace count -> prints the vitest "Tests" line
    mkdir -p "$TMP/itf-$1"
    q run --main "$1" --invariant true --mbt --n-traces "$2" --max-samples "$2" --max-steps 30 --seed 11 \
      --out-itf "$TMP/itf-$1/t_{seq}.itf.json" $F > "$TMP/gen-$1.txt" 2>&1
    ls "$TMP/itf-$1" | grep -q . || { echo "no traces generated for $1:" >&2; tail -15 "$TMP/gen-$1.txt" >&2; }
    # Plain output wherever this runs: CI turns on colours and its own reporter.
    ITF_DIR="$TMP/itf-$1" NO_COLOR=1 FORCE_COLOR=0 "$VITEST" run --reporter=default \
      --config repro/vitest.config.mjs 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g' > "$TMP/replay-$1.txt"
    if ! grep -qE '^ +Tests ' "$TMP/replay-$1.txt"; then
      # vitest did not get as far as running tests: show why.
      tail -25 "$TMP/replay-$1.txt" >&2
    fi
    grep -E '^ +Tests ' "$TMP/replay-$1.txt" | sed -E 's/^ +Tests +//'
  }
  r=$(replay cur 1000)
  echo "replay cur: ${r:-error}"
  case "$r" in
    "1000 passed (1000)") ;;
    *) fail "model and SessionMessenger disagree: update sessmsg.qnt or fix the code"
       grep -E '実装=' "$TMP/replay-cur.txt" | head -5 ;;
  esac
  # The replay must be able to tell a wrong model from the code.
  for m in m1 m2 m3 m4; do
    r=$(replay $m 1000)
    echo "replay $m: ${r:-error}"
    case "$r" in *failed*) ;; *) fail "$m traces all matched the code: the replay lost its sensitivity" ;; esac
  done
fi

[ $FAILED -eq 0 ] && echo "OK" || echo "FAILED"
exit $FAILED
