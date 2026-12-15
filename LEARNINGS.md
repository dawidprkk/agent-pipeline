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

### 2026-12-15: The builder finished the work but could not open the PR
**What happened:** On language-tutor#94 the code was done, tested and pushed, but there was no PR. The `web` lane stopped.
**Why:** `gh pr create` is allowed, but the way the builder called it was not. First the PR text had Markdown headings (`##`) inside a quoted argument, which the safety check denies. Then the builder put the text in a file, but joined `gh pr create` with `rm`, and `rm` is denied. A denied part blocks the whole command. It also could not run `gh pr list` to check.
**Change:** The prompt gives one exact way: write `.pr-body.md` with the Write tool, then run `gh pr create --body-file` alone. Git ignores that file, so nothing needs deleting. The prompt also lists what gets denied. It allows one retry in the simple form, and says not to look for a way around a real denial. `gh pr list` (read-only) is allowed now.
**Result:** <fill in after the next builds>.

### 2026-12-15: Builders opened good PRs as drafts because they couldn't run the database tests
**What happened:** language-tutor#101 and #106 stopped for the owner as drafts. In both, the code was fine and CI passed every database test.
**Why:** The builder started the local database itself, but could not point the tests at it. The allowlist matches how a command starts (`uv`, `npm`, ...), so `DATABASE_URL=... uv run pytest`, `export` and `env` were all denied. Drafts also skip the AI review, so the owner had to read the code.
**Change:** The build and fix jobs start the database and set `DATABASE_URL` before the agent runs. The prompts say: tests that can't run here but run in CI are no reason for a draft.
**Result:** <fill in after the next database task>.

### 2026-12-15: A temporary GitHub error crashed the gate, and nobody was told
**What happened:** On language-tutor#99 the reviewer asked for a fix. The gate added the `fix-round-1` label and crashed before it started the fixer. The PR sat for 18 minutes with no message, and the `python` lane stopped.
**Why:** GitHub answered one call with "502 Bad Gateway". The script stops on the first error. A crash also writes no comment, so the owner gets no notification. #97 had the same silence earlier that day.
**Change:** `gh-retry.sh` wraps `gh` in the gate and the dispatcher: up to 4 attempts on 5xx and connection errors, no retry on other errors. If the gate still crashes, a last step @mentions the owner on the PR with a link to the run.
**Result:** <fill in after the next GitHub error>. #99 was unblocked by removing the label and rerunning the failed job.

### 2026-12-15: Two lanes merged in the same second and one gate crashed
**What happened:** On language-tutor#97 the review and the checks passed, but the gate job failed. The PR stayed open with no comment or label, and the `python` lane stopped.
**Why:** The gate merged #98 (`web` lane) at the same moment. GitHub refused the second merge: "Base branch was modified. Review and try the merge again." The script ran under `set -e` with no retry, so it just exited.
**Change:** The gate tries up to 5 times on that error. Any other merge error, or 5 failures, goes to the owner as `needs-decision` with GitHub's message, so a lane never stops silently.
**Result:** <fill in after the next collision>. #97 was unblocked by rerunning the failed job.

### 2026-12-15: The gate asked the owner too often
**What happened:** 7 of 29 agent PRs in language-tutor stopped as "security-sensitive". The owner merged 6 of them unchanged. Only #78 needed a change (an outdated default model).
**Why:** The reviewer set `sensitive` by topic: anything near login, tokens or row-level security. Reusing a tested pattern counted the same as inventing a new one. Asking too often is a risk too: people start to click "merge" without reading.
**Change:** `sensitive` now means a *new* security risk or cost. A second flag, `touches_security`, only marks the merge: a 🔒 in the commit title, also added by a script check on the diff. Because the AI now decides more, `gate.sh` also checks the diff with fixed rules: auth files, new keys in `.env` files, and risky migrations.
**Result:** Replaying the fixed rules on all 29 PRs stops #33 (token checks), #50 (login) and #78 (new API key), and none of the other 4. The reviewer's new flag can't be replayed; check it on the next batch.

