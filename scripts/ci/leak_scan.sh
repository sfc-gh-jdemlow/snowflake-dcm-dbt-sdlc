#!/usr/bin/env bash
# Fails if any committed file contains internal customer names, real demo account identifiers,
# personal emails, local macOS paths, or internal repo references.
# Runs in pre-commit and in the `static` job of .github/workflows/pr.yml.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

# Build patterns via concatenation so this script does not match itself if scanned directly.
p_cust="Service""Titan"
p_loc="TRB""65519"
p_acct="DEMO_""JDEMLOW"
p_org="SFSENORTH""AMERICA"
p_mail="gmail""\\.com"
p_path="/Users""/[A-Za-z0-9._-]+"
p_internal="agentmanagement""dbt"

pattern="${p_cust}|${p_loc}|${p_acct}|${p_org}|${p_mail}|${p_path}|${p_internal}"

files=()
while IFS= read -r -d '' f; do
  case "$f" in
    article/*|scripts/ci/leak_scan.sh) continue ;;
  esac
  [[ -f "$f" ]] && files+=("$f")
done < <(git ls-files -z)

if [[ ${#files[@]} -eq 0 ]]; then
  echo "leak_scan: no tracked files to scan"
  exit 0
fi

if grep -nEi "$pattern" -- "${files[@]}"; then
  echo "leak_scan: FAIL (sensitive/internal string found in tracked files)" >&2
  exit 1
fi

echo "leak_scan: OK (${#files[@]} tracked files scanned, 0 hits)"
