#!/usr/bin/env bash
# Backticks in single quotes in this file are Markdown, not shell.
# shellcheck disable=SC2016
# Gate: decides what happens to an agent PR after its review. No AI runs here.
#
#   gate.sh decide <pr> <head_sha> <verdict_json> <max_fix_rounds> <max_lines>
#       Writes one action to $GATE_OUTPUT:
#         none       not an agent PR, a newer commit exists, or already escalated
#         fix        start the fixer (adds a fix-round-N label)
#         merged     approved and merged; start the dispatcher
#         hold       ready, but auto-merge is off (label agent:ready)
#         escalated  needs the owner (label needs-decision, @mention)
#   gate.sh risks <files.json>
#       Print why the fixed rules would stop a PR (GitHub's "list PR files" JSON).
#   gate.sh security-related <files.json>
#       Print true if a merge of this PR gets a 🔒 in its commit title.
#   gate.sh check-build <issue>
#       After a build: if no open PR closes the issue, escalate the issue.
#   gate.sh retry <issue>
#       The owner answered an escalated issue with "/retry": put it back in
#       the queue. Writes "retry" or "none" to $GATE_OUTPUT.
#
# Environment: GH_REPO, GH_TOKEN, OWNER, GATE_OUTPUT (decide only).
# Optional: AUTOMERGE ("true" to merge), CHECK_TIMEOUT (seconds, default 900),
# CHECK_INTERVAL (default 15), PROTECTED (regex of paths only the owner approves),
# AUTH_FILES (regex of the files that decide who a user is).
set -euo pipefail

# shellcheck source=scripts/gh-retry.sh
source "$(dirname "${BASH_SOURCE[0]}")/gh-retry.sh"

AGENT_LOGIN='claude[bot]'
PROTECTED="${PROTECTED:-^(\.github/|CLAUDE\.md$)}"
AUTH_FILES="${AUTH_FILES:-(^|/)(auth|middleware|proxy)\.(py|ts|tsx|js)$}"
LOCKFILES='(^|/)(package-lock\.json|uv\.lock|yarn\.lock|pnpm-lock\.yaml|poetry\.lock|Cargo\.lock)$'

die() { echo "::error::$*" >&2; exit 1; }
say() { echo "$*"; }
finish() { echo "$1" >"$GATE_OUTPUT"; say "Action: $1"; exit 0; }

escalate() {  # escalate <reason>
  local reason="$1"
  gh pr edit "$PR" --add-label needs-decision >/dev/null
  [[ -n "${ISSUE:-}" ]] && gh issue edit "$ISSUE" --add-label needs-decision >/dev/null
  {
    echo "@$OWNER **Decision needed:** $reason"
    echo
    echo "The gate stopped here. Other lanes keep working; this lane waits for you."
    echo
    echo 'What you can do:'
    echo '- Merge the PR yourself if it is fine.'
    echo '- Comment `@claude <what to change>` to get a fix, then merge.'
    echo '- Close the PR and change the plan or the issue.'
  } >"$WORK/escalate.md"
  gh pr comment "$PR" --body-file "$WORK/escalate.md" >/dev/null
  say "Escalated: $reason"
  finish escalated
}

start_fix() {  # start_fix <reason>
  local next=$((ROUNDS + 1))
  gh label create "fix-round-$next" --color f9d0c4 --description "Automatic fix round $next" --force >/dev/null
  gh pr edit "$PR" --add-label "fix-round-$next" >/dev/null
  gh pr comment "$PR" --body "Gate: starting automatic fix round $next of $MAX_ROUNDS. Reason: $1" >/dev/null
  say "Fix round $next: $1"
  finish fix
}

