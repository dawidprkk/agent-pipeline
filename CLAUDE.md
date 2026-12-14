# agent-pipeline

Reusable GitHub Actions workflows that run Claude Code agents (plan, build, review, fix) on other repos. See README.md.

## Commands

- Test: `bash scripts/test-run-summary.sh && bash scripts/test-roadmap.sh && bash scripts/test-dispatch.sh && bash scripts/test-gate.sh`
- Lint workflows: `actionlint` (install: `brew install actionlint`)
- Lint scripts: `shellcheck scripts/*.sh` (install: `brew install shellcheck`)

## Rules

- Workflows in `.github/workflows/agent-*.yml` are reusable (`workflow_call`). Target repos call them from `templates/agent.yml`. A change to inputs or permissions must update both.
- If a reusable workflow needs a new GitHub permission, the caller job in `templates/agent.yml` must grant it too.
- Never put issue, comment or PR text into a `prompt:`. Only pass the repo name and numbers. See docs/security.md.
- Prompts live in `prompts/`. Keep each one short and in plain English.
- Scripts are bash with `set -euo pipefail` and must pass shellcheck.
