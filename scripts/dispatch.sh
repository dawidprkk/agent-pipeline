#!/usr/bin/env bash
# Backticks in single quotes in this file are Markdown, not shell.
# shellcheck disable=SC2016
# Dispatcher: pick the next queued issues to build. No AI runs here.
#
#   dispatch.sh pick <max_parallel>
#
# Reads open issues labelled agent:queued (build order = issue number) and
# agent:build (in progress). Starts an issue only when:
#   - all its "blocked by" issues are closed,
#   - no other issue in its lane is in progress (lane = a "lane:<name>"
#     label; issues without one share the lane "default"),
#   - fewer than <max_parallel> issues are in progress.
# A started issue moves from agent:queued to agent:build.
#
# Prints a Markdown report on stdout. Writes the started issue numbers as a
# JSON list to $DISPATCH_OUTPUT (for the build matrix). If DISPATCH_EMPTY is
# set, writes "true" there when nothing is queued or running any more.
# Needs GH_REPO (owner/repo) and GH_TOKEN.
set -euo pipefail

# shellcheck source=scripts/gh-retry.sh
source "$(dirname "${BASH_SOURCE[0]}")/gh-retry.sh"

die() { echo "::error::$*" >&2; exit 1; }

lane_of() {
  # $1: the issue's JSON. Prints its lane.
  jq -r '[.labels[].name | select(startswith("lane:")) | ltrimstr("lane:")][0] // "default"' <<<"$1"
}

cmd_pick() {
  local max="$1"
  : "${GH_REPO:?GH_REPO must be set}"
  : "${DISPATCH_OUTPUT:?DISPATCH_OUTPUT must be set}"
  [[ "$max" =~ ^[1-9][0-9]*$ ]] || die "max_parallel must be a positive number"

  local running queued
  running=$(gh issue list --state open --label agent:build --limit 100 --json number,title,labels)
  queued=$(gh issue list --state open --label agent:queued --limit 100 --json number,title,labels |
    jq 'sort_by(.number)')

  local busy=" " count=0 issue lane
  while IFS= read -r issue; do
    [[ -z "$issue" ]] && continue
    lane=$(lane_of "$issue")
    busy+="$lane "
    count=$((count + 1))
  done < <(jq -c '.[]' <<<"$running")

  echo "### Dispatcher"
  echo
  echo "In progress: $count of $max."
  jq -r '.[] | "- #\(.number) \(.title)"' <<<"$running"
  echo

  local started=() num blockers open_blockers
  while IFS= read -r issue; do
    [[ -z "$issue" ]] && continue
    num=$(jq -r .number <<<"$issue")
    lane=$(lane_of "$issue")
    if ((count >= max)); then
      echo "- #$num waits: $max builds already running."
      continue
    fi
    if [[ "$busy" == *" $lane "* ]]; then
      echo "- #$num waits: lane \`$lane\` is busy."
      continue
    fi
    blockers=$(gh api "repos/$GH_REPO/issues/$num/dependencies/blocked_by")
    open_blockers=$(jq -r '[.[] | select(.state == "open") | "#\(.number)"] | join(", ")' <<<"$blockers")
    if [[ -n "$open_blockers" ]]; then
      echo "- #$num waits: blocked by $open_blockers."
      continue
    fi
    gh issue edit "$num" --remove-label agent:queued --add-label agent:build >/dev/null
    gh issue comment "$num" --body "The dispatcher started the builder for this issue (lane \`$lane\`)." >/dev/null
    echo "- #$num **started** (lane \`$lane\`)."
    started+=("$num")
    busy+="$lane "
    count=$((count + 1))
  done < <(jq -c '.[]' <<<"$queued")

  local empty=false
  if ! jq -e 'length > 0' <<<"$queued" >/dev/null; then
    if ((count == 0)); then
      empty=true
      echo "The queue is empty and nothing is running: the roadmap is done."
    else
      echo "The queue is empty."
    fi
  fi
  [[ -n "${DISPATCH_EMPTY:-}" ]] && echo "$empty" >"$DISPATCH_EMPTY"
  printf '%s\n' ${started[@]+"${started[@]}"} | jq -cs 'map(select(. != null))' >"$DISPATCH_OUTPUT"
}

case "${1:-}" in
  pick) cmd_pick "${2:?max_parallel}" ;;
  *) die "usage: dispatch.sh pick <max_parallel>" ;;
esac
