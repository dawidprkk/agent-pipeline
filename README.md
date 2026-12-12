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
  ci.yml             lint + tests for this repo
prompts/             one instruction file per agent
scripts/
  install.sh         connect a target repo
  setup-labels.sh    create the labels
  run-summary.sh     turn a run log into a Markdown summary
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

## Cost

- GitHub Actions minutes are free for public repos.
- With `CLAUDE_CODE_OAUTH_TOKEN`, runs count against your Claude subscription's usage limits.
- The "Cost" figure in each run summary is the API list price. It is useful for comparison even on a subscription.

## Results

> Fill this in as you use it. Real numbers are the point of this repo.

| Metric | Value |
|---|---|
| Issues given to agents | – |
| PRs merged without human code changes | – |
| PRs merged after `@claude` fixes | – |
| Median cost per merged PR | – |
| Eval pass rate | – |

## Roadmap

- [x] Plan, build, review, fix workflows
- [x] Run summaries with cost and permission denials
- [ ] Eval runner over `evals/cases`
- [ ] Telemetry to Langfuse via OpenTelemetry
- [ ] Results dashboard (Vercel)
- [ ] Parallel builds in remote sandboxes (E2B / Daytona)

See [docs/security.md](docs/security.md) and [LEARNINGS.md](LEARNINGS.md).

## License

MIT
