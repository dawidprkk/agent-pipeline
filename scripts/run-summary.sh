#!/usr/bin/env bash
# Print a Markdown summary of one agent run.
# Usage: run-summary.sh <execution-file> <stage>
#
# The execution file is what claude-code-action writes: the Claude Code
# message stream as a JSON array (or JSON lines). The last "result" message
# holds cost, turns, time and permission denials.
#
# Permission denials matter: a run can "succeed" while it was blocked from
# doing its job. We print them so silent failures are visible.
set -euo pipefail

file="${1:?usage: run-summary.sh <execution-file> <stage>}"
stage="${2:-agent}"

if [[ ! -s "$file" ]]; then
  echo "### Agent run: ${stage}"
  echo "No execution file found."
  exit 0
fi

# Accept a JSON array or JSON lines; pick the last result message.
result="$(jq -s 'if length == 1 and (.[0] | type) == "array" then .[0] else . end
                 | map(select(type == "object" and .type == "result")) | last // {}' "$file")"

jq -r --arg stage "$stage" '
  def money: if . == null then "n/a" else "$" + ((. * 100 | round) / 100 | tostring) end;
  def secs:  if . == null then "n/a" else ((. / 1000 | round) | tostring) + "s" end;
  (.permission_denials // []) as $d |
  "### Agent run: \($stage)",
  "",
  "| Metric | Value |",
  "|---|---|",
  "| Result | \(if .is_error then "❌ error" else "✅ " + (.subtype // "unknown") end) |",
  "| Turns | \(.num_turns // "n/a") |",
  "| Time | \(.duration_ms | secs) |",
  "| API-price equivalent (not billed on a subscription) | \(.total_cost_usd | money) |",
  "| Permission denials | \($d | length) |",
  (if ($d | length) > 0 then
     "", "**Denied tool calls** (the agent wanted these but was blocked):", "",
     ($d[] | "- `\(.tool_name // "unknown")`")
   else empty end)
' <<<"$result"
