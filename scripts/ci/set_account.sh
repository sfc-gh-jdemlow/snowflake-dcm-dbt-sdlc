#!/usr/bin/env bash
# Rewrites the placeholder account_identifier in dcm/manifest.yml inside the CI runner
# workspace using SNOWFLAKE_ACCOUNT (from GitHub repository variable vars.SNOWFLAKE_ACCOUNT)
# so no real Snowflake org/account name needs to be committed to source control.
set -euo pipefail

: "${SNOWFLAKE_ACCOUNT:?set repository variable SNOWFLAKE_ACCOUNT (e.g. MYORG-MYACCOUNT)}"
manifest="${1:-dcm/manifest.yml}"

if command -v yq >/dev/null 2>&1; then
  yq -i '.targets.DEV.account_identifier = strenv(SNOWFLAKE_ACCOUNT)
       | .targets.CI.account_identifier = strenv(SNOWFLAKE_ACCOUNT)
       | .targets.PROD.account_identifier = strenv(SNOWFLAKE_ACCOUNT)' "$manifest"
else
  python3 - "$manifest" "$SNOWFLAKE_ACCOUNT" <<'PY'
import re, sys
from pathlib import Path
p = Path(sys.argv[1])
acct = sys.argv[2]
text = re.sub(r"(account_identifier:\s*).*", rf"\g<1>{acct}", p.read_text())
p.write_text(text)
PY
fi

if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "SNOWFLAKE_ACCOUNT=${SNOWFLAKE_ACCOUNT}" >> "$GITHUB_ENV"
fi
