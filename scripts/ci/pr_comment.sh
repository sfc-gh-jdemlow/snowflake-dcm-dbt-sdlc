#!/usr/bin/env bash
# Creates or updates one comment on the current pull request, found by a hidden marker, so
# every push updates the same comment instead of adding a new one.
#   scripts/ci/pr_comment.sh <marker> <body.md> [fallback.log]
# When <body.md> does not exist (the step that writes it failed), the comment shows the last
# lines of [fallback.log] instead, so reviewers still see why the check is red.
# Needs GH_TOKEN (pull-requests: write), PR_NUMBER, and GITHUB_REPOSITORY.
# shellcheck disable=SC2016 # backticks in the printf formats are markdown, not command substitution
set -euo pipefail

marker="<!-- ${1:?marker} -->"
body_file="${2:?body file}"
fallback_log="${3:-}"
: "${PR_NUMBER:?set PR_NUMBER}" "${GITHUB_REPOSITORY:?}"
run_url="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID:-0}"

if [[ -f "$body_file" ]]; then
  body="$(cat "$body_file")"
elif [[ -n "$fallback_log" && -f "$fallback_log" ]]; then
  tail_text="$(sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g' "$fallback_log" | tail -n 60)"
  body="$(printf '### %s: FAILED before the guard ran\n\nLast lines of `%s`:\n\n```\n%s\n```\n' \
    "${COMMENT_TITLE:-DCM plan}" "$(basename "$fallback_log")" "$tail_text")"
else
  body="$(printf '### %s: no output\n\nThe step failed before writing a summary. See the run log.\n' "${COMMENT_TITLE:-DCM plan}")"
fi
body="$(printf '%s\n%s\n\n[Workflow run](%s) for %s\n' "$marker" "$body" "$run_url" "${GITHUB_SHA:-}")"

existing="$(gh api --paginate "repos/${GITHUB_REPOSITORY}/issues/${PR_NUMBER}/comments" \
  --jq ".[] | select(.body | contains(\"${marker}\")) | .id" | head -n 1)"
if [[ -n "$existing" ]]; then
  gh api -X PATCH "repos/${GITHUB_REPOSITORY}/issues/comments/${existing}" -f body="$body" > /dev/null
  echo "updated comment ${existing} on #${PR_NUMBER}"
else
  gh api -X POST "repos/${GITHUB_REPOSITORY}/issues/${PR_NUMBER}/comments" -f body="$body" > /dev/null
  echo "added a comment on #${PR_NUMBER}"
fi
