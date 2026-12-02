#!/usr/bin/env bash
# F1: renaming a column in the DCM contract. Plan only; never deployed.
#   apply   -> the drop-and-add variant (the one DCM would accept)
#   run     -> plan both variants and record who catches each
#   revert  -> restore the baseline definition and confirm an empty re-plan
# shellcheck source=../_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../_lib.sh"

INPLACE="$SCENARIO_DIR/change.patch"            # CUSTOMER_SEGMENT renamed where it stands
DROP_ADD="$SCENARIO_DIR/change_drop_add.patch"  # CUSTOMER_SEGMENT removed, SEGMENT appended

case "${1:-}" in
  apply)
    apply_patch "$DROP_ADD"
    ;;
  run)
    revert_patch "$DROP_ADD"
    apply_patch "$INPLACE"
    expect_failure plan_inplace_rename "column add before end of column list" dcm-plan
    revert_patch "$INPLACE"
    apply_patch "$DROP_ADD"
    expect_failure plan_drop_add_rename "BLOCKED \([0-9]+ destructive" dcm-plan
    say "DCM itself rejects an in-place rename; the plan guard blocks the drop-and-add version DCM would accept."
    ;;
  revert)
    revert_patch "$DROP_ADD"
    revert_patch "$INPLACE"
    expect_success replan_after_revert dcm-plan
    grep -aq "No changes detected" "$OUT_DIR/replan_after_revert.out" && say "re-plan is empty: back to the deployed contract"
    ;;
  *) echo "usage: scenario.sh apply|run|revert" >&2; exit 2 ;;
esac
