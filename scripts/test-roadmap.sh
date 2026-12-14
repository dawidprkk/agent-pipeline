#!/usr/bin/env bash
# Tests for scripts/roadmap.sh. A fake `gh` records calls, so nothing touches GitHub.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="$here/roadmap.sh"
plan="$here/../evals/fixtures/roadmap-plan.json"
summary="$here/../evals/fixtures/roadmap-summary.md"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
check() {
  if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi
}

# --- validate ---
check "valid plan passes" "bash '$script' validate '$plan' 15 2>/dev/null"
check "too many tasks fails" "! bash '$script' validate '$plan' 2 2>/dev/null"

bad() { echo "$1" >"$tmp/bad.json"; ! bash "$script" validate "$tmp/bad.json" 15 2>/dev/null; }
check "not JSON fails" "bad 'not json'"
check "no tasks list fails" "bad '{}'"
check "empty list fails" "bad '{\"tasks\": []}'"
check "bad key fails" "bad '{\"tasks\": [{\"key\": \"Bad Key\", \"title\": \"t\", \"body\": \"b\"}]}'"
check "missing title fails" "bad '{\"tasks\": [{\"key\": \"a\", \"body\": \"b\"}]}'"
check "duplicate keys fail" "bad '{\"tasks\": [{\"key\": \"a\", \"title\": \"t\", \"body\": \"b\"}, {\"key\": \"a\", \"title\": \"t\", \"body\": \"b\"}]}'"
check "forward dependency fails" "bad '{\"tasks\": [{\"key\": \"a\", \"title\": \"t\", \"body\": \"b\", \"depends_on\": [\"b\"]}, {\"key\": \"b\", \"title\": \"t\", \"body\": \"b\"}]}'"
check "self dependency fails" "bad '{\"tasks\": [{\"key\": \"a\", \"title\": \"t\", \"body\": \"b\", \"depends_on\": [\"a\"]}]}'"
check "task that is not an object fails" "bad '{\"tasks\": [\"a\"]}'"
check "bad lane fails" "bad '{\"tasks\": [{\"key\": \"a\", \"title\": \"t\", \"body\": \"b\", \"lane\": \"Py thon\"}]}'"

# --- render + extract round trip ---
bash "$script" render "$plan" "$summary" >"$tmp/body.md"
check "render has the approve steps" "grep -q 'plan:approved' '$tmp/body.md'"
check "render escapes | in table titles" "grep -qF 'Track exposures \\| per lemma' '$tmp/body.md'"
bash "$script" extract "$tmp/body.md" >"$tmp/extracted.json"
check "extract returns the same plan" "diff <(jq -S . '$plan') <(jq -S . '$tmp/extracted.json') >/dev/null"
printf 'no plan here\n' >"$tmp/empty.md"
check "extract fails without a plan" "! bash '$script' extract '$tmp/empty.md' 2>/dev/null"

# --- propose with an empty plan opens no issue ---
echo '{"tasks": []}' >"$tmp/empty-plan.json"
check "empty plan opens no proposal" "GH_REPO=o/r PATH='/nonexistent:$PATH' bash '$script' propose '$tmp/empty-plan.json' '$summary' 10 | grep -q 'nothing left to build'"

# --- apply, with a fake gh ---
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "gh $*" >>"$FAKE_GH_LOG"
case "$1 $2" in
  "issue view") cat "$FAKE_ISSUE_JSON" ;;
  "issue list") cat "$FAKE_EXISTING_JSON" ;;
  "issue create")
    n=$(($(cat "$FAKE_COUNTER") + 1)); echo "$n" >"$FAKE_COUNTER"
    echo "https://github.com/o/r/issues/$n" ;;
  "api repos/o/r/issues/"*) echo "{\"id\": $((${2##*/} + 9000))}" ;;
  *) : ;;
esac
FAKE
chmod +x "$tmp/bin/gh"

run_apply() {
  : >"$tmp/log"
  PATH="$tmp/bin:$PATH" GH_REPO=o/r FAKE_GH_LOG="$tmp/log" FAKE_ISSUE_JSON="$tmp/issue.json" \
    FAKE_EXISTING_JSON="$tmp/existing.json" FAKE_COUNTER="$tmp/counter" \
    bash "$script" apply 50 15 >"$tmp/out" 2>&1
}

# --- propose with SKIP_IF_OPEN (automatic runs) ---
run_propose() {
  : >"$tmp/log"
  PATH="$tmp/bin:$PATH" GH_REPO=o/r FAKE_GH_LOG="$tmp/log" FAKE_EXISTING_JSON="$tmp/open.json" \
    FAKE_COUNTER="$tmp/counter" SKIP_IF_OPEN="$1" bash "$script" propose "$plan" "$summary" 15 >"$tmp/out" 2>&1
}
echo 0 >"$tmp/counter"
echo '[{"number": 37}]' >"$tmp/open.json"
check "automatic proposal is skipped when one is open" "run_propose true && ! grep -q '^gh issue create' '$tmp/log' && grep -q 'already open (#37)' '$tmp/out'"
check "manual proposal posts even when one is open" "run_propose false && grep -q '^gh issue create' '$tmp/log'"
echo '[]' >"$tmp/open.json"
check "automatic proposal posts when none is open" "run_propose true && grep -q '^gh issue create' '$tmp/log'"

jq -n --rawfile b "$tmp/body.md" '{body: $b, state: "OPEN", labels: [{name: "plan:proposal"}, {name: "plan:approved"}]}' >"$tmp/issue.json"
echo '[]' >"$tmp/existing.json"
echo 100 >"$tmp/counter"
check "apply succeeds" "run_apply"
check "apply creates 3 issues" "[ \$(grep -c '^gh issue create' '$tmp/log') -eq 3 ]"
check "issues are queued, with their lane" "grep -q 'issue create --title Add a lemmas table to the schema --label agent:queued --label lane:python' '$tmp/log'"
check "lane labels are created" "grep -q 'label create lane:web' '$tmp/log'"
check "links task 1 to existing #7" "grep -q 'issues/101/dependencies/blocked_by -F issue_id=9007' '$tmp/log'"
check "links task 3 to task 1 and 2" "grep -q 'issues/103/dependencies/blocked_by -F issue_id=9101' '$tmp/log' && grep -q 'issues/103/dependencies/blocked_by -F issue_id=9102' '$tmp/log'"
check "marks the proposal applied and closes it" "grep -q 'issue edit 50 --add-label plan:applied' '$tmp/log' && grep -q 'issue close 50' '$tmp/log'"

# Re-run after a crash: issue for task 1 already exists, so only 2 new ones.
printf '%s\n' '[{"number": 101, "body": "x\n<!-- roadmap:50:lemma-table -->"}]' >"$tmp/existing.json"
check "re-run succeeds" "run_apply"
check "re-run skips the existing issue" "[ \$(grep -c '^gh issue create' '$tmp/log') -eq 2 ]"

# Already applied: nothing happens.
jq '.labels += [{name: "plan:applied"}]' "$tmp/issue.json" >"$tmp/i2" && mv "$tmp/i2" "$tmp/issue.json"
check "applied proposal is a no-op" "run_apply && ! grep -q '^gh issue create' '$tmp/log'"

# Not a proposal: refuse.
jq '.labels = [{name: "plan:approved"}]' "$tmp/issue.json" >"$tmp/i2" && mv "$tmp/i2" "$tmp/issue.json"
check "issue without plan:proposal is refused" "! run_apply"

echo "roadmap tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
