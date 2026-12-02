#!/usr/bin/env bash
# Prints the claims Snowflake checks in a GitHub Actions OIDC token for this job: issuer,
# subject, audience, environment, and token lifetime. The token itself is never printed
# and is passed to python3 via environment variable rather than CLI arguments.
set -euo pipefail

: "${ACTIONS_ID_TOKEN_REQUEST_URL:?the job needs permissions: id-token: write}"

token="$(curl -sS --fail -H "Authorization: bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
  "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=${SNOWFLAKE_AUDIENCE:-snowflakecomputing.com}" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["value"])')"
echo "::add-mask::${token}"

OIDC_TOKEN="$token" python3 - "${GITHUB_STEP_SUMMARY:-}" <<'PY'
import base64, json, os, sys

payload = os.environ["OIDC_TOKEN"].split(".")[1]
payload += "=" * (-len(payload) % 4)
claims = json.loads(base64.urlsafe_b64decode(payload))
keys = ("iss", "sub", "aud", "repository", "repository_id", "repository_owner_id",
        "environment", "ref", "event_name", "workflow", "runner_environment")
rows = [(k, claims.get(k)) for k in keys] + [("lifetime_seconds", claims["exp"] - claims["iat"])]
for key, value in rows:
    print(f"{key:>20}: {value}")
if sys.argv[1]:
    with open(sys.argv[1], "a") as out:
        out.write("### OIDC claims Snowflake will check\n\n| Claim | Value |\n| --- | --- |\n")
        out.writelines(f"| `{k}` | `{v}` |\n" for k, v in rows)
PY
