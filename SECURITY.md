# Security Policy

> **Disclaimer:** This repository is a demonstration and reference example only — it is **not** an official Snowflake product or service and is **not** supported by Snowflake Inc. (see [NOTICE](NOTICE) and [LICENSE](LICENSE)).

## Trust model

This repository demonstrates a zero-stored-secrets CI/CD architecture for Snowflake DCM Projects and dbt Projects on Snowflake:

- **No stored credentials.** GitHub Actions authenticates to Snowflake exclusively via short-lived OIDC tokens exchanged through Snowflake Workload Identity Federation (`setup/01_ci_identities.sql`). No passwords, private keys, or PATs are stored in GitHub Secrets.
- **Environment-scoped OIDC subjects.** Three GitHub Environments map to three distinct Snowflake service users:
  - `CI` -> `SVC_<prefix>_CI` (`<repo>:environment:CI`): deploys CI and runs `PLAN` (never deploy) on PROD.
  - `PROD` (protected with required reviewers, `main` branch only) -> `SVC_<prefix>_PROD` (`<repo>:environment:PROD`): deploys PROD and loads batches; does not hold `PII_READER`.
  - `PROD_PLAN` (`main` branch only, no reviewer gate) -> `SVC_<prefix>_PLANNER` (`<repo>:environment:PROD_PLAN`): nightly drift check using the `PLAN`-only role.
- **Network and authentication policies.** Each service user is restricted to GitHub-hosted runners (`SNOWFLAKE.NETWORK_SECURITY.GITHUBACTIONS_GLOBAL`) and `WORKLOAD_IDENTITY` authentication from `https://token.actions.githubusercontent.com`. Account-level network policies are left untouched.
- **Fork PR safety.** `pr.yml` uses `pull_request` (never `pull_request_target`), sets top-level `permissions: {}`, uses `persist-credentials: false`, and skips OIDC jobs on fork PRs (`head.repo.full_name == github.repository`). External fork PRs run only the offline `static` job.
- **Deployer privilege trade-off.** Using Snowflake inherited grants (`GRANT INHERITED SELECT ON ALL TABLES/VIEWS`) requires `MANAGE GRANTS ON ACCOUNT` on the DCM deployer roles (`setup/00_bootstrap.sql`). In PROD, that role is granted exclusively to `SVC_<prefix>_PROD`, never to a human or `SYSADMIN`, and every invocation requires a `PROD` GitHub Environment approval.

## Reporting a vulnerability

If you find a security issue in the workflows, scripts, or SQL definitions in this repository, please open a private security advisory through GitHub Security Advisories (the **Security** tab -> **Report a vulnerability**) rather than a public issue.
