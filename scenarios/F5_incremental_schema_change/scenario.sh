#!/usr/bin/env bash
# F5: a column added upstream reaches an incremental model with on_schema_change: fail.
#   apply   -> DCM adds PROMO_CODE to RAW.TICKET_SALES (expand) and deploys it, then dbt
#              selects it in stg_ticket_sales and fct_ticket_sales (adopt) and redeploys dbt
#   run     -> incremental build: expected to fail (schema out of sync), then the documented
#              fix: build --full-refresh of the fact and its children
#   revert  -> restore the dbt code and redeploy it; the DCM column stays (removing it is a
#              contract change that the plan guard blocks)
# Locally this runs in DEV with CONFIRM=yes; in the pipeline it is two pull requests (F5a
# expand, F5b adopt) where ci-env turns red until the dbt-full-refresh label is added.
# shellcheck source=../_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../_lib.sh"

DCM_PATCH="$SCENARIO_DIR/change_dcm.patch"
DBT_PATCH="$SCENARIO_DIR/change_dbt.patch"

case "${1:-}" in
  apply)
    [[ "${CONFIRM:-}" == "yes" ]] || { say "apply deploys DCM and dbt to $ENV: re-run with CONFIRM=yes"; exit 1; }
    if patch_applied "$DBT_PATCH"; then
      say "PROMO_CODE is already adopted in dbt; revert or choose a fresh column before running F5"
      exit 1
    fi
    apply_patch "$DCM_PATCH"
    expect_success dcm_plan_expand dcm-plan
    CONFIRM=yes expect_success dcm_deploy_expand dcm-deploy "f5-promo-code-$(date -u +%Y%m%d%H%M%S)"
    apply_patch "$DBT_PATCH"
    expect_success dbt_deploy_adopt dbt-deploy
    ;;
  run)
    if ! patch_applied "$DBT_PATCH"; then
      say "run scenario-apply first so dbt selects PROMO_CODE"
      exit 1
    fi
    expect_failure build_incremental "out of sync|on_schema_change|schema change" dbt build --select fct_ticket_sales+
    expect_success build_full_refresh dbt build --full-refresh --select fct_ticket_sales+
    ;;
  revert)
    revert_patch "$DBT_PATCH"
    expect_success dbt_deploy_restored dbt-deploy
    say "PROMO_CODE stays in RAW.TICKET_SALES: removing it is a contract release (guard + allow-destructive)"
    ;;
  *) echo "usage: scenario.sh apply|run|revert" >&2; exit 2 ;;
esac
