# shellcheck shell=bash
# Shared helpers for scenarios/<ID>/scenario.sh. Sourced, never run directly.
# scripts/demo.sh exports ROOT and ENV and has already passed preflight.sh.
set -euo pipefail

: "${ROOT:?run scenarios through scripts/demo.sh scenario-apply|scenario-run|scenario-revert}"
DEMO="$ROOT/scripts/demo.sh"
SCENARIO_DIR="$(cd "$(dirname "${BASH_SOURCE[1]}")" && pwd)"
SCENARIO_ID="$(basename "$SCENARIO_DIR")"
OUT_DIR="$ROOT/build/scenarios/$SCENARIO_ID"
mkdir -p "$OUT_DIR"

say() { printf '\n[%s] %s\n' "$SCENARIO_ID" "$*"; }

# Patches apply from the repository root (paths a/<file> b/<file>). Using `git apply`
# avoids macOS BSD vs GNU `patch` flag differences and stays exact and idempotent.
patch_applied() {
  (cd "$ROOT" && git apply --check -R "$1" >/dev/null 2>&1)
}

apply_patch() {
  if patch_applied "$1"; then say "already applied: ${1#"$ROOT"/}"; return 0; fi
  (cd "$ROOT" && git apply "$1")
}

revert_patch() {
  if ! patch_applied "$1"; then say "not applied: ${1#"$ROOT"/}"; return 0; fi
  (cd "$ROOT" && git apply -R "$1")
}

# Copies sanitized output into evidence/ only when SAVE_EVIDENCE=1 (keeps local runs clean).
maybe_save_evidence() {
  local src="$1" name="$2"
  [[ "${SAVE_EVIDENCE:-0}" == "1" ]] || return 0
  python3 "$ROOT/scripts/sanitize.py" "$src" "$name" >/dev/null
}

# Runs a demo step that is EXPECTED to fail, saves its output, and checks the failure text.
#   expect_failure <label> <regex> <demo step and args...>
expect_failure() {
  local label="$1" pattern="$2"; shift 2
  local out="$OUT_DIR/${label}.out"
  set +e; "$DEMO" "$@" > "$out" 2>&1; local rc=$?; set -e
  if [[ $rc -ne 0 ]] && grep -aEq "$pattern" "$out"; then
    say "EXPECTED FAILURE SEEN ($label, exit $rc): $(grep -aEo "$pattern" "$out" | head -1)"
  else
    say "UNEXPECTED RESULT ($label, exit $rc); see ${out#"$ROOT"/}"
    return 1
  fi
  maybe_save_evidence "$out" "T6_${SCENARIO_ID}_${label}.txt"
}

# Runs a demo step that is EXPECTED to succeed and saves its output as evidence.
expect_success() {
  local label="$1"; shift
  local out="$OUT_DIR/${label}.out"
  set +e; "$DEMO" "$@" > "$out" 2>&1; local rc=$?; set -e
  maybe_save_evidence "$out" "T6_${SCENARIO_ID}_${label}.txt"
  if [[ $rc -ne 0 ]]; then say "FAILED ($label, exit $rc); see ${out#"$ROOT"/}"; return 1; fi
  say "ok ($label)"
}
