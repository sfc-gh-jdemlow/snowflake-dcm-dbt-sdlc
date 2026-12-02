#!/usr/bin/env bash
# Mints a fresh GitHub Actions OIDC token for Snowflake and hands it to later steps as
# SNOWFLAKE_TOKEN. snowflakedb/snowflake-actions mints one token per job and its DCM actions
# reuse whatever SNOWFLAKE_TOKEN holds, so long jobs refresh it right before those actions.
# (scripts/demo.sh refreshes its own token the same way before each Snowflake call.)
set -euo pipefail

: "${ACTIONS_ID_TOKEN_REQUEST_URL:?the job needs permissions: id-token: write}"
: "${GITHUB_ENV:?run this inside a GitHub Actions step}"

token="$(curl -sS --fail -H "Authorization: bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
  "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=${SNOWFLAKE_AUDIENCE:-snowflakecomputing.com}" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["value"])')"
[[ -n "$token" ]] || { echo "::error::GitHub returned no OIDC token"; exit 1; }
echo "::add-mask::${token}"
echo "SNOWFLAKE_TOKEN=${token}" >> "$GITHUB_ENV"
echo "fresh OIDC token exported for the next steps"
