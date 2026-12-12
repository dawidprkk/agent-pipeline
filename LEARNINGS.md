# Learnings

What worked, what failed, and what changed because of it. Add an entry each time an agent fails in a new way.

## Format

```
### YYYY-MM-DD: <short title>
**What happened:** ...
**Why:** ...
**Change:** prompt / workflow / CLAUDE.md edit (link the commit)
**Result:** ...
```

## Entries

### 2026-12-12: The first build "succeeded" but did nothing
**What happened:** The first real `agent:build` run (language-tutor#2) finished green. It opened no PR and posted no comment.
**Why:** In automation mode with `track_progress`, claude-code-action only reacts to the label set in `label_trigger`. The default is `claude`. Our label is `agent:build`, so the action logged "No trigger found" and skipped. The job still passed.
**Change:** Set `label_trigger: agent:build`. Added a guard step: if the agent produces no execution file, the job fails.
**Result:** A skipped agent now shows as a red run, not a silent pass.

### 2026-12-12: The action allowlist blocked the agent itself
**What happened:** The reviewer failed with "oven-sh/setup-bun is not allowed".
**Why:** claude-code-action is a composite action. It uses `oven-sh/setup-bun` inside. The repo's action allowlist only listed the action itself.
**Change:** Added `oven-sh/setup-bun@*` to the allowlist in `scripts/harden-repo.sh`.
**Result:** Locking down actions now needs a check of each action's own dependencies.
