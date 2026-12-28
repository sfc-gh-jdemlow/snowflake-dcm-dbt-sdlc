#!/usr/bin/env bash
# One ordered entry point for the DCM + dbt Projects on Snowflake demo, used by developers
# and by the GitHub workflows alike (one implementation for local runs and CI runs).
#   scripts/demo.sh help                 list the steps in run order
#   ENV=CI|PROD scripts/demo.sh dcm-plan any step against CI or PROD instead of DEV
# Steps that change Snowflake refuse to run without CONFIRM=yes when run by hand, so a
# reviewed plan is always the gate. Every step runs preflight.sh first (wrong account = stop).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${DEMO_CONFIG:-$ROOT/config/demo.env}"
[[ -f "$CONFIG" ]] || { echo "Missing $CONFIG. Copy config/demo.env.example to config/demo.env." >&2; exit 2; }
# shellcheck disable=SC1090
source "$CONFIG"

ENV="$(printf '%s' "${ENV:-DEV}" | tr '[:lower:]' '[:upper:]')"
case "$ENV" in DEV|CI|PROD) ;; *) echo "ENV must be DEV, CI, or PROD (got '$ENV')" >&2; exit 2 ;; esac
ENV_LOWER="$(printf '%s' "$ENV" | tr '[:upper:]' '[:lower:]')"

# ---- names (all derived from DEMO_PREFIX and ENV) -----------------------------------
P="$DEMO_PREFIX"
ADMIN_DB="${P}_ADMIN"
ADMIN_WH="${P}_ADMIN_WH"
DEPLOYER_ROLE="${P}_DCM_DEPLOYER_${ENV}"     # owns the DCM project of this environment
PLAN_ROLE="${DCM_PLAN_ROLE:-$DEPLOYER_ROLE}" # CI plans PROD with the PLAN-only role instead
DB="${P}_${ENV}"
WH="${P}_WH_${ENV}"
LOADER_ROLE="${P}_LOADER_${ENV}"
TRANSFORMER_ROLE="${P}_TRANSFORMER_${ENV}"
ANALYST_ROLE="${P}_ANALYST_${ENV}"
STEWARD_ROLE="${P}_STEWARD_${ENV}"
PII_READER_ROLE="${P}_PII_READER_${ENV}"
DCM_PROJECT="${ADMIN_DB}.DCM.${P}_${ENV}"
DBT_SCHEMA="DBT_PROJECTS"
DBT_OBJECT="${P}"
DCM_DIR="$ROOT/dcm"
DCM_OUT="$DCM_DIR/out"
LOG_DIR="$ROOT/build/logs"
mkdir -p "$LOG_DIR"
# The PROD pipeline user never holds PII_READER (pii_reader_for_users in dcm/manifest.yml).
if [[ "$ENV" == "PROD" ]]; then CHECK_PII_READER="${CHECK_PII_READER:-0}"; else CHECK_PII_READER="${CHECK_PII_READER:-1}"; fi

# ---- how snow authenticates -----------------------------------------------------------
# connection: a named connection from ~/.snowflake (developers).
# oidc: a temporary connection (-x) built from SNOWFLAKE_* variables, authenticated with a
#       GitHub OIDC token; snowflakedb/snowflake-actions sets the variables (workflows).
SNOW_AUTH="${SNOW_AUTH:-connection}"
case "$SNOW_AUTH" in
  connection) CONN_ARGS=(-c "$SNOW_CONNECTION") ;;
  oidc) CONN_ARGS=(-x) ;;
  *) echo "SNOW_AUTH must be connection or oidc (got '$SNOW_AUTH')" >&2; exit 2 ;;
esac
exec 3>&1 # workflow commands (::add-mask::) go to the real stdout, never into a log file

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# GitHub OIDC tokens are short-lived and the setup action mints one per job, so a long job
# re-mints before Snowflake calls. Snowflake sessions outlive the token once connected.
oidc_refresh() {
  [[ "$SNOW_AUTH" == "oidc" && -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]] || return 0
  local now
  now="$(date +%s)"
  (( now - ${OIDC_MINTED_AT:-0} < 240 )) && return 0
  SNOWFLAKE_TOKEN="$(curl -sS --fail -H "Authorization: bearer ${ACTIONS_ID_TOKEN_REQUEST_TOKEN}" \
    "${ACTIONS_ID_TOKEN_REQUEST_URL}&audience=${SNOWFLAKE_AUDIENCE:-snowflakecomputing.com}" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["value"])')" || die "could not mint a GitHub OIDC token"
  echo "::add-mask::${SNOWFLAKE_TOKEN}" >&3
  export SNOWFLAKE_TOKEN
  OIDC_MINTED_AT="$now"
}

require_confirm() {
  [[ "${CONFIRM:-}" == "yes" ]] || die "'$1' changes Snowflake ($ENV). Review the plan, then re-run with CONFIRM=yes."
}

