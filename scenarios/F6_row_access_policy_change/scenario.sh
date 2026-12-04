#!/usr/bin/env bash
# F6: widen the row access policy in one line, verify a single-ALTER plan, deploy, and
# observe the immediate role-level result with verify-roles.
#   apply   -> patch 03_governance.sql to widen STEWARD from (CO, UT) to (CO, UT, CA, WA)
#   run     -> dcm-plan (single ALTER on CUSTOMER_REGION_FILTER); if CONFIRM=yes, deploy and
#              run verify-roles to show STEWARD's widened row count with emails still masked
#   revert  -> restore 03_governance.sql; if CONFIRM=yes, plan + redeploy to restore (CO, UT)
# shellcheck source=../_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../_lib.sh"

PATCH="$SCENARIO_DIR/change.patch"

case "${1:-}" in
  apply)
    apply_patch "$PATCH"
    ;;
  run)
    expect_success dcm_plan_widen dcm-plan
    if [[ "${CONFIRM:-}" == "yes" ]]; then
      CONFIRM=yes expect_success dcm_deploy_widen dcm-deploy "f6-widen-region-$(date -u +%Y%m%d%H%M%S)"
      expect_success verify_roles_widened verify-roles
    else
      say "plan passed (single ALTER). Re-run with CONFIRM=yes to deploy and observe verify-roles"
    fi
    ;;
  revert)
    revert_patch "$PATCH"
    if [[ "${CONFIRM:-}" == "yes" ]]; then
      expect_success dcm_plan_restore dcm-plan
      CONFIRM=yes expect_success dcm_deploy_restore dcm-deploy "f6-restore-region-$(date -u +%Y%m%d%H%M%S)"
      expect_success verify_roles_restored verify-roles
    else
      say "patch reverted locally; re-run with CONFIRM=yes to redeploy the original policy"
    fi
    ;;
  *) echo "usage: scenario.sh apply|run|revert" >&2; exit 2 ;;
esac
