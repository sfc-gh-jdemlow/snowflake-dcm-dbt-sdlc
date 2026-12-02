#!/usr/bin/env bash
# F4: a bad data batch (duplicate CUSTOMER_ID, tier DIAMOND) lands in RAW.
#   apply   -> load data/bad through the LOADER role (data only, no DCM or dbt deploy)
#   run     -> record what catches it: dcm test at the source, then dbt tests on both runtimes
#   revert  -> reload the clean batch_2 and confirm dcm test and dbt build are green again
# shellcheck source=../_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../_lib.sh"

# Runs a demo step WITHOUT asserting the result; saves output and sanitized evidence.
observe() {
  local label="$1"; shift
  local out="$OUT_DIR/${label}.out"
  set +e; "$DEMO" "$@" > "$out" 2>&1; local rc=$?; set -e
  maybe_save_evidence "$out" "T6_${SCENARIO_ID}_${label}.txt"
  say "observed ($label, exit $rc)"
  return 0
}

case "${1:-}" in
  apply)
    expect_success load_bad load bad
    ;;
  run)
    observe dcm_test_bad dcm-test
    observe build_v2_bad dbt build
    observe build_v1_bad dbt-compat build
    say "failing rows: see DBT_TEST_AUDIT (store_failures) and the dcm test output in $OUT_DIR"
    ;;
  revert)
    expect_success load_clean load batch_2
    expect_success dcm_test_clean dcm-test
    expect_success build_v2_clean dbt build
    ;;
  *) echo "usage: scenario.sh apply|run|revert" >&2; exit 2 ;;
esac
