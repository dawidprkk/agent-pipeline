# Evals

An eval set is a fixed list of tasks with a known way to check the answer. Re-run it after every prompt or model change, and you see if the change helped or hurt. Without evals, "the new prompt feels better" is a guess.

## Status

Not built yet. This folder holds the format and one example case.

## Format

One YAML file per case in `cases/`:

```yaml
id: tutor-001
repo: dawidprkk/language-tutor
base_commit: <sha before the fix>
issue: |
  <the issue text the agent gets>
check: |
  <a shell command that exits 0 when the task is solved, usually hidden tests>
```

## Plan for the runner

1. For each case: check out `base_commit` in a fresh sandbox.
2. Run the builder prompt headless (`claude -p`) with the issue text.
3. Run `check`. Record pass/fail, cost, turns and time.
4. Write a results table to `evals/results/<date>.md`.

## Where cases come from

Take real issues you already solved. The solved commit gives you the tests. 10–20 cases is enough to start.
