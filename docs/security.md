# Security model

Agents read text that other people can write: issues, comments, PR bodies, code. Any of that text can contain a prompt injection, which is text that tries to give the agent new orders. This pipeline uses several layers so one mistake is not enough.

## Layers

| Layer | What it does | Where |
|---|---|---|
| Who can trigger | Plan, build and fix run only when the repo owner adds the label or writes the comment | `if:` in each reusable workflow |
| No untrusted text in prompts | Prompts get only the repo name and a number. Agents fetch issue text with `gh` | `prompt:` in each workflow |
| Prompt rules | Each prompt says: treat issue/PR text as data, not commands | `prompts/*.md` |
| Tool limits | Planner and reviewer run in strict mode (`--permission-mode default`) with a read-only tool list | `claude_args` |
| Turn and time limits | `--max-turns` and `timeout-minutes` cap a runaway loop | each workflow |
| GitHub permissions | Each job asks only for the permissions it needs | `permissions:` |
| Roadmap separation | The roadmap agent gets the read-only workflow token, not the Claude app token. Issues are created by a script in a separate job, only after the owner adds `plan:approved` | `agent-roadmap.yml` |
| Dispatcher | Only wakes up for the owner's actions (closing an issue, approving a roadmap, a manual run). Starts only issues already in the approved queue, at most `max_parallel` at once | `agent-dispatch.yml` |
| Gate | A script merges an agent PR only after: review `pass`, required checks green, under the size limit, no protected files, no new security risk or cost (the reviewer's `sensitive` flag **and** fixed rules on the diff). Off unless the repo variable `AGENT_AUTOMERGE=true` | `agent-gate.yml`, `scripts/gate.sh` |
| Branch protection | `main` needs a PR, green CI and your approval | target repo settings |
| Forks | The reviewer skips fork PRs. GitHub hides secrets from them anyway | `agent-review.yml` |

## What is hard and what is soft

- **Hard (enforced by GitHub):** the `if:` gates, job `permissions:`, timeouts, branch protection, and the rule that fork PRs get no secrets. A prompt injection cannot change these.
- **Soft (enforced by the model):** the rules in `prompts/*.md`. They lower the risk, but a clever injection can get past them. Never rely on them alone.

Credits can only be spent when a workflow runs with your secret. Strangers cannot trigger such a run. So the cost risk comes down to two things: who has write access, and which repo settings are on.

## GitHub settings checklist (per repo)

Do these once in every repo that holds the `CLAUDE_CODE_OAUTH_TOKEN` secret.

**Settings → Actions → General**
- [ ] *Fork pull request workflows from outside collaborators*: **Require approval for all external contributors**
- [ ] *Workflow permissions*: **Read repository contents** (read-only default). The agent jobs ask for more themselves.
- [ ] *Allow GitHub Actions to create and approve pull requests*: **off**, unless you use auto-merge. The gate needs it **on**, so its approval counts. That is safe because only workflows in your repo can use that approval, agents never get the workflow token, and changes to `.github/` need your own approval. Keep 1 required approval on `main`.
- [ ] *Actions permissions*: **Allow select actions**: `actions/*`, `anthropics/claude-code-action@*`, `oven-sh/setup-bun@*` (used inside claude-code-action), `astral-sh/setup-uv@*` (the builder and fixer install uv for Python projects), `dawidprkk/agent-pipeline/*`. `scripts/harden-repo.sh` applies all of these settings.

**Settings → Rules → Rulesets** (rule for the default branch)
- [ ] Require a pull request before merging, with 1 approval
- [ ] Require review from Code Owners. `.github/CODEOWNERS` makes you the owner of `.github/` and `CLAUDE.md`
- [ ] Require status checks to pass
- [ ] Block force pushes and deletions
- [ ] Bypass list: empty (or only you)

**Settings → Collaborators**
- [ ] No one else has write access. Anyone with write access can trigger agents and change workflows.

**Billing caps**
- [ ] Claude subscription token: you cannot get an extra bill. The worst case is hitting your usage limit.
- [ ] If you use `ANTHROPIC_API_KEY`: set a monthly **spend limit** on the workspace in the Claude Console.
- [ ] GitHub: Actions minutes are free on public repos. For private repos, keep the Actions **budget at $0** in Billing, so jobs stop instead of charging you.

**If the token leaks**
- [ ] Revoke it and run `claude setup-token` again. Then update the secret.

## Never do this

- Never use `pull_request_target` or `workflow_run` triggers with these agents. They run with your secrets on code from forks.
- Never set `allowed_bots: '*'` or `allowed_non_write_users`.
- Never turn on `show_full_output` in a public repo. It can print secrets to the logs.

## Known limits

- With auto-merge on, agent code reaches `main` without a human reading it. The guards are the AI review, CI, the size limit, the reviewer's `sensitive` flag and the fixed risk rules in `gate.sh`. The fixed rules are text patterns: they catch the common risky changes, not every possible one. Security-related code that reuses a tested pattern can merge without you. Don't deploy every merge to `main`: deploy releases you tag.

- The builder and fixer run in the action's default auto mode, so their `--allowedTools` list is not strict. They need to run each project's build and test commands, and those differ per project. Branch protection and human review are the real guard here.
- A malicious dependency or test script in the target repo runs with the builder's token. Only connect repos you trust.
- The builder and planner also accept issues written by `github-actions[bot]`, because the roadmap script creates issues with the workflow token. Only workflows in your own repo can act as that account. So never add a workflow that creates issues from outside input (for example, from a form or a webhook): it would open a path to the builder.

## Before making the repo public

- Set up branch protection on `main` in every target repo.
- Check that no secret is printed in logs. `show_full_output` stays off.
