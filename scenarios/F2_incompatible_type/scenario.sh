#!/usr/bin/env bash
# F2: an incompatible column type change in the DCM contract. Plan only; DCM rejects it.
# shellcheck source=../_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/../_lib.sh"

PATCH_FILE="$SCENARIO_DIR/change.patch"   # PURCHASE_AMOUNT NUMBER(12,2) -> VARCHAR(20)

case "${1:-}" in
  apply)
    apply_patch "$PATCH_FILE"
    ;;
  run)
    apply_patch "$PATCH_FILE"
    expect_failure plan_type_change "cannot change column" dcm-plan
    say "DCM rejects the change at plan time (CREATE OR ALTER cannot convert NUMBER to VARCHAR); nothing reaches deploy."
    ;;
  revert)
    revert_patch "$PATCH_FILE"
    expect_success replan_after_revert dcm-plan
    grep -aq "No changes detected" "$OUT_DIR/replan_after_revert.out" && say "re-plan is empty: back to the deployed contract"
    ;;
  *) echo "usage: scenario.sh apply|run|revert" >&2; exit 2 ;;
esac