### 2026-12-14: A dispatched build branched from a PR's merge ref, and its PR got no checks
**What happened:** language-tutor#62 (issue #59) sat for 20 minutes with no CI, no review and no gate. The PR had a merge conflict with `main`, and GitHub does not run `pull_request` workflows for a conflicting PR.
**Why:** The gate auto-merged #61 and then dispatched the next build in the same run, whose event was `pull_request`. There, `actions/checkout` with no `ref` checks out `refs/pull/61/merge`, a test-merge commit. The builder branched from it. After #61 was squash-merged, `main` had a different commit with the same change, so the new branch conflicted with it.
**Change:** The builder's checkout sets `ref: ${{ github.event.repository.default_branch }}`. #62 was fixed by cherry-picking the builder's commit onto `main`.
**Result:** <fill in after the next build dispatched by the gate>. Lesson: in reusable workflows, never rely on checkout's default ref; the calling event decides it.

### 2026-12-14: GitHub dropped the reviewer's verdict as a possible secret
**What happened:** On language-tutor#54 the reviewer posted ✅ and returned `{"verdict":"pass", ...}`, but the gate said "the reviewer gave no valid verdict" and asked the owner.
**Why:** The review job log said "Skip output 'verdict' since it may contain secret". GitHub drops a job output when it matches a masked value, so the gate got an empty string. It depends on the wording of the reason ("…adds Bearer access-token handling."); other verdicts in the same hour passed through.
**Change:** When the `verdict` input is empty, the gate downloads the reviewer's log artifact from the same run (`agent-review-<pr>-<run_id>-<attempt>`) and reads `structured_output` from its `result` message. The text is the same one the reviewer already posts as a PR comment, so nothing new is exposed.
**Result:** <fill in after the next empty-verdict case>. Lesson: don't pass free text between jobs as outputs; GitHub may silently drop it.

### 2026-12-14: Two roadmap proposals were posted at the same time
**What happened:** language-tutor got two near-identical proposals, #37 and #38, two minutes apart.
**Why:** The owner started a manual roadmap run and, in the same second, closed the old proposal #35. Closing an issue runs the dispatcher; the queue was empty, so it started an automatic proposal. Its `check` job counted open proposals at the start: zero, because #35 was just closed and #37 did not exist yet. Then the agent ran for about three minutes and posted #38 after #37.
**Change:** `roadmap.sh propose` checks again right before posting when `SKIP_IF_OPEN=true`; automatic runs set it, manual runs don't. The `post` job runs in its own concurrency group, so two posts can't check and create at the same time. Tests in `scripts/test-roadmap.sh`.
**Result:** <fill in after the next automatic proposal>. Lesson: a check that runs before a long agent step is stale by the time the step ends; check again just before the write.

