#!/usr/bin/env bash
# Stops the demo unless the configured connection is on the expected Snowflake account.
# Every demo.sh step calls this first, so nothing runs against the wrong account even
# when the session's default connection points elsewhere. In the workflows (SNOW_AUTH=oidc)
# the same check runs on the temporary OIDC connection.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${DEMO_CONFIG:-$ROOT/config/demo.env}"

if [[ ! -f "$CONFIG" ]]; then
  echo "preflight: missing $CONFIG (copy config/demo.env.example to config/demo.env)" >&2
  exit 2
fi
# shellcheck disable=SC1090
source "$CONFIG"
: "${EXPECTED_ACCOUNT_LOCATOR:?set EXPECTED_ACCOUNT_LOCATOR in $CONFIG}"
SNOW_AUTH="${SNOW_AUTH:-connection}"
if [[ "$SNOW_AUTH" == "oidc" ]]; then
  conn_args=(-x)
  conn_label="temporary OIDC connection (user ${SNOWFLAKE_USER:-unset})"
else
  : "${SNOW_CONNECTION:?set SNOW_CONNECTION in $CONFIG}"
  conn_args=(-c "$SNOW_CONNECTION")
  conn_label="connection '$SNOW_CONNECTION'"
fi

command -v snow >/dev/null 2>&1 || { echo "preflight: snow CLI not found on PATH" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "preflight: python3 not found on PATH" >&2; exit 2; }

# 3.28 is the oldest CLI this demo is checked against: it deploys dbt_projects_profiles.yml,
# supports --import / --no-writeback on snow dbt execute, and snow dcm purge.
cli_version="$(snow --version 2>/dev/null | head -n 1)"
if ! python3 -c "import re, sys; m=re.search(r'(\d+)\.(\d+)', sys.argv[1]); sys.exit(0 if m and (int(m.group(1)), int(m.group(2))) >= (3, 28) else 1)" "$cli_version"; then
  echo "preflight: Snowflake CLI '$cli_version' is older than 3.28 (CI pins 3.34.0)" >&2
  exit 2
fi

result="$(snow sql "${conn_args[@]}" -q "SELECT CURRENT_ACCOUNT() AS ACCOUNT_LOCATOR, CURRENT_USER() AS USER_NAME" --format json)"
read -r actual_account actual_user < <(python3 - "$result" <<'PY'
import json, sys
rows = json.loads(sys.argv[1])
if rows and isinstance(rows[0], list):  # multi-statement shape
    rows = rows[0]
print(rows[0]["ACCOUNT_LOCATOR"], rows[0]["USER_NAME"])
PY
)

if [[ "$actual_account" != "$EXPECTED_ACCOUNT_LOCATOR" ]]; then
  echo "preflight: $conn_label is on account '$actual_account', expected '$EXPECTED_ACCOUNT_LOCATOR'. Stopping." >&2
  exit 3
fi

echo "preflight: OK ($conn_label account=$actual_account user=$actual_user cli=$cli_version)"