# Appends markdown to the GitHub job summary when running in a workflow; no-op locally.
summary() { [[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && printf '%s\n' "$@" >> "$GITHUB_STEP_SUMMARY"; return 0; }

# Runs a command, mirrors its output to build/logs/<time>_<ENV>_<name>.log, keeps its exit code.
run_logged() {
  local name="$1"; shift
  local logfile
  logfile="$LOG_DIR/$(date -u +%Y%m%dT%H%M%SZ)_${ENV}_${name}.log"
  printf '$ %s\n' "$*" > "$logfile"
  oidc_refresh
  set +e
  "$@" 2>&1 | tee -a "$logfile"
  local rc="${PIPESTATUS[0]}"
  set -e
  printf '(exit %s, log %s)\n' "$rc" "${logfile#"$ROOT"/}"
  return "$rc"
}

preflight() { oidc_refresh; SNOW_AUTH="$SNOW_AUTH" "$ROOT/scripts/preflight.sh"; }

snowsql() { oidc_refresh; snow sql "${CONN_ARGS[@]}" "$@"; }

# First value of column $1 in snow --format json output on stdin ("" when there are no rows).
json_value() {
  python3 -c 'import json,sys; r=json.load(sys.stdin); r=r[0] if r and isinstance(r[0], list) else r; v=r[0].get(sys.argv[1]) if r else None; print("" if v is None else v)' "$1"
}

# DEV only: the developer(s) who receive the DEV functional roles. CI and PROD name their
# service users in dcm/manifest.yml, so the workflows and this script render the same thing.
role_users() {
  local users="${DEMO_USERS:-}"
  if [[ -z "$users" ]]; then
    users="$(snowsql -q "SELECT CURRENT_USER() AS U" --format json | json_value U)"
  fi
  [[ "$users" =~ ^[A-Z_][A-Z0-9_$]*(,[A-Z_][A-Z0-9_$]*)*$ ]] || die "DEMO_USERS must be unquoted UPPERCASE identifiers (got '$users')"
  printf '%s' "$users"
}

# Templating variables for rendering DCM commands (analyze, plan, deploy). CI and PROD use
# the manifest values only, exactly like the official actions. DCM_EXTRA_VARS adds more,
# e.g. DCM_EXTRA_VARS="grant_ci_defer=true".
dcm_vars() {
  DCM_VAR_ARGS=()
  if [[ "$ENV" == "DEV" ]]; then
    DCM_VAR_ARGS+=(-D "prefix='${P}'" -D "functional_role_users='$(role_users)'")
  fi
  local kv
  for kv in ${DCM_EXTRA_VARS:-}; do DCM_VAR_ARGS+=(-D "$kv"); done
}

# Prepares a clean working directory for snow dcm when dcm/manifest.yml holds the committed
# placeholder '<YOUR_SNOWFLAKE_ACCOUNT>', substituting SNOWFLAKE_ACCOUNT from config/demo.env
# into build/dcm/ so dcm/manifest.yml stays clean. In CI, scripts/ci/set_account.sh already
# rewrites dcm/manifest.yml in place on the runner.
prepare_dcm_dir() {
  if grep -q '<YOUR_SNOWFLAKE_ACCOUNT>' "$DCM_DIR/manifest.yml"; then
    local acct="${SNOWFLAKE_ACCOUNT:-}"
    [[ -n "$acct" && "$acct" != "<ORG>-<ACCOUNT>" ]] || die "set SNOWFLAKE_ACCOUNT in $CONFIG (e.g. MYORG-MYACCOUNT)"
    local work="$ROOT/build/dcm"
    rm -rf "$work"
    mkdir -p "$work"
    cp "$DCM_DIR/manifest.yml" "$work/manifest.yml"
    cp -R "$DCM_DIR/sources" "$work/sources"
    [[ -d "$DCM_DIR/post_deploy" ]] && cp -R "$DCM_DIR/post_deploy" "$work/post_deploy"
    [[ -d "$DCM_DIR/streamlit" ]] && cp -R "$DCM_DIR/streamlit" "$work/streamlit"
    SNOWFLAKE_ACCOUNT="$acct" bash "$ROOT/scripts/ci/set_account.sh" "$work/manifest.yml"
    printf '%s' "$work"
  else
    printf '%s' "$DCM_DIR"
  fi
}

# snow dcm <sub> against this environment's project. DCM_ROLE overrides the role (plan).
dcm() {
  local sub="$1"; shift
  local work_dir
  work_dir="$(prepare_dcm_dir)"
  oidc_refresh
  local rc=0
  (cd "$work_dir" && snow dcm "$sub" "$DCM_PROJECT" --target "$ENV" --from "$work_dir" "$@" \
     "${CONN_ARGS[@]}" --role "${DCM_ROLE:-$DEPLOYER_ROLE}" --warehouse "$ADMIN_WH") || rc=$?
  if [[ "$work_dir" != "$DCM_DIR" && -d "$work_dir/out" ]]; then
    mkdir -p "$DCM_OUT"
    cp -R "$work_dir/out/." "$DCM_OUT/"
  fi
  return "$rc"
}

# Most recent JSON under dcm/out whose path contains $1 (plan | analyze | test | deploy).
latest_out_json() {
  python3 - "$DCM_OUT" "$1" <<'PY'
import sys
from pathlib import Path
out, kind = Path(sys.argv[1]), sys.argv[2].lower()
cands = [p for p in out.rglob("*.json") if kind in str(p.relative_to(out)).lower()] if out.exists() else []
print(max(cands, key=lambda p: p.stat().st_mtime) if cands else "")
PY
}

latest_plan() { latest_out_json plan; }

# The plan guard. GUARD_ALLOW: one reviewed pattern; GUARD_ALLOW_FILE: patterns from a file
# (the workflows pass dcm/guard_allow.txt only for PRs labeled allow-destructive).
guard() {
  local plan_file summary_md plan_project rc=0
  plan_file="$(latest_plan)"
  [[ -n "$plan_file" ]] || die "no saved plan under dcm/out (run dcm-plan first)"
  plan_project="$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])).get("metadata") or {}).get("project_name", ""))' "$plan_file")"
  if [[ -n "$plan_project" && "$plan_project" != "$DCM_PROJECT" ]]; then
    die "saved plan is for '$plan_project', expected '$DCM_PROJECT'. Run ENV=$ENV scripts/demo.sh dcm-plan first."
  fi
  summary_md="$ROOT/build/plan_summary_${ENV}.md"
  rm -f "$summary_md"
  local args=("$plan_file" --summary-md "$summary_md" --title "DCM plan for ${ENV}")
  [[ -n "${GUARD_ALLOW:-}" ]] && args+=(--allow "$GUARD_ALLOW")
  [[ -n "${GUARD_ALLOW_FILE:-}" ]] && args+=(--allow-file "$GUARD_ALLOW_FILE")
  python3 "$ROOT/scripts/dcm_plan_guard.py" "${args[@]}" || rc=$?
  [[ -f "$summary_md" ]] && summary "$(cat "$summary_md")"
  return "$rc"
}

plan_is_fresh() {
  local plan_file="$1"
  local newer
  newer="$(find "$DCM_DIR/manifest.yml" "$DCM_DIR/sources" -type f -newer "$plan_file" | head -1)"
  [[ -z "$newer" ]] || die "definitions changed after the last plan ($newer). Run dcm-plan again and review it."
}

# Primary runtime (pinned on the object). DBT_WRITEBACK=false for runs that may overlap
# others (PROD pipeline builds and the scheduled task).
dbt_exec() {
  local wb=()
  [[ "${DBT_WRITEBACK:-true}" == "false" ]] && wb=(--no-writeback)
  oidc_refresh
  snow dbt execute ${wb[@]+"${wb[@]}"} "${CONN_ARGS[@]}" --role "$TRANSFORMER_ROLE" --warehouse "$WH" \
    --database "$DB" --schema "$DBT_SCHEMA" "$DBT_OBJECT" "$@"
}

# Same, with one IMPORTS entry ($1), e.g. PROD state for Slim CI.
dbt_exec_import() {
  local import="$1"; shift
  oidc_refresh
  snow dbt execute --import "$import" "${CONN_ARGS[@]}" --role "$TRANSFORMER_ROLE" --warehouse "$WH" \
    --database "$DB" --schema "$DBT_SCHEMA" "$DBT_OBJECT" "$@"
}

dbt_exec_compat() { # one-run dbt v1 override; never writes artifacts back to the live version
  oidc_refresh
  snow dbt execute --dbt-version "$DBT_VERSION_COMPAT" --no-writeback "${CONN_ARGS[@]}" \
    --role "$TRANSFORMER_ROLE" --warehouse "$WH" --database "$DB" --schema "$DBT_SCHEMA" "$DBT_OBJECT" "$@"
}

run_validation() {
  local file="$1" role="$2"
  snowsql --role "$role" --warehouse "$WH" --format json -f "$file" --enable-templating STANDARD \
    -D "db=$DB" -D "prefix=$P" -D "env=$ENV" -D "wh=$WH" \
    -D "loader_role=$LOADER_ROLE" -D "transformer_role=$TRANSFORMER_ROLE" \
    -D "analyst_role=$ANALYST_ROLE" -D "steward_role=$STEWARD_ROLE" \
    -D "pii_reader_role=$PII_READER_ROLE" \
    -D "deployer_role=$DEPLOYER_ROLE" -D "dbt_object=$DBT_OBJECT" \
    -D "dbt_version_primary=$DBT_VERSION_PRIMARY" -D "dbt_version_compat=$DBT_VERSION_COMPAT"
}

run_post_deploy() {
  local dir="$DCM_DIR/post_deploy" f
  [[ -d "$dir" ]] || return 0
  for f in "$dir"/*.sql; do
    [[ -e "$f" ]] || continue
    run_logged "post_deploy_$(basename "$f" .sql)" snowsql --role "$DEPLOYER_ROLE" --warehouse "$ADMIN_WH" \
      -f "$f" --enable-templating JINJA -D "prefix=$P" -D "env=$ENV"
  done
}

# Tag-based masking sits outside DCM (dcm/post_deploy/01_tag_masking.sql); unset it before PURGE
# because Snowflake refuses to drop a masking policy still attached to a tag.
unset_tag_masking() {
  local target_env="$1"
  local target_db="${P}_${target_env}" target_role="${P}_DCM_DEPLOYER_${target_env}"
  snowsql --role "$target_role" --warehouse "$ADMIN_WH" -q "
    ALTER TAG IF EXISTS ${target_db}.GOVERNANCE.PII_TYPE
      UNSET MASKING POLICY ${target_db}.GOVERNANCE.PII_STRING_MASK" >/dev/null 2>&1 || true
}

# Rows in RAW (both tables). Expectations and data checks are meaningless before a load.
raw_row_count() {
  snowsql --role "$DEPLOYER_ROLE" --warehouse "$ADMIN_WH" --format json -q "
    SELECT (SELECT COUNT(*) FROM ${DB}.RAW.CUSTOMERS) + (SELECT COUNT(*) FROM ${DB}.RAW.TICKET_SALES) AS N" | json_value N
}

load_batch() {
  local batch="$1" table_dir f
  [[ "$batch" =~ ^(batch_1|batch_2|bad)$ ]] || die "unknown batch '$batch' (batch_1 | batch_2 | bad)"
  [[ -d "$ROOT/data/$batch" ]] || die "data/$batch missing; run data-generate"
  for table_dir in customers ticket_sales; do
    f="$ROOT/data/$batch/$table_dir.csv"
    [[ -f "$f" ]] || continue
    run_logged "stage_${batch}_${table_dir}" snow stage copy "$f" "@${DB}.RAW.LANDING_STAGE/${batch}/${table_dir}/" \
      --overwrite "${CONN_ARGS[@]}" --role "$LOADER_ROLE" --warehouse "$WH"
  done
  run_logged "load_${batch}" snowsql --role "$LOADER_ROLE" --warehouse "$WH" -f "$ROOT/sql/load/load_batch.sql" \
    --enable-templating STANDARD -D "db=$DB" -D "batch=$batch"
}

usage() {
  cat <<EOF
Usage: [ENV=DEV|CI|PROD] [CONFIRM=yes] scripts/demo.sh <step> [args]

Run order (see README.md and docs/SDLC.md):
  preflight                 check connection/account (every step also does this)
  bootstrap                 CONFIRM: setup/00_bootstrap.sql as ACCOUNTADMIN (once per account)
  ci-identities SUBJECT_PREFIX  CONFIRM: setup/01_ci_identities.sql (service users, network policy)
  dcm-analyze               snow dcm raw-analyze (static checks, no changes)
  dcm-plan                  snow dcm plan --save-output, then the plan guard
  dcm-deploy ALIAS          CONFIRM: guard the latest plan, then snow dcm deploy --alias ALIAS
  dcm-test                  snow dcm test (DMF expectations on RAW); skipped while RAW is empty
  dcm-deployments           deployment history of this environment's DCM project
  data-generate             regenerate data/ CSVs and verify CHECKSUMS.sha256
  load BATCH                stage copy + COPY INTO as LOADER (batch_1 | batch_2 | bad)
  load-fixtures             CI: load every batch listed in data/ci_batches.txt
  dbt-deploy                snow dbt deploy (no --force) pinned to dbt $DBT_VERSION_PRIMARY
  dbt ARGS...               snow dbt execute on dbt $DBT_VERSION_PRIMARY, e.g. 'build'
  dbt-ci                    Slim CI: build what changed (state:modified, except relation) against PROD state, else a full build
  dbt-compat ARGS...        same object, one run on dbt $DBT_VERSION_COMPAT, WRITEBACK=FALSE
  dbt-recover               rerun failed/errored/skipped nodes via SYSTEM\$DBT_GET_LAST_FAILED_RUN_TARGET
  refresh-dts               refresh MARTS.AGG_DAILY_TICKET_SALES and SERVE.DAILY_REVENUE Dynamic Tables
  dbt-docs                  static HTML via dbt $DBT_VERSION_COMPAT into build/docs/ (+ Snowsight page)
  dbt-log [N]               show the Nth-latest dbt execution row and scan its log
  validate                  run sql/validation/*.sql; FAIL rows fail the step (WARN/SKIP do not)
  verify-roles              side-by-side view of RAW/MARTS as PII_READER, TRANSFORMER, STEWARD, ANALYST
  scenario-apply|scenario-run|scenario-revert S=F1..F6   intentional failures and policy-change demo
  task-run                  CONFIRM: EXECUTE TASK RUN_DBT_BUILD once (as the deployer, the task owner)
  purge                     CONFIRM: snow dcm purge (drops everything the project manages)
  teardown                  CONFIRM: break-glass, purge + drop DEV/CI/PROD, then setup/99_*.sql
  leftovers                 list any remaining ${P}* objects

Names for ENV=$ENV: database $DB, warehouse $WH, DCM project $DCM_PROJECT (owner $DEPLOYER_ROLE),
dbt object $DB.$DBT_SCHEMA.$DBT_OBJECT
EOF
}

step="${1:-help}"; shift || true
[[ "$step" == "help" || "$step" == "-h" || "$step" == "--help" ]] && { usage; exit 0; }
if [[ "$step" != "data-generate" ]]; then
  preflight
fi

case "$step" in
  preflight) ;;

  bootstrap)
    require_confirm bootstrap
    run_logged bootstrap snowsql --role ACCOUNTADMIN -f "$ROOT/setup/00_bootstrap.sql" \
      --enable-templating STANDARD -D "prefix=$P"
    ;;

  ci-identities)
    # SUBJECT_PREFIX is the repository part of the GitHub OIDC subject, e.g.
    # repo:<owner>@<owner_id>/<repo>@<repo_id> for repositories created after 2026-07-15.
    subject_prefix="${1:-${OIDC_SUBJECT_PREFIX:-}}"
    [[ "$subject_prefix" =~ ^repo:[A-Za-z0-9_.@/-]+$ ]] || die "usage: CONFIRM=yes scripts/demo.sh ci-identities 'repo:<owner>@<id>/<repo>@<id>'"
    require_confirm ci-identities
    run_logged ci_identities snowsql --role ACCOUNTADMIN -f "$ROOT/setup/01_ci_identities.sql" \
      --enable-templating STANDARD -D "prefix=$P" -D "subject_prefix=$subject_prefix"
    ;;

  dcm-analyze)
    dcm_vars
    run_logged dcm_analyze dcm raw-analyze ${DCM_VAR_ARGS[@]+"${DCM_VAR_ARGS[@]}"} --save-output > /dev/null || die "raw-analyze failed (see build/logs)"
    analyze_file="$(latest_out_json compile_result)"
    [[ -n "$analyze_file" ]] || die "raw-analyze wrote no compile_result.json under dcm/out"
    python3 - "$analyze_file" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
print(f"raw-analyze output: {sys.argv[1]}")
files = data.get("analysis_result", {}).get("files", [])
print("  configuration:", data.get("applied_configuration", {}).get("configuration_name"))
for f in files:
    print(f"  {f.get('source_path')}: {len(f.get('definitions') or [])} definition(s)")
errors = []
def walk(node, path):
    if isinstance(node, dict):
        for k, v in node.items():
            if k.lower() in ("errors", "error", "issues") and v:
                errors.append((path + "/" + k, v))
            else:
                walk(v, path + "/" + k)
    elif isinstance(node, list):
        for i, item in enumerate(node):
            walk(item, f"{path}[{i}]")
walk(data, "")
print(f"raw-analyze: {len(errors)} issue location(s)")
for path, err in errors:
    print(f"  {path}: {json.dumps(err)[:400]}")
sys.exit(1 if errors else 0)
PY
    ;;

  dcm-plan)
    dcm_vars
    rm -f "$DCM_OUT/plan_result.json"
    DCM_ROLE="$PLAN_ROLE" run_logged dcm_plan dcm plan ${DCM_VAR_ARGS[@]+"${DCM_VAR_ARGS[@]}"} --save-output
    guard
    ;;

  dcm-deploy)
    alias_name="${1:-${ALIAS:-}}"
    [[ -n "$alias_name" ]] || die "usage: CONFIRM=yes scripts/demo.sh dcm-deploy <alias>"
    require_confirm dcm-deploy
    plan_file="$(latest_plan)"
    [[ -n "$plan_file" ]] || die "no saved plan; run dcm-plan and review it first"
    plan_is_fresh "$plan_file"
    guard
    dcm_vars
    run_logged "dcm_deploy_${alias_name}" dcm deploy ${DCM_VAR_ARGS[@]+"${DCM_VAR_ARGS[@]}"} --alias "$alias_name" --save-output
    run_post_deploy
    ;;

  dcm-test)
    rows="$(raw_row_count)"
    if [[ "${rows:-0}" == "0" ]]; then
      echo "dcm-test: SKIP (RAW is empty in $DB; expectations run after the first load)"
      summary "- \`dcm test\` skipped: RAW is empty in \`$DB\`"
      exit 0
    fi
    run_logged dcm_test dcm test --save-output
    ;;

  dcm-deployments)
    (oidc_refresh; snow dcm list-deployments "$DCM_PROJECT" "${CONN_ARGS[@]}" --role "$PLAN_ROLE" --warehouse "$ADMIN_WH")
    ;;

  data-generate)
    run_logged data_generate python3 "$ROOT/data/generate_data.py" --out "$ROOT/data"
    (cd "$ROOT/data" && shasum -a 256 -c CHECKSUMS.sha256)
    ;;

  load)
    load_batch "${1:-${BATCH:-}}"
    ;;

  load-fixtures)
    # CI fixtures: every batch in data/ci_batches.txt, in order. CUSTOMERS is a snapshot
    # (replaced per batch); TICKET_SALES is append-only and COPY skips files already loaded.
    batches="$(grep -Ev '^[[:space:]]*(#|$)' "$ROOT/data/ci_batches.txt")"
    for batch in $batches; do
      log "fixture batch: $batch"
      load_batch "$batch"
    done
    ;;

  dbt-deploy)
    compile_flag=()
    [[ "$ENV" == "CI" ]] && compile_flag=(--no-auto-compile) # the CI build compiles anyway
    run_logged dbt_deploy snow dbt deploy "$DBT_OBJECT" --source "$ROOT/dbt" \
      --database "$DB" --schema "$DBT_SCHEMA" --dbt-version "$DBT_VERSION_PRIMARY" \
      --default-target "$ENV_LOWER" ${compile_flag[@]+"${compile_flag[@]}"} \
      "${CONN_ARGS[@]}" --role "$TRANSFORMER_ROLE" --warehouse "$WH"
    snowsql --role "$TRANSFORMER_ROLE" -q "SHOW DBT PROJECTS LIKE '${DBT_OBJECT}' IN SCHEMA ${DB}.${DBT_SCHEMA}"
    ;;

  dbt)
    [[ $# -gt 0 ]] || die "usage: scripts/demo.sh dbt <dbt command and flags>"
    run_logged "dbt_v2_$1" dbt_exec "$@"
    ;;

  dbt-ci)
    # Slim CI: build only modified nodes and their children, comparing with PROD's last
    # successful run and deferring everything else to PROD relations. Falls back to a full
    # build when PROD has no successful run in the last 14 days (the first PR) or when
    # DBT_FULL_BUILD=true (the workflow sets it when the PR changes dcm/: a contract change
    # can break models whose code did not change).
    #
    # The selector is state:modified+ minus its `relation` check. CI and PROD use different
    # databases by design, so every source's relation differs between the two manifests and
    # plain state:modified+ selects the whole graph (measured in PR #3: 39 of 44 nodes). The
    # other checks still catch code, config, contract, macro, and description changes; a
    # source contract change runs a full build anyway (DBT_FULL_BUILD).
    prod_obj="${P}_PROD.${DBT_SCHEMA}.${DBT_OBJECT}"
    slim_select=(state:modified.body+ state:modified.configs+ state:modified.contract+
      state:modified.macros+ state:modified.persisted_descriptions+ state:new+)
    refresh=()
    refresh_note=""
    if [[ "${DBT_FULL_REFRESH:-false}" == "true" ]]; then refresh=(--full-refresh); refresh_note=" with --full-refresh"; fi
    state=""
    reason="DBT_FULL_BUILD=true (the PR changes dcm/)"
    if [[ "${DBT_FULL_BUILD:-false}" != "true" ]]; then
      if state="$(snowsql --role "$TRANSFORMER_ROLE" --warehouse "$WH" --format json \
          -q "SELECT SYSTEM\$DBT_GET_LAST_SUCCESSFUL_RUN_TARGET('${prod_obj}') AS S" | json_value S)"; then
        reason="no successful run of ${prod_obj} in the last 14 days"
      else
        state=""
        reason="could not read the state of ${prod_obj} (MONITOR missing?)"
      fi
    fi
    if [[ -n "$state" ]]; then
      log "Slim CI: ${slim_select[*]} against ${prod_obj}, deferring the rest to PROD"
      summary "- dbt: **Slim CI**, \`build --select ${slim_select[*]} --defer\` against \`${prod_obj}\`${refresh_note}"
      run_logged dbt_v2_slim_ci dbt_exec_import "SYSTEM\$DBT_GET_LAST_SUCCESSFUL_RUN_TARGET('${prod_obj}') as state" \
        build --state ./imports/state --defer --select "${slim_select[@]}" ${refresh[@]+"${refresh[@]}"}
    else
      log "Full build: $reason"
      summary "- dbt: **full build** ($reason)${refresh_note}"
      run_logged dbt_v2_build dbt_exec build ${refresh[@]+"${refresh[@]}"}
    fi
    ;;

  dbt-compat)
    [[ $# -gt 0 ]] || die "usage: scripts/demo.sh dbt-compat <dbt command and flags>"
    run_logged "dbt_v1_$1" dbt_exec_compat "$@"
    ;;

  dbt-recover)
    # State-based recovery (F3): import the latest failed run's target directly with
    # SYSTEM$DBT_GET_LAST_FAILED_RUN_TARGET and rerun failed tests + parents (1+result:fail+),
    # errored nodes + children (result:error+), and skipped nodes (result:skipped).
    obj="${DB}.${DBT_SCHEMA}.${DBT_OBJECT}"
    target_path="$(snowsql --role "$TRANSFORMER_ROLE" --warehouse "$WH" --format json \
      -q "SELECT SYSTEM\$DBT_GET_LAST_FAILED_RUN_TARGET('${obj}') AS T" | json_value T)"
    [[ -n "$target_path" ]] || die "no failed run target found for ${obj}"
    echo "recovering from failed run target: $target_path"
    run_logged dbt_recover dbt_exec_import "SYSTEM\$DBT_GET_LAST_FAILED_RUN_TARGET('${obj}') as state" \
      build --state ./imports/state --select "1+result:fail+" "result:error+" "result:skipped"
    ;;

  refresh-dts)
    # Refreshes dbt's Dynamic Table (as TRANSFORMER) and DCM's SERVE Dynamic Table (as DEPLOYER)
    # when present. Used after dbt builds and in CI before validation.
    run_logged refresh_marts_dt snowsql --role "$TRANSFORMER_ROLE" --warehouse "$WH" -q "
      EXECUTE IMMEDIATE \$\$
      DECLARE n INTEGER;
      BEGIN
        SHOW DYNAMIC TABLES LIKE 'AGG_DAILY_TICKET_SALES' IN SCHEMA ${DB}.MARTS;
        SELECT COUNT(*) INTO :n FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
        IF (n > 0) THEN ALTER DYNAMIC TABLE ${DB}.MARTS.AGG_DAILY_TICKET_SALES REFRESH; END IF;
      END;
      \$\$"
    run_logged refresh_serve_dt snowsql --role "$DEPLOYER_ROLE" --warehouse "$WH" -q "
      EXECUTE IMMEDIATE \$\$
      DECLARE n INTEGER;
      BEGIN
        SHOW DYNAMIC TABLES LIKE 'DAILY_REVENUE' IN SCHEMA ${DB}.SERVE;
        SELECT COUNT(*) INTO :n FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
        IF (n > 0) THEN ALTER DYNAMIC TABLE ${DB}.SERVE.DAILY_REVENUE REFRESH; END IF;
      END;
      \$\$"
    ;;

  dbt-docs)
    # Primary docs: the Snowsight dbt project details page (DAG, descriptions, __overview__),
    # which reflects the deployed version without generating anything. The classic static site
    # comes from dbt v1 (`--static` is v1-only); on dbt 2.0.0 in Snowflake, `docs generate`
    # failed in this demo while loading a DuckDB driver (see docs/RUNTIME_MATRIX.md).
    run_logged dbt_v1_docs_static dbt_exec_compat docs generate --static --target "$ENV_LOWER"
    "$ROOT/scripts/demo.sh" fetch-static-docs
    echo "Snowsight docs: Transformations > dbt Projects > ${DB}.${DBT_SCHEMA}.${DBT_OBJECT}"
    ;;

  dbt-log)
    # Latest (or Nth latest, 1-based) execution of the dbt object: history row + full dbt.log
    # saved under build/dbt_logs/, with counts of warning/deprecation/error lines.
    nth="${1:-1}"
    mkdir -p "$ROOT/build/dbt_logs"
    hist="$(snowsql --role "$TRANSFORMER_ROLE" --warehouse "$WH" --format json -q "
      SELECT QUERY_ID, STATE, DBT_VERSION, ARGS, ERROR_MESSAGE,
             DATEDIFF('millisecond', QUERY_START_TIME, QUERY_END_TIME) / 1000 AS SECONDS
      FROM TABLE(${DB}.INFORMATION_SCHEMA.DBT_PROJECT_EXECUTION_HISTORY())
      WHERE OBJECT_NAME = '${DBT_OBJECT}' AND SCHEMA_NAME = '${DBT_SCHEMA}'
      ORDER BY QUERY_START_TIME DESC LIMIT 1 OFFSET $((nth - 1))")"
    qid="$(printf '%s' "$hist" | json_value QUERY_ID)"
    [[ -n "$qid" ]] || die "no execution history for ${DB}.${DBT_SCHEMA}.${DBT_OBJECT}"
    logfile="$ROOT/build/dbt_logs/$(date -u +%Y%m%dT%H%M%SZ)_${ENV}_${qid}.log"
    snowsql --role "$TRANSFORMER_ROLE" --warehouse "$WH" --format json -q "SELECT SYSTEM\$GET_DBT_LOG('${qid}') AS LOG" \
      | json_value LOG > "$logfile"
    python3 - "$hist" "$logfile" <<'PY'
import json, re, sys
rows = json.loads(sys.argv[1]); rows = rows[0] if rows and isinstance(rows[0], list) else rows
row = rows[0]
text = re.sub(r"\x1b\[[0-9;]*m", "", open(sys.argv[2]).read())
patterns = {"warn": r"\[\s*warn\s*\]|\[WARNING\]", "deprecation": r"[Dd]eprecat", "error": r"\[\s*error\s*\]|\[ERROR\]|Compilation Error|Parsing Error"}
print(f"query_id={row['QUERY_ID']} state={row['STATE']} dbt_version={row['DBT_VERSION']} seconds={row['SECONDS']} args='{row['ARGS']}'")
if row.get("ERROR_MESSAGE"):
    print(f"error_message: {row['ERROR_MESSAGE'][:500]}")
for name, pattern in patterns.items():
    hits = [l for l in text.splitlines() if re.search(pattern, l)]
    print(f"{name:<11} lines: {len(hits)}")
    for line in hits[:8]:
        print(f"    {line.strip()[:220]}")
print(f"log saved: {sys.argv[2]}")
PY
    ;;

  fetch-static-docs)
    # Downloads the archive of the latest successful `docs generate --static` run (dbt v1 only;
    # dbt v2 does not support --static) and unzips it into build/docs/<ENV>/.
    out_dir="$ROOT/build/docs/$ENV"
    rm -rf "$out_dir"; mkdir -p "$out_dir"
    qid="$(snowsql --role "$TRANSFORMER_ROLE" --warehouse "$WH" --format json -q "
      SELECT QUERY_ID FROM TABLE(${DB}.INFORMATION_SCHEMA.DBT_PROJECT_EXECUTION_HISTORY())
      WHERE OBJECT_NAME = '${DBT_OBJECT}' AND SCHEMA_NAME = '${DBT_SCHEMA}'
        AND ARGS ILIKE '%--static%' AND STATE = 'SUCCESS'
      ORDER BY QUERY_START_TIME DESC LIMIT 1" | json_value QUERY_ID)"
    [[ -n "$qid" ]] || die "no successful 'docs generate --static' run found"
    archive="$(snowsql --role "$TRANSFORMER_ROLE" --warehouse "$WH" --format json -q "SELECT SYSTEM\$LOCATE_DBT_ARCHIVE('${qid}') AS A" | json_value A)"
    (oidc_refresh; snow stage copy "$archive" "$out_dir/" "${CONN_ARGS[@]}" --role "$TRANSFORMER_ROLE" --warehouse "$WH" >/dev/null)
    (cd "$out_dir" && unzip -oq dbt_artifacts.zip)
    found="$(find "$out_dir" -name 'static_index.html' | head -1)"
    [[ -n "$found" ]] || die "archive $archive has no static_index.html"
    echo "static docs (dbt $DBT_VERSION_COMPAT, query $qid): ${found#"$ROOT"/}"
    ;;

  validate)
    # Each check returns STATUS = PASS | WARN | SKIP | FAIL. Only FAIL fails the step:
    # SKIP means "no data yet" (a fresh environment), WARN means "expected during a staged
    # change" (for example the expand phase of expand -> adopt -> contract).
    status=0
    tmp="$(mktemp)"
    trap 'rm -f "$tmp"' EXIT
    summary "" "| Check | Status | Detail |" "| --- | --- | --- |"
    for f in "$ROOT"/sql/validation/0*.sql; do
      if [[ "$f" == *pii_reader* && "$CHECK_PII_READER" != "1" ]]; then
        log "validation: $(basename "$f") skipped (no PII_READER for the $ENV pipeline user)"
        continue
      fi
      log "validation: $(basename "$f")"
      if ! run_validation "$f" "$DEPLOYER_ROLE" > "$tmp"; then cat "$tmp"; status=1; continue; fi
      cp "$tmp" "$LOG_DIR/$(date -u +%Y%m%dT%H%M%SZ)_${ENV}_validate_$(basename "$f" .sql).json"
      python3 - "$tmp" "${GITHUB_STEP_SUMMARY:-}" <<'PY' || status=1
import json, sys
data = json.load(open(sys.argv[1]))
results = data if data and isinstance(data[0], list) else [data]
rows = [r for result in results for r in result if isinstance(r, dict) and "STATUS" in r]
width = max([len(str(r.get("CHECK_NAME", ""))) for r in rows] + [10])
for r in rows:
    print(f"  {r['STATUS']:<4}  {str(r.get('CHECK_NAME', '')):<{width}}  {r.get('DETAIL', '')}")
counts = {s: sum(1 for r in rows if r["STATUS"] == s) for s in ("PASS", "WARN", "SKIP")}
failed = [r for r in rows if r["STATUS"] not in counts]
print(f"  {counts['PASS']} PASS, {counts['WARN']} WARN, {counts['SKIP']} SKIP, {len(failed)} FAIL")
if sys.argv[2]:
    with open(sys.argv[2], "a") as out:
        for r in rows:
            detail = str(r.get("DETAIL", "")).replace("|", "\\|")
            out.write(f"| `{r.get('CHECK_NAME', '')}` | {r['STATUS']} | {detail} |\n")
sys.exit(1 if failed or not rows else 0)
PY
    done
    rm -f "$tmp"
    if [[ "$status" -eq 0 ]]; then log "validation: no FAIL rows ($ENV)"; else die "validation: at least one check FAILED ($ENV)"; fi
    ;;

  verify-roles)
    log "verify-roles ($ENV, secondary roles OFF)"
    files=("$ROOT/sql/validation/05_verify_by_role.sql")
    [[ "$CHECK_PII_READER" == "1" ]] && files=("$ROOT/sql/validation/03b_pii_reader_checks.sql" "${files[@]}")
    tmp="$(mktemp)"
    trap 'rm -f "$tmp"' EXIT
    for f in "${files[@]}"; do
      run_validation "$f" "$DEPLOYER_ROLE" > "$tmp"
      python3 - "$tmp" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
results = data if data and isinstance(data[0], list) else [data]
for r in [row for res in results for row in res if isinstance(row, dict) and "STATUS" in row]:
    print(f"  {r['STATUS']:<4}  {r['CHECK_NAME']:<28}  {r.get('DETAIL', '')}")
PY
    done
    rm -f "$tmp"
    ;;

  scenario-apply|scenario-run|scenario-revert)
    scenario="${S:-${1:-}}"
    [[ "$scenario" =~ ^F[1-6]$ ]] || die "usage: S=F1..F6 scripts/demo.sh $step"
    dir="$(find "$ROOT/scenarios" -maxdepth 1 -type d -name "${scenario}_*" | head -1)"
    [[ -n "$dir" && -f "$dir/scenario.sh" ]] || die "scenario $scenario not found"
    ROOT="$ROOT" ENV="$ENV" bash "$dir/scenario.sh" "${step#scenario-}"
    ;;

  task-run)
    require_confirm task-run
    run_logged task_run snowsql --role "$DEPLOYER_ROLE" --warehouse "$WH" \
      -q "EXECUTE TASK ${DB}.${DBT_SCHEMA}.CHECK_SOURCE_FRESHNESS"
    ;;

  purge)
    require_confirm purge
    unset_tag_masking "$ENV"
    run_logged dcm_purge dcm purge --force
    ;;

  teardown)
    # No human holds the CI or PROD deployer role, so teardown starts with a recorded
    # break-glass grant by ACCOUNTADMIN (setup/98_break_glass.sql). Each project is purged by
    # its own owner role, then dropped; setup/99_teardown_bootstrap.sql removes the rest.
    require_confirm teardown
    run_logged break_glass snowsql --role ACCOUNTADMIN -f "$ROOT/setup/98_break_glass.sql" \
      --enable-templating STANDARD -D "prefix=$P"
    for e in DEV CI PROD; do
      project="${ADMIN_DB}.DCM.${P}_${e}"
      unset_tag_masking "$e"
      (cd "$DCM_DIR" && oidc_refresh && snow dcm purge "$project" --target "$e" --from "$DCM_DIR" --force \
        "${CONN_ARGS[@]}" --role "${P}_DCM_DEPLOYER_${e}" --warehouse "$ADMIN_WH") || true
      (oidc_refresh; snow dcm drop "$project" "${CONN_ARGS[@]}" --role "${P}_DCM_DEPLOYER_${e}" --warehouse "$ADMIN_WH") || true
    done
    run_logged teardown_bootstrap snowsql --role ACCOUNTADMIN -f "$ROOT/setup/99_teardown_bootstrap.sql" \
      --enable-templating STANDARD -D "prefix=$P"
    ;;

  leftovers)
    snowsql --role ACCOUNTADMIN -q "SHOW DATABASES LIKE '${P}%'"
    snowsql --role ACCOUNTADMIN -q "SHOW WAREHOUSES LIKE '${P}%'"
    snowsql --role ACCOUNTADMIN -q "SHOW ROLES LIKE '${P}%'"
    snowsql --role ACCOUNTADMIN -q "SHOW USERS LIKE 'SVC_${P}%'"
    snowsql --role ACCOUNTADMIN -q "SHOW NETWORK POLICIES LIKE '${P}%'"
    ;;

  *) usage; die "unknown step '$step'" ;;
esac
