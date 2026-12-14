#!/usr/bin/env bash
# Tests for scripts/gate.sh. A fake `gh` serves a PR, its files and checks,
# and records calls, so nothing touches GitHub.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="$here/gate.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
D="$tmp/data"

pass=0
fail=0
check() {
  if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; cat "$tmp/report" 2>/dev/null | sed 's/^/    /'; fi
}

mkdir -p "$tmp/bin" "$D"
cat >"$tmp/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "gh $*" >>"$FAKE_DIR/log"
prev=""
for a in "$@"; do [[ "$prev" == "--body-file" ]] && cat "$a" >>"$FAKE_DIR/log"; prev="$a"; done
case "$1 $2" in
  "api repos/o/r/pulls/7") cat "$FAKE_DIR/pr.json" ;;
  "api repos/o/r/pulls/7/files") cat "$FAKE_DIR/files.json" ;;
  "pr checks") cat "$FAKE_DIR/checks.json" ;;
  "pr list") cat "$FAKE_DIR/prs.json" ;;
  "issue view") cat "$FAKE_DIR/issue.json" ;;
  *) : ;;
esac
FAKE
chmod +x "$tmp/bin/gh"

PASS='{"verdict":"pass","blocking_findings":0,"sensitive":false,"reason":"All good."}'
FIX='{"verdict":"fix","blocking_findings":1,"sensitive":false,"reason":"Missing test."}'

# setup [jq edits to the default PR]
setup() {
  : >"$D/log"
  jq -n '{state: "open", draft: false, user: {login: "claude[bot]"}, head: {sha: "abc"},
          body: "Closes #15\n\nWhat changed", labels: [{name: "agent-pr"}]}' | jq "${1:-.}" >"$D/pr.json"
  printf '%s\n' '[{"filename": "core/x.py", "additions": 40, "deletions": 2},
         {"filename": "pyproject.toml", "additions": 1, "deletions": 0, "patch": "@@ -1 +1,2 @@\n deps = [\n+  \"spacy>=3.8\","}]' >"$D/files.json"
  echo '[{"name": "python", "bucket": "pass"}, {"name": "web", "bucket": "pass"}]' >"$D/checks.json"
}
decide() {  # decide <verdict> [max_rounds] [automerge]
  PATH="$tmp/bin:$PATH" FAKE_DIR="$D" GH_REPO=o/r OWNER=dawid GATE_OUTPUT="$tmp/action" AUTOMERGE="${3-true}" \
    CHECK_TIMEOUT=0 CHECK_INTERVAL=0 bash "$script" decide 7 abc "$1" "${2:-2}" 600 >"$tmp/report" 2>&1 || echo "exit $?" >>"$tmp/report"
}
action() { cat "$tmp/action" 2>/dev/null || echo missing; }
logged() { grep -qF -- "$1" "$D/log"; }

setup; decide "$PASS"
check "pass + green merges" "[ \$(action) = merged ]"
check "approves before merging" "logged 'pr review 7 --approve' && logged 'pr merge 7 --squash --delete-branch --match-head-commit abc'"
check "lists dependency changes in the merge comment" "logged 'spacy>=3.8'"
check "closes the issue after merging" "logged 'issue close 15 --reason completed'"

setup; decide "$PASS" 2 false
check "auto-merge off holds" "[ \$(action) = hold ] && logged 'pr edit 7 --add-label agent:ready' && ! logged 'pr merge'"

setup '.user.login = "dawidprkk"'; decide "$PASS"
check "human PR is left alone" "[ \$(action) = none ] && ! logged 'pr merge'"

setup '.head.sha = "newer"'; decide "$PASS"
check "stale commit is left alone" "[ \$(action) = none ]"

setup '.labels += [{name: "needs-decision"}]'; decide "$PASS"
check "escalated PR is left alone" "[ \$(action) = none ]"

setup; decide "$FIX"
check "fix verdict starts round 1" "[ \$(action) = fix ] && logged 'pr edit 7 --add-label fix-round-1'"

setup '.labels += [{name: "fix-round-1"}, {name: "fix-round-2"}]'; decide "$FIX"
check "fix after 2 rounds escalates" "[ \$(action) = escalated ]"
check "escalation @mentions the owner" "logged '@dawid **Decision needed:**'"
check "escalation labels PR and issue" "logged 'pr edit 7 --add-label needs-decision' && logged 'issue edit 15 --add-label needs-decision'"

setup; decide '{"verdict":"escalate","blocking_findings":0,"sensitive":false,"reason":"Spec conflict."}'
check "escalate verdict escalates" "[ \$(action) = escalated ]"

