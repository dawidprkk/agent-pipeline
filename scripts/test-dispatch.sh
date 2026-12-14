#!/usr/bin/env bash
# Tests for scripts/dispatch.sh. A fake `gh` serves fixed issue lists and
# records calls, so nothing touches GitHub.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script="$here/dispatch.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass=0
fail=0
check() {
  if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi
}

mkdir -p "$tmp/bin" "$tmp/data"
cat >"$tmp/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "gh $*" >>"$FAKE_DIR/log"
if [[ "$1 $2" == "issue list" ]]; then
  label=""
  while (($#)); do [[ "$1" == "--label" ]] && label="$2"; shift; done
  cat "$FAKE_DIR/list-$label.json"
elif [[ "$1" == "api" ]]; then
  n=$(sed -E 's#.*/issues/([0-9]+)/.*#\1#' <<<"$2")
  if [[ -f "$FAKE_DIR/deps-$n.json" ]]; then cat "$FAKE_DIR/deps-$n.json"; else echo '[]'; fi
fi
FAKE
chmod +x "$tmp/bin/gh"

# issue <number> [lane]
issue() { jq -n --argjson n "$1" --arg l "${2:-}" '{number: $n, title: "Task \($n)", labels: (if $l == "" then [] else [{name: "lane:\($l)"}] end)}'; }
setup() {  # setup "<running issues>" "<queued issues>"
  rm -f "$tmp/data"/*
  : >"$tmp/data/log"
  (eval "$1") | jq -s . >"$tmp/data/list-agent:build.json"
  (eval "$2") | jq -s . >"$tmp/data/list-agent:queued.json"
}
run() {  # run <max_parallel>
  PATH="$tmp/bin:$PATH" GH_REPO=o/r FAKE_DIR="$tmp/data" DISPATCH_OUTPUT="$tmp/started.json" DISPATCH_EMPTY="$tmp/empty" \
    bash "$script" pick "$1" >"$tmp/report.md" 2>&1
}
started() { jq -c . "$tmp/started.json"; }

# 1. Nothing running: one issue per lane starts, up to max_parallel.
setup ":" "issue 16 python; issue 15 python; issue 17 web; issue 19 web"
run 2
check "starts the first issue of each lane, in number order" "[ \"\$(started)\" = '[15,17]' ]"
check "moves started issues to agent:build" "grep -q 'issue edit 15 --remove-label agent:queued --add-label agent:build' '$tmp/data/log'"
check "comments on started issues" "grep -q 'issue comment 17' '$tmp/data/log'"
check "reports a busy lane" "grep -q '#16 waits: lane \`python\` is busy' '$tmp/report.md'"
check "reports the parallel limit" "grep -q '#19 waits: 2 builds already running' '$tmp/report.md'"

# 2. A lane already in progress is skipped.
setup "issue 15 python" "issue 16 python; issue 17 web"
run 2
check "skips the busy lane, starts the free one" "[ \"\$(started)\" = '[17]' ]"

# 3. max_parallel 1.
setup ":" "issue 15 python; issue 17 web"
run 1
check "max_parallel 1 starts one issue" "[ \"\$(started)\" = '[15]' ]"

# 4. Open blockers hold an issue; closed blockers don't.
setup ":" "issue 19 web"
echo '[{"number": 16, "state": "open"}, {"number": 17, "state": "closed"}]' >"$tmp/data/deps-19.json"
run 2
check "an open blocker holds the issue" "[ \"\$(started)\" = '[]' ] && grep -q '#19 waits: blocked by #16' '$tmp/report.md'"
check "a held issue is not relabelled" "! grep -q 'issue edit' '$tmp/data/log'"
echo '[{"number": 16, "state": "closed"}, {"number": 17, "state": "closed"}]' >"$tmp/data/deps-19.json"
run 2
check "closed blockers let it start" "[ \"\$(started)\" = '[19]' ]"

# 5. A blocked issue does not hold its lane for the next one.
setup ":" "issue 19 web; issue 20 web"
echo '[{"number": 16, "state": "open"}]' >"$tmp/data/deps-19.json"
run 2
check "the next issue in the lane can start" "[ \"\$(started)\" = '[20]' ]"

# 6. Issues without a lane share one lane.
setup ":" "issue 30; issue 31"
run 2
check "issues without a lane run one at a time" "[ \"\$(started)\" = '[30]' ]"

# 7. Empty queue.
setup ":" ":"
run 2
check "empty queue starts nothing" "[ \"\$(started)\" = '[]' ] && grep -q 'The queue is empty' '$tmp/report.md'"
check "empty queue with nothing running is done" "[ \"\$(cat '$tmp/empty')\" = true ]"
setup "issue 15 python" ":"
run 2
check "empty queue with a running build is not done" "[ \"\$(cat '$tmp/empty')\" = false ]"

# 8. Bad input.
setup ":" ":"
check "max_parallel 0 is refused" "! run 0"

echo "dispatch tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
