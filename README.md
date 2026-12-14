# agent-pipeline

An automated pipeline that turns GitHub issues into reviewed pull requests, using Claude Code agents in GitHub Actions.

You write the issue. Agents plan, build, test and review. **You merge.**

<p align="center">
  <img src="docs/pipeline.svg" alt="Flow: you write an issue; the planner agent posts a plan; you approve; the builder agent writes code and tests and opens a PR; CI runs; the reviewer agent comments; you review, ask the fixer agent for changes, or merge to main." width="100%">
</p>

<sub>Diagram source: [docs/pipeline.excalidraw](docs/pipeline.excalidraw). Open it at [excalidraw.com](https://excalidraw.com) to edit, then export as SVG.</sub>

## Why it is built this way

- **One job per agent.** The planner, builder, reviewer and fixer each have their own prompt and tool limits. Small, focused agents are easier to debug and to measure.
- **Reusable workflows.** The logic lives here. A target repo adds one file (`templates/agent.yml`) and calls these workflows. When a prompt improves, every project gets the change.
- **Least privilege.** The planner and reviewer run in strict mode with a read-only tool list. Only the builder and fixer can push.
- **Untrusted input stays out of prompts.** Prompts get only the repo name and issue/PR number. Agents read the issue text themselves, and their prompt tells them to treat it as data. Only the repo owner can start the plan, build and fix agents.
- **Humans merge.** Agents never merge or push to `main`.
- **Every run is measured.** Each run writes a summary to the Actions page with cost, turns, time and **permission denials**. Denials matter: a run can show "success" while the agent was blocked from doing its job.

## Repo layout

```
.github/workflows/
  agent-plan.yml     planner (reusable)
  agent-build.yml    builder (reusable)
  agent-review.yml   reviewer (reusable)
  agent-fix.yml      fixer, "@claude" mentions (reusable)
  agent-roadmap.yml  roadmap planner: spec -> approved issues (reusable)
  agent-dispatch.yml dispatcher: starts the next unblocked issues (reusable)
  ci.yml             lint + tests for this repo
prompts/             one instruction file per agent
scripts/
  install.sh         connect a target repo
  setup-labels.sh    create the labels
  run-summary.sh     turn a run log into a Markdown summary
  roadmap.sh         check a roadmap plan and create its issues (no AI)
  dispatch.sh        pick the next issues to build (no AI)
templates/           files a target repo copies
evals/               benchmark of past issues (see evals/README.md)
docs/                design and security notes
```

## Connect a project

1. Create a token from your Claude subscription:
   ```bash
   claude setup-token
   ```
   Save it as the repo secret `CLAUDE_CODE_OAUTH_TOKEN`. To use API billing instead, set `ANTHROPIC_API_KEY`.
2. Install the Claude GitHub app on the target repo: https://github.com/apps/claude
3. Run the installer:
   ```bash
   ./scripts/install.sh ~/projects/my-app dawidprkk/my-app
   ```
4. Fill in the target repo's `CLAUDE.md`, especially the exact test command.
5. Commit, push, open an issue with the **Agent task** template, and add the `agent:build` label.

## Roadmap planner: from spec to issues

The roadmap agent (Opus) reads your product spec and the repo, and proposes the next issues in build order. It never creates them itself.

1. **Propose (AI).** Start the *Agents* workflow by hand (Actions tab → Run workflow). The agent writes a plan file with at most `max_tasks` tasks. It runs with a **read-only GitHub token** and no write tools.
2. **Post (no AI).** In a separate job, a script validates the plan and opens a *Roadmap proposal* issue: a summary, a task table, and the plan as JSON.
3. **You decide.** Edit the JSON in the issue if you want, or close it to reject.
4. **Apply (no AI).** Add the label `plan:approved`. The script creates the issues in order, with the label `agent:queued` and GitHub's native "blocked by" links. Re-running it is safe: it never creates the same task twice.
5. **Dispatch (no AI).** The dispatcher starts the queued issues for you (see below).

## Dispatcher: queued issues start on their own

The dispatcher is a script, not an agent. It starts the builder on a queued issue when:

- all of its "blocked by" issues are closed,
- no other build in its **lane** is running (a `lane:<name>` label, set by the roadmap; for example one `python` build and one `web` build can run side by side, but not two `python` builds that would both change the lockfile),
- fewer than `max_parallel` builds (default 2) are running.

It wakes up when a roadmap is approved, when you close an issue (merging a PR that says `Closes #N` does this), or when you run *Agents* by hand with `job: dispatch`. A started issue moves from `agent:queued` to `agent:build`. If a build fails, its issue keeps `agent:build` and holds its lane until you look at it: nothing piles up behind a broken task.

You still review and merge every PR. Merging is what moves the queue forward.

The spec can live in a private repo: set `spec_repo` and save a read-only deploy key for it as the secret `SPEC_DEPLOY_KEY`. The issues are public, so the agent is told to give each task only the detail the builder needs.

## Configuration

Each reusable workflow takes inputs. Override them in the target repo's `agent.yml`:

```yaml
  build:
    uses: dawidprkk/agent-pipeline/.github/workflows/agent-build.yml@main
    with:
      model: claude-opus-5-5
      max_turns: 80
```

| Agent | Default model | Max turns | Can push |
|---|---|---|---|
| Planner | `claude-opus-5-5` | 25 | no |
| Builder | `claude-sonnet-5-5` | 60 | yes |
| Reviewer | `claude-opus-5-5` | 30 | no |
| Fixer | `claude-sonnet-5-5` | 40 | yes |
| Roadmap | `claude-opus-5-5` | 40 | no (read-only token) |

## Cost

- GitHub Actions minutes are free for public repos.
- With `CLAUDE_CODE_OAUTH_TOKEN`, runs count against your Claude subscription's usage limits.
- The "API-price equivalent" in each run summary is what the run *would* cost at API prices. On a subscription token you are **not billed** for it: the run uses your normal plan usage. (Only if "extra usage" is turned on in your Claude account can usage past your limit cost money.) The number is still useful to compare how heavy tasks are.

## Results

Real numbers from [language-tutor](https://github.com/dawidprkk/language-tutor). Updated by hand as the project grows.

| Metric | Value |
|---|---|
| Issues given to agents | 1 |
| PRs merged | 1 |
| Lines of code written by a human in those PRs | 0 |
| Real bugs found by the reviewer agent | 1 (dashes were deleted, not turned into spaces) |
| Bugs fixed by the fixer agent after one `@claude` comment | 1 |
| Builder run (issue → PR) | 14 turns, 48 s, $0.14 API-price equivalent |
| Fixer run (comment → pushed fix with tests) | 19 s |
| Pipeline bugs found and fixed on the way | 4 (see [LEARNINGS.md](LEARNINGS.md)) |
| Eval pass rate | not measured yet |

**First full loop** ([language-tutor#2](https://github.com/dawidprkk/language-tutor/issues/2) → [#3](https://github.com/dawidprkk/language-tutor/pull/3)): I wrote the issue, then the builder opened a PR, the reviewer found an edge case, the fixer fixed it with tests after one comment, and the reviewer re-checked with 0 findings. Then I merged.

## Roadmap

- [x] Plan, build, review, fix workflows
- [x] Run summaries with cost and permission denials
- [x] Roadmap planner: spec → approved, ordered issues
- [x] Dispatcher: start the next unblocked `agent:queued` issue automatically
- [ ] Replanner: reorder work when a build fails; ask the owner before big changes
- [ ] Eval runner over `evals/cases`
- [ ] Telemetry to Langfuse via OpenTelemetry
- [ ] Results dashboard (Vercel)
- [ ] Parallel builds in remote sandboxes (E2B / Daytona)

See [docs/security.md](docs/security.md) and [LEARNINGS.md](LEARNINGS.md).

## License

MIT
