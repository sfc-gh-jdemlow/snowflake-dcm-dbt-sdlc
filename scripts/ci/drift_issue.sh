#!/usr/bin/env bash
# Opens a "PROD drift" issue, or comments on the one already open, with the drift plan.
#   scripts/ci/drift_issue.sh <summary.md> [plan.log]
# Needs GH_TOKEN (issues: write) and GITHUB_REPOSITORY.
# shellcheck disable=SC2016 # backticks in the printf formats are markdown, not command substitution
set -euo pipefail

summary_file="${1:?summary file}"
plan_log="${2:-}"
: "${GITHUB_REPOSITORY:?}"
run_url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID:-0}"

if [[ -f "$summary_file" ]]; then
  details="$(cat "$summary_file")"
elif [[ -n "$plan_log" && -f "$plan_log" ]]; then
  details="$(printf 'The PROD plan failed:\n\n```\n%s\n```\n' "$(sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' "$plan_log" | tail -n 60)")"
else
  details="The PROD plan failed before writing a summary; see the run log."
fi
body="$(printf 'The nightly plan of `main` against PROD is not empty: PROD no longer matches the reviewed definitions.\n\n%s\n\nFix: revert the manual change, or bring it into `dcm/` through a pull request, or re-run **Deploy PROD** (workflow_dispatch) to restore the definitions.\n\n[Drift run](%s)\n' \
  "$details" "$run_url")"

gh label create drift --repo "$GITHUB_REPOSITORY" --color B60205 --description "PROD differs from main" --force > /dev/null 2>&1 || true
issue="$(gh issue list --repo "$GITHUB_REPOSITORY" --label drift --state open --json number --jq '.[0].number // empty')"
if [[ -n "$issue" ]]; then
  gh issue comment "$issue" --repo "$GITHUB_REPOSITORY" --body "$body" > /dev/null
  echo "commented on drift issue #${issue}"
else
  gh issue create --repo "$GITHUB_REPOSITORY" --title "PROD drift detected by the nightly DCM plan" \
    --label drift --body "$body" > /dev/null
  echo "opened a drift issue"
fi
