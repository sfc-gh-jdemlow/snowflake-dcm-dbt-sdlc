#!/usr/bin/env bash
# F3: dbt ships a column that DCM has not deployed (dbt ahead of DCM).
#   apply   -> patch dbt to select PREFERRED_CHANNEL, redeploy the dbt object (no DCM deploy)
#   run     -> record the stage where the failure surfaces: compile or build, per runtime
#   revert  -> restore the deployed dbt code, redeploy, and recover from the failed run's state (result:error+)
# shellcheck source=../_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../_lib.sh"

PATCH="$SCENARIO_DIR/change.patch"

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
    apply_patch "$PATCH"
    expect_success dbt_deploy_ahead dbt-deploy
    ;;
  run)
    observe compile_v2 dbt compile --select stg_customers+
    observe build_v2 dbt build --select stg_customers+
    observe compile_v1 dbt-compat compile --select stg_customers+
    observe build_v1 dbt-compat build --select stg_customers+
    say "record the stage per runtime from $OUT_DIR (compile vs build) in docs/RUNTIME_MATRIX.md"
    ;;
  revert)
    revert_patch "$PATCH"
    expect_success dbt_deploy_restored dbt-deploy
    expect_success recover_state dbt-recover
    ;;
  *) echo "usage: scenario.sh apply|run|revert" >&2; exit 2 ;;
esac
