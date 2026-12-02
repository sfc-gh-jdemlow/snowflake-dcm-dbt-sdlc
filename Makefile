# Thin wrapper over scripts/demo.sh so every step has a short, memorable name.
#   make dcm-plan                 (ENV defaults to DEV)
#   make dcm-deploy ALIAS=r1-initial CONFIRM=yes
#   make dbt ARGS="build"
#   make scenario-run S=F3
#   make check                    the static checks CI runs (no Snowflake)
ENV ?= DEV
DEMO := ENV=$(ENV) CONFIRM=$(CONFIRM) scripts/demo.sh

.PHONY: help preflight bootstrap ci-identities dcm-analyze dcm-plan dcm-deploy dcm-test \
        dcm-deployments data-generate load load-fixtures dbt-deploy dbt dbt-ci dbt-compat dbt-recover \
        refresh-dts dbt-docs dbt-log validate verify-roles scenario-apply scenario-run scenario-revert task-run purge teardown \
        leftovers test-guard check

help:            ; @$(DEMO) help
preflight:       ; @$(DEMO) preflight
bootstrap:       ; @$(DEMO) bootstrap
ci-identities:   ; @$(DEMO) ci-identities $(SUBJECT_PREFIX)
dcm-analyze:     ; @$(DEMO) dcm-analyze
dcm-plan:        ; @$(DEMO) dcm-plan
dcm-deploy:      ; @$(DEMO) dcm-deploy $(ALIAS)
dcm-test:        ; @$(DEMO) dcm-test
dcm-deployments: ; @$(DEMO) dcm-deployments
data-generate:   ; @$(DEMO) data-generate
load:            ; @$(DEMO) load $(BATCH)
load-fixtures:   ; @$(DEMO) load-fixtures
dbt-deploy:      ; @$(DEMO) dbt-deploy
dbt:             ; @$(DEMO) dbt $(ARGS)
dbt-ci:          ; @$(DEMO) dbt-ci
dbt-compat:      ; @$(DEMO) dbt-compat $(ARGS)
dbt-recover:     ; @$(DEMO) dbt-recover
refresh-dts:     ; @$(DEMO) refresh-dts
dbt-docs:        ; @$(DEMO) dbt-docs
dbt-log:         ; @$(DEMO) dbt-log $(N)
validate:        ; @$(DEMO) validate
verify-roles:    ; @$(DEMO) verify-roles
scenario-apply:  ; @S=$(S) $(DEMO) scenario-apply
scenario-run:    ; @S=$(S) $(DEMO) scenario-run
scenario-revert: ; @S=$(S) $(DEMO) scenario-revert
task-run:        ; @$(DEMO) task-run
purge:           ; @$(DEMO) purge
teardown:        ; @$(DEMO) teardown
leftovers:       ; @$(DEMO) leftovers
test-guard:      ; @python3 -m unittest discover -s scripts/tests -v
check:           ; @python3 -m unittest discover -s scripts/tests && pre-commit run --all-files