# Fixed rules for changes that add new risk or cost. They back up the reviewer's
# `sensitive` flag, so a wrong or manipulated review can't wave these through.
# Reads GitHub's "list PR files" JSON. Prints one reason per line, or nothing.
risky_changes() {  # risky_changes <files.json>
  jq -r --arg auth "$AUTH_FILES" '
    def added: [(.patch // "") | split("\n")[] | select(startswith("+")) | .[1:]];
    .[] | .filename as $f
    | if ($f | test($auth)) then "`\($f)` decides who a user is" else empty end,
      (if ($f | test("(^|/)\\.env[^/]*$")) then
         if .patch == null then "`\($f)` has no readable diff"
         else (added[] | capture("^\\s*(export\\s+)?(?<v>[A-Z0-9_]*(KEY|SECRET|TOKEN|PASSWORD)[A-Z0-9_]*)\\s*=")
               | "new secret or API key `\(.v)` (a new service, maybe a new cost)") end
       else empty end),
      (if ($f | test("(^|/)migrations/.*\\.sql$")) then
         if .status != "added" then "existing migration `\($f)` was changed"
         elif .patch == null then "`\($f)` has no readable diff"
         else
           (added | map(sub("--.*$"; "")) | join(" ") | ascii_downcase | gsub("\\s+"; " ")) as $sql
           | (if ($sql | test("\\b(drop|truncate)\\b|\\bdelete from\\b|\\balter column\\b|\\brename\\b")) then "`\($f)` can remove or change existing data" else empty end),
             (if ($sql | test("\\b(disable|no force) row level security\\b|\\balter policy\\b|\\bsecurity definer\\b|\\bbypassrls\\b|\\balter default privileges\\b")) then "`\($f)` weakens or bypasses row-level security" else empty end),
             (if ($sql | test("\\b(grant|create policy)\\b[^;]*\\bto\\b[^;]*\\b(anon|public)\\b(?!\\.)")) then "`\($f)` gives access to visitors who are not logged in" else empty end),
             (if ([$sql | scan("\\bcreate policy\\b[^;]*")] | any(.[]; test("\\bto (authenticated|service_role)\\b") | not)) then "`\($f)` has a policy without a role, so it applies to everyone" else empty end),
             (if ([$sql | scan("\\bcreate (?:unlogged )?table\\b")] | length) > ([$sql | scan("\\benable row level security\\b")] | length) then "`\($f)` creates a table without row-level security" else empty end)
         end
       else empty end)
  ' "$1" | sort -u
}

# Does the diff look security-related? Only used to mark the merge with a lock,
# so it doesn't depend on the reviewer remembering its flag. Prints true or false.
security_related() {  # security_related <files.json>
  jq -r '
    any(.[];
      (.filename | test("(^|/)migrations/.*\\.sql$|(^|/)\\.env[^/]*$|(^|/)(auth|login|session|middleware|proxy)[^/]*(/|\\.(py|ts|tsx|js)$)"))
      or ((.filename | test("\\.(py|ts|tsx|js|sql)$")) and
          ((.patch // "") | split("\n") | any(.[];
            test("^[+-]") and test("current_user|access_?token|bearer|api_?key|secret|password|auth\\.uid|row level security|user_id"; "i")))))
  ' "$1"
}

wait_for_checks() {  # prints: pass | fail | timeout
  local waited=0 json
  while :; do
    json=$(gh pr checks "$PR" --required --json name,bucket 2>/dev/null || true)
    [[ -z "$json" ]] && json='[]'
    if jq -e 'any(.[]; .bucket == "fail" or .bucket == "cancel")' <<<"$json" >/dev/null; then
      echo fail; return
    fi
    if ! jq -e 'any(.[]; .bucket == "pending")' <<<"$json" >/dev/null; then
      echo pass; return
    fi
    if ((waited >= ${CHECK_TIMEOUT:-900})); then
      echo timeout; return
    fi
    sleep "${CHECK_INTERVAL:-15}"
    waited=$((waited + ${CHECK_INTERVAL:-15}))
  done
}

# Two lanes can merge in the same second. GitHub then refuses one of them with
# "Base branch was modified", so try again. --match-head-commit still makes sure
# that only the reviewed commit is merged.
merge_pr() {  # merge_pr <head_sha> <subject>
  local try err
  for try in 1 2 3 4 5; do
    if err=$(gh pr merge "$PR" --squash --subject "$2" --delete-branch --match-head-commit "$1" 2>&1 >/dev/null); then
      return 0
    fi
    # GitHub can answer with an error after it did the merge.
    if [[ "$(gh pr view "$PR" --json state --jq .state || true)" == "MERGED" ]]; then return 0; fi
    say "Merge attempt $try failed: $err"
    [[ "$err" == *"Base branch was modified"* ]] || break
    sleep "${MERGE_RETRY_INTERVAL:-5}"
  done
  escalate "everything passed, but GitHub refused the merge: $err"
}

cmd_decide() {
  PR="$1"
  local head_sha="$2" verdict_json="$3"
  MAX_ROUNDS="$4"
  local max_lines="$5"
  : "${GH_REPO:?}" "${OWNER:?}" "${GATE_OUTPUT:?}"
  WORK=$(mktemp -d)
  ISSUE=""

  gh api "repos/$GH_REPO/pulls/$PR" >"$WORK/pr.json"
  if [[ "$(jq -r .state "$WORK/pr.json")" != "open" ]]; then say "PR is not open."; finish none; fi
  if [[ "$(jq -r .user.login "$WORK/pr.json")" != "$AGENT_LOGIN" ]]; then
    say "Not an agent PR. A human decides."; finish none
  fi
  if [[ "$(jq -r .head.sha "$WORK/pr.json")" != "$head_sha" ]]; then
    say "A newer commit exists. Its own review decides."; finish none
  fi
  if jq -e '[.labels[].name] | index("needs-decision")' "$WORK/pr.json" >/dev/null; then
    say "Already waiting for the owner."; finish none
  fi
  ROUNDS=$(jq '[.labels[].name | select(test("^fix-round-[0-9]+$"))] | length' "$WORK/pr.json")
  ISSUE=$(jq -r '.body // ""' "$WORK/pr.json" |
    grep -oiE '(close[sd]?|fix(e[sd])?|resolve[sd]?) #[0-9]+' | head -n1 | grep -oE '[0-9]+' || true)

  if [[ -z "$ISSUE" ]]; then escalate "the PR does not link an issue with \`Closes #N\`."; fi
  if [[ "$(jq -r .draft "$WORK/pr.json")" == "true" ]]; then
    escalate "the builder opened a draft PR, which means it got stuck. See the PR body."
  fi

  local verdict reason sensitive touches_security
  [[ -z "$verdict_json" ]] && verdict_json='{}'
  verdict=$(jq -r '.verdict // empty' <<<"$verdict_json" 2>/dev/null || true)
  reason=$(jq -r '.reason // ""' <<<"$verdict_json" 2>/dev/null || true)
  sensitive=$(jq -r '.sensitive // false' <<<"$verdict_json" 2>/dev/null || true)
  touches_security=$(jq -r '.touches_security // false' <<<"$verdict_json" 2>/dev/null || true)
  case "$verdict" in
    escalate) escalate "the reviewer asks for a human: $reason" ;;
    fix)
      if ((ROUNDS >= MAX_ROUNDS)); then
        escalate "the review still finds blocking problems after $MAX_ROUNDS fix rounds: $reason"
      fi
      start_fix "$reason"
      ;;
    pass) ;;
    *) escalate "the reviewer gave no valid verdict." ;;
  esac
  if [[ "$sensitive" == "true" ]]; then
    escalate "this change adds a new security risk or cost, so you merge it yourself. Review: $reason"
  fi

  case "$(wait_for_checks)" in
    fail)
      if ((ROUNDS >= MAX_ROUNDS)); then
        escalate "required checks still fail after $MAX_ROUNDS fix rounds."
      fi
      start_fix "required checks fail."
      ;;
    timeout) escalate "required checks did not finish in time." ;;
  esac

  gh api "repos/$GH_REPO/pulls/$PR/files" --paginate >"$WORK/files.json"
  local protected risks lines deps
  protected=$(jq -r --arg re "$PROTECTED" '[.[].filename | select(test($re))] | join(", ")' "$WORK/files.json")
  if [[ -n "$protected" ]]; then
    escalate "it changes files only you may approve: $protected."
  fi
  # Not inside `[[ ]]` or `if`: a jq error must stop the gate, not skip the rules.
  risks=$(risky_changes "$WORK/files.json")
  if [[ -n "$risks" ]]; then
    escalate "fixed rules say you should look first: $(paste -sd ';' - <<<"$risks" | sed 's/;/; /g'). Review: $reason"
  fi
  lines=$(jq --arg lock "$LOCKFILES" '[.[] | select(.filename | test($lock) | not) | .additions + .deletions] | add // 0' "$WORK/files.json")
  if ((lines > max_lines)); then
    escalate "it is too big to merge unread: $lines changed lines (limit $max_lines, lockfiles not counted)."
  fi
  deps=$(jq -r '.[] | select(.filename | test("(^|/)(package\\.json|pyproject\\.toml)$"))
    | .filename as $f | (.patch // "") | split("\n")[]
    | select(startswith("+") and (startswith("+++") | not)) | "- `\($f)`: `\(.[1:] | gsub("^\\s+"; ""))`"' "$WORK/files.json")

  local subject
  [[ "$(security_related "$WORK/files.json")" == "false" ]] || touches_security=true
  subject="$(jq -r .title "$WORK/pr.json") (#$PR)"
  if [[ "$touches_security" == "true" ]]; then subject="$subject 🔒"; fi

  if [[ "${AUTOMERGE:-}" != "true" ]]; then
    gh pr edit "$PR" --add-label agent:ready >/dev/null
    gh pr comment "$PR" --body "Gate: ready to merge (review pass, checks green, $lines lines). Auto-merge is off, so you merge it. Turn it on with the repo variable \`AGENT_AUTOMERGE=true\`." >/dev/null
    finish hold
  fi

  gh pr review "$PR" --approve --body "Gate: review pass, required checks green, $lines changed lines, no protected files." >/dev/null
  merge_pr "$head_sha" "$subject"
  # GitHub closes the issue from "Closes #N" too, but maybe not before the
  # dispatcher looks. Close it now so its lane counts as free.
  gh issue close "$ISSUE" --reason completed >/dev/null || true
  {
    echo "Gate: merged automatically. Review: $reason"
    if [[ "$touches_security" == "true" ]]; then
      echo
      echo "🔒 **Security-related, merged without you:** it follows an existing, tested pattern and no fixed rule matched."
    fi
    if [[ -n "$deps" ]]; then
      echo
      echo "**Dependency file changes to check later:**"
      echo "$deps"
    fi
  } >"$WORK/merged.md"
  gh pr comment "$PR" --body-file "$WORK/merged.md" >/dev/null
  finish merged
}

cmd_check_build() {
  local issue="$1"
  : "${GH_REPO:?}" "${OWNER:?}"
  local prs
  prs=$(gh pr list --state open --limit 100 --json number,body,headRefName)
  if jq -e --arg n "$issue" 'any(.[]; (.body // "" | test("(?i)(close[sd]?|fix(e[sd])?|resolve[sd]?) #" + $n + "\\b")) or (.headRefName | test("issue-" + $n + "([^0-9]|$)")))' <<<"$prs" >/dev/null; then
    say "Issue #$issue has an open PR."
    return 0
  fi
  local work result denials line
  work=$(mktemp -d)
  result=""
  denials=0
  if [[ -n "${EXEC_FILE:-}" && -s "$EXEC_FILE" ]]; then
    result=$(jq -r '[.[] | select(.type == "result")] | last | .result // ""' "$EXEC_FILE" 2>/dev/null | head -c 2500 || true)
    denials=$(jq -r '[.[] | select(.type == "result")] | last | (.permission_denials // []) | length' "$EXEC_FILE" 2>/dev/null || echo 0)
  fi
  {
    echo "@$OWNER **Decision needed:** the builder finished without opening a PR. This lane waits for you."
    echo
    if ((denials > 0)); then
      echo "⚠️ The builder was blocked $denials times by its tool permissions. That is usually a **pipeline problem**, not a problem with this issue: check the run log, fix the pipeline, then retry."
      echo
    fi
    if [[ -n "$result" ]]; then
      echo "**The builder's last message:**"
      echo
      while IFS= read -r line; do echo "> $line"; done <<<"$result"
      echo
    fi
    echo '**To continue:** comment `/retry`. If the builder asked something, write your answer below `/retry` in the same comment: the builder reads it. To drop the task, close the issue.'
  } >"$work/comment.md"
  gh issue edit "$issue" --add-label needs-decision >/dev/null
  gh issue comment "$issue" --body-file "$work/comment.md" >/dev/null
  say "Escalated issue #$issue: no PR."
}

cmd_retry() {
  local issue="$1"
  : "${GH_REPO:?}" "${GATE_OUTPUT:?}"
  local info
  info=$(gh issue view "$issue" --json state,labels)
  if [[ "$(jq -r .state <<<"$info")" != "OPEN" ]] ||
    ! jq -e '[.labels[].name] | index("needs-decision")' <<<"$info" >/dev/null; then
    say "Issue #$issue is not waiting for a decision. Nothing to retry."
    echo none >"$GATE_OUTPUT"
    return 0
  fi
  gh issue edit "$issue" --remove-label needs-decision --remove-label agent:build --add-label agent:queued >/dev/null
  gh issue comment "$issue" --body "Back in the queue. The dispatcher starts it when its lane is free." >/dev/null
  say "Issue #$issue is back in the queue."
  echo retry >"$GATE_OUTPUT"
}

case "${1:-}" in
  security-related) security_related "${2:?files.json}" ;;
  risks) risky_changes "${2:?files.json}" ;;
  decide) cmd_decide "${2:?pr}" "${3:?head sha}" "${4-}" "${5:?max fix rounds}" "${6:?max lines}" ;;
  check-build) cmd_check_build "${2:?issue}" ;;
  retry) cmd_retry "${2:?issue}" ;;
  *) die "usage: gate.sh decide|risks|security-related|check-build|retry ..." ;;
esac