### 2026-12-14: A manual roadmap run wrote a proposal but never posted it
**What happened:** A manual roadmap run on language-tutor finished green. The `propose` job wrote a plan (in the run's `roadmap-proposal` artifact), but `post` was skipped, so no proposal issue appeared.
**Why:** #11 added a `check` job that runs only for automatic proposals. `propose` had `always()` and ran anyway. `post` had no `if:`, so it got the implicit `success()`, which is false when any job upstream was skipped, not only its direct `needs`.
**Change:** `post` now has `if: always() && needs.propose.result == 'success'`.
**Result:** The next manual run posted language-tutor#37. Lesson: when a job in a chain can be skipped, every job after it needs `always()` plus an explicit result check.

### 2026-12-14: The first dispatched build could not write a single file
**What happened:** The dispatcher started the builder on language-tutor#16. It ran 9 turns, created a branch, and stopped: "every write to the repo was denied". The new no-PR check then asked the owner for a "decision", with a message that didn't say what was wrong.
**Why:** A dispatched build runs without `track_progress`. In that mode claude-code-action adds no tools of its own, so only the `--allowedTools` list counts, and it had no `Write`/`Edit` and no test commands. Label-started builds hid this, because track-progress mode adds the editing tools. The new automatic fixer mode had the same gap.
**Change:** Builder and fixer list `Read,Write,Edit,MultiEdit,Glob,Grep,LS` explicitly, plus a `project_tools` input (default: `uv`, `npm`, `npx`, `node`, `make`). The no-PR escalation now quotes the builder's last message and says when tools were blocked, because that points at the pipeline, not the issue.
**Result:** On the retry the builder wrote the code, then stopped again: `uv` is not installed on GitHub's runners, so it could not run the checks. The new escalation comment showed that reason directly. Fix: the builder and fixer install uv when the repo has a `uv.lock`. Also added a `/retry` comment command, because answering an escalation took four label changes.

### 2026-12-14: The fixer pushed with the workflow token, so CI waited for approval and the review failed
**What happened:** On language-tutor#14 the fixer pushed a fix. CI waited for the owner to click "approve and run", and the reviewer failed with "Workflow initiated by non-human actor: github-actions".
**Why:** The commit's author was `claude[bot]`, but the *push* was made with the workflow's `GITHUB_TOKEN`, so GitHub saw `github-actions[bot]` as the actor. `actions/checkout` v6 stores its token in a separate file linked through an `includeIf` entry. claude-code-action removes the token only from `include.path` entries, so it missed it (its log said "No existing authentication headers to remove"). Git then sent the leftover workflow token instead of the Claude app token. The builder hid the problem: its first push goes to a new branch, and the PR itself is opened with the app token.
**Change:** `persist-credentials: false` on every target-repo checkout. Now the only credential git has is the one the action sets: the Claude app token. Not done: allowing `github-actions` in `allowed_bots`, or turning off "approve and run". Both would hide the problem and widen access.
**Result:** Confirmed on language-tutor#24: the fixer's push ran as `claude[bot]`; CI and the reviewer started without an approval step.

### 2026-12-13: Review results disappeared behind a placeholder comment
**What happened:** After switching the reviewer to one "sticky" comment, re-reviews showed only "I'll analyze this and get back to you." The run log had the real verdict (✅, 0 findings). The PR didn't show it.
**Why:** With `track_progress` and `use_sticky_comment`, the action reset its comment to a placeholder at the start of each run and did not write the final reply back. The reviewer had been told to rely on that comment.
**Change:** Turned off progress tracking for the reviewer. The agent posts exactly one summary comment per review with `gh pr comment`. (Not `--edit-last`: it edits the bot's last comment, which could be the fixer's.)
**Result:** One comment per review, always with the real verdict. Lesson: check what a human sees on the PR, not only the run log and the check color.

### 2026-12-13: Agent commits looked like github-actions[bot] and needed approval
**What happened:** The fixer pushed a commit to language-tutor#3. The CI and reviewer runs for it stopped with `action_required`.
**Why:** claude-code-action's default `bot_id` is `41898282`. Its code calls that "Claude's bot ID", but it belongs to `github-actions[bot]`. So commits were attributed to `github-actions[bot]`, and our "require approval for outside contributors" setting held the runs.
**Change:** Set `bot_id: "209825114"` (the real `claude[bot]` account) and `bot_name: "claude[bot]"` in the builder and fixer.
**Result:** Only half fixed. The commit *author* became `claude[bot]`, but the *push* still used the wrong token. See the 2026-12-14 entry.

### 2026-12-12: The reviewer refused to review the builder's PR
**What happened:** The builder opened language-tutor#3. The reviewer failed with "Workflow initiated by non-human actor: claude (type: Bot)".
**Why:** claude-code-action ignores events from bots unless they are listed in `allowed_bots`. The builder's PRs are opened by the Claude app, which is a bot.
**Change:** Set `allowed_bots: "claude,claude[bot]"` on the reviewer only. Not `*`.
**Result:** Agent PRs get an agent review. The new "agent did not run" guard caught this as a red run on the first try.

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