setup; decide '{"verdict":"pass","blocking_findings":0,"sensitive":true,"reason":"Adds JWT checks."}'
check "sensitive pass escalates" "[ \$(action) = escalated ] && ! logged 'pr merge'"

setup; decide ""
check "missing verdict escalates" "[ \$(action) = escalated ]"
setup; decide '{"verdict":"maybe"}'
check "unknown verdict escalates" "[ \$(action) = escalated ]"

setup '.draft = true'; decide "$PASS"
check "draft PR escalates" "[ \$(action) = escalated ]"

setup '.body = "No link here"'; decide "$PASS"
check "PR without Closes #N escalates" "[ \$(action) = escalated ] && ! logged 'issue edit'"

setup; echo '[{"name": "python", "bucket": "fail"}]' >"$D/checks.json"; decide "$PASS"
check "failing checks start a fix" "[ \$(action) = fix ]"
setup '.labels += [{name: "fix-round-1"}, {name: "fix-round-2"}]'; echo '[{"name": "python", "bucket": "fail"}]' >"$D/checks.json"; decide "$PASS"
check "failing checks after 2 rounds escalate" "[ \$(action) = escalated ]"

setup; echo '[{"name": "python", "bucket": "pending"}]' >"$D/checks.json"; decide "$PASS"
check "checks that never finish escalate" "[ \$(action) = escalated ]"

setup; echo '[{"filename": ".github/workflows/ci.yml", "additions": 3, "deletions": 0}]' >"$D/files.json"; decide "$PASS"
check "protected file escalates" "[ \$(action) = escalated ]"
setup; echo '[{"filename": "CLAUDE.md", "additions": 1, "deletions": 1}]' >"$D/files.json"; decide "$PASS"
check "CLAUDE.md escalates" "[ \$(action) = escalated ]"

setup; echo '[{"filename": "core/big.py", "additions": 700, "deletions": 0}]' >"$D/files.json"; decide "$PASS"
check "too big escalates" "[ \$(action) = escalated ]"
setup; echo '[{"filename": "core/x.py", "additions": 50, "deletions": 0}, {"filename": "web/package-lock.json", "additions": 3000, "deletions": 900}]' >"$D/files.json"; decide "$PASS"
check "lockfiles don't count toward size" "[ \$(action) = merged ]"

# check-build
cb() { PATH="$tmp/bin:$PATH" FAKE_DIR="$D" GH_REPO=o/r OWNER=dawid bash "$script" check-build "$1" >"$tmp/report" 2>&1; }
: >"$D/log"; echo '[{"number": 30, "body": "Closes #15", "headRefName": "agent/issue-15-x"}]' >"$D/prs.json"; cb 15
check "build with a PR is fine" "! logged 'needs-decision'"
: >"$D/log"; echo '[{"number": 30, "body": "Closes #150", "headRefName": "agent/issue-150-x"}]' >"$D/prs.json"; cb 15
check "build without a PR escalates the issue" "logged 'issue edit 15 --add-label needs-decision' && logged 'issue comment 15'"
cat >"$tmp/exec.json" <<'JSON'
[{"type": "system"}, {"type": "result", "result": "I can't finish: every write was denied.", "permission_denials": [{"tool_name": "Write"}, {"tool_name": "Edit"}]}]
JSON
: >"$D/log"; EXEC_FILE="$tmp/exec.json" cb 15
check "escalation quotes the builder's last message" "logged '> I can'\''t finish: every write was denied.'"
check "escalation points at blocked tools" "logged 'blocked 2 times by its tool permissions'"

check "escalation explains /retry" "logged 'comment \`/retry\`'"

# retry
retry() { PATH="$tmp/bin:$PATH" FAKE_DIR="$D" GH_REPO=o/r GATE_OUTPUT="$tmp/action" bash "$script" retry 16 >"$tmp/report" 2>&1; }
echo '{"state": "OPEN", "labels": [{"name": "agent:build"}, {"name": "needs-decision"}]}' >"$D/issue.json"
: >"$D/log"; retry
check "retry puts the issue back in the queue" "[ \$(action) = retry ] && logged 'issue edit 16 --remove-label needs-decision --remove-label agent:build --add-label agent:queued'"
echo '{"state": "OPEN", "labels": [{"name": "agent:build"}]}' >"$D/issue.json"
: >"$D/log"; retry
check "retry without needs-decision does nothing" "[ \$(action) = none ] && ! logged 'issue edit'"
echo '{"state": "CLOSED", "labels": [{"name": "needs-decision"}]}' >"$D/issue.json"
: >"$D/log"; retry
check "retry on a closed issue does nothing" "[ \$(action) = none ]"

echo "gate tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
