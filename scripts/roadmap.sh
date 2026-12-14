#!/usr/bin/env bash
# Backticks in single quotes in this file are Markdown, not shell.
# shellcheck disable=SC2016
# Deterministic half of the roadmap planner. No AI runs here.
#
#   roadmap.sh validate <plan.json> <max_tasks>
#       Check the plan the AI wrote. Prints every problem it finds.
#   roadmap.sh render <plan.json> <summary.md>
#       Print the body of the proposal issue.
#   roadmap.sh extract <issue-body.md>
#       Print the plan JSON stored in a proposal issue body.
#   roadmap.sh propose <plan.json> <summary.md> <max_tasks>
#       With SKIP_IF_OPEN=true, posts nothing if a proposal is already open.
#       Validate, then open the proposal issue (label plan:proposal).
#   roadmap.sh apply <proposal-issue-number> <max_tasks>
#       Read the approved (maybe hand-edited) plan from the proposal issue,
#       create one issue per task in order, and link "blocked by" dependencies.
#       Safe to re-run: tasks that already have an issue are not created again.
#
# propose and apply need GH_REPO (owner/repo) and GH_TOKEN in the environment.
set -euo pipefail
JSON_MARKER='<!-- roadmap-json -->'

die() { echo "::error::$*" >&2; exit 1; }

cmd_validate() {
  local file="$1" max="$2"
  jq -e . "$file" >/dev/null 2>&1 || die "$file is not valid JSON"
  local errors
  errors=$(jq -r --argjson max "$max" '
    def task_errors($t; $i):
      $t[$i] as $x
      | if ($x | type) != "object" then "task \($i + 1): must be an object"
        else
        (if ($x.key | type) == "string" and ($x.key | test("^[a-z0-9][a-z0-9-]{0,39}$")) then empty
         else "task \($i + 1): key must be 1-40 chars of a-z, 0-9 and -" end),
        (if ($x.title | type) == "string" and ($x.title | length) > 0 and ($x.title | length) <= 120 then empty
         else "task \($i + 1): title must be 1-120 characters" end),
        (if ($x.body | type) == "string" and ($x.body | length) > 0 and ($x.body | length) <= 8000 then empty
         else "task \($i + 1): body must be 1-8000 characters" end),
        (if $x.lane == null or (($x.lane | type) == "string" and ($x.lane | test("^[a-z0-9][a-z0-9-]{0,19}$"))) then empty
         else "task \($i + 1): lane must be 1-20 chars of a-z, 0-9 and -" end),
        (if (($x.depends_on // []) | type) != "array" then "task \($i + 1): depends_on must be a list"
         else ($x.depends_on // [])[] as $d
           | if ($d | type) == "number" then
               (if $d >= 1 and ($d | floor) == $d then empty else "task \($i + 1): bad issue number \($d)" end)
             elif any($t[0:$i][]; .key == $d) then empty
             else "task \($i + 1): depends_on \"\($d)\" is not the key of an earlier task" end
         end)
        end;
    if type != "object" or (.tasks | type) != "array" then "the plan must be an object with a \"tasks\" list"
    else
      .tasks as $t
      | (if ($t | length) < 1 then "the plan has no tasks"
         elif ($t | length) > $max then "too many tasks: \($t | length) (max \($max))"
         else empty end),
        (range(0; $t | length) as $i | task_errors($t; $i)),
        ([$t[] | .key? ] | if (unique | length) != length then "task keys must be unique" else empty end)
    end
  ' "$file")
  if [[ -n "$errors" ]]; then
    while IFS= read -r line; do echo "::error::plan: $line" >&2; done <<<"$errors"
    exit 1
  fi
}

cmd_render() {
  local plan="$1" summary="$2"
  echo '<!-- roadmap-proposal -->'
  echo '## Roadmap proposal'
  echo
  cat "$summary"
  echo
  echo '### Tasks, in build order'
  echo
  echo '| # | Key | Title | Lane | Blocked by |'
  echo '|---|---|---|---|---|'
  jq -r '
    def cell: gsub("\\|"; "\\|") | gsub("\n"; " ");
    .tasks | to_entries[]
    | "| \(.key + 1) | `\(.value.key)` | \(.value.title | cell) | \(.value.lane // "") | "
      + ([(.value.depends_on // [])[] | if type == "number" then "#\(.)" else "`\(.)`" end] | join(", "))
      + " |"
  ' "$plan"
  echo
  jq -r '.tasks[] | "<details><summary><code>\(.key)</code>: \(.title | gsub("<"; "&lt;"))</summary>\n\n\(.body)\n\n</details>\n"' "$plan"
  echo '### How to approve'
  echo
  echo '1. Read the tasks. To change them, edit this issue and change the JSON at the bottom. Keep its format.'
  echo '2. Add the label `plan:approved`. A script (no AI) then creates the issues in this order, with the label `agent:queued` and "blocked by" links. The dispatcher then starts the first ones.'
  echo '3. To reject the proposal, close this issue.'
  echo
  echo "$JSON_MARKER"
  echo '```json'
  jq . "$plan"
  echo '```'
}

cmd_extract() {
  # The JSON block after the LAST marker line, between ```json and ```.
  # Task bodies are JSON strings, so their own ``` lines stay escaped on one line.
  awk -v marker="$JSON_MARKER" '
    { sub(/\r$/, "") }
    $0 == marker { inblock = 0; seen = 1; buf = ""; next }
    seen && !inblock && $0 == "```json" { inblock = 1; next }
    inblock && $0 == "```" { inblock = 0; seen = 0; done = buf; next }
    inblock { buf = buf $0 "\n" }
    END { if (done == "") exit 1; printf "%s", done }
  ' "$1" || die "no plan JSON found in the proposal issue"
}

cmd_propose() {
  local plan="$1" summary="$2" max="$3"
  : "${GH_REPO:?GH_REPO must be set}"
  if jq -e '.tasks | type == "array" and length == 0' "$plan" >/dev/null 2>&1; then
    echo "The roadmap agent found nothing left to build. No proposal opened."
    echo
    cat "$summary" 2>/dev/null || true
    return 0
  fi
  cmd_validate "$plan" "$max"
  [[ -s "$summary" ]] || die "the summary is empty"
  local body
  body=$(mktemp)
  cmd_render "$plan" "$summary" >"$body"
  # GitHub's limit for an issue body is 65,536 characters.
  if (($(wc -c <"$body") > 65000)); then
    die "the proposal is too long for one issue. Lower max_tasks or shorten the task bodies."
  fi
  # Automatic proposals: check again right before posting. The first check ran
  # before the agent's long run, so another proposal may have been posted since.
  if [[ "${SKIP_IF_OPEN:-}" == "true" ]]; then
    local open
    open=$(gh issue list --label plan:proposal --state open --json number | jq -r '[.[].number | "#\(.)"] | join(", ")')
    if [[ -n "$open" ]]; then
      echo "A proposal is already open ($open). This automatic proposal was not posted."
      return 0
    fi
  fi
  gh issue create --title "Roadmap proposal $(date -u +%Y-%m-%d)" --label plan:proposal --body-file "$body"
}

cmd_apply() {
  local proposal="$1" max="$2"
  : "${GH_REPO:?GH_REPO must be set}"
  local work
  work=$(mktemp -d)

  gh issue view "$proposal" --json body,labels,state >"$work/issue.json"
  if jq -e '[.labels[].name] | index("plan:applied")' "$work/issue.json" >/dev/null; then
    echo "Roadmap #$proposal was already applied. Nothing to do."
    return 0
  fi
  jq -e '[.labels[].name] | index("plan:proposal")' "$work/issue.json" >/dev/null ||
    die "#$proposal is not a roadmap proposal (no plan:proposal label)"

  jq -r .body "$work/issue.json" >"$work/body.md"
  cmd_extract "$work/body.md" >"$work/plan.json"
  cmd_validate "$work/plan.json" "$max"

  # Issues made by an earlier, interrupted run of this proposal carry a marker.
  gh issue list --state all --limit 500 --json number,body >"$work/existing.json"
  : >"$work/keys"   # lines: "<key> <issue number>"

  local count i key title lane deps dep num marker url
  count=$(jq '.tasks | length' "$work/plan.json")
  for ((i = 0; i < count; i++)); do
    key=$(jq -r ".tasks[$i].key" "$work/plan.json")
    title=$(jq -r ".tasks[$i].title" "$work/plan.json")
    lane=$(jq -r ".tasks[$i].lane // empty" "$work/plan.json")
    marker="<!-- roadmap:$proposal:$key -->"

    # Turn task keys into issue numbers (earlier tasks are already created).
    deps=()
    while IFS= read -r dep; do
      [[ -z "$dep" ]] && continue
      if [[ "$dep" =~ ^[0-9]+$ ]]; then
        deps+=("$dep")
      else
        deps+=("$(awk -v k="$dep" '$1 == k { print $2 }' "$work/keys")")
      fi
    done < <(jq -r ".tasks[$i].depends_on // [] | .[] | tostring" "$work/plan.json")

    num=$(jq -r --arg m "$marker" '[.[] | select(.body | contains($m)) | .number][0] // empty' "$work/existing.json")
    if [[ -n "$num" ]]; then
      echo "Task $key already has issue #$num"
    else
      {
        jq -r ".tasks[$i].body" "$work/plan.json"
        echo
        echo '---'
        if ((${#deps[@]})); then
          printf 'Blocked by:'
          printf ' #%s' "${deps[@]}"
          echo
          echo
        fi
        echo "_Created from roadmap #$proposal (task \`$key\`)._"
        echo "$marker"
      } >"$work/task-$i.md"
      local labels=(--label agent:queued)
      if [[ -n "$lane" ]]; then
        gh label create "lane:$lane" --color ededed --description "Dispatcher runs one build per lane at a time" --force >/dev/null
        labels+=(--label "lane:$lane")
      fi
      url=$(gh issue create --title "$title" "${labels[@]}" --body-file "$work/task-$i.md")
      num="${url##*/}"
      echo "Task $key -> issue #$num"
    fi
    echo "$key $num" >>"$work/keys"

    for dep in ${deps[@]+"${deps[@]}"}; do
      local dep_id
      dep_id=$(gh api "repos/$GH_REPO/issues/$dep" | jq -r .id)
      gh api -X POST "repos/$GH_REPO/issues/$num/dependencies/blocked_by" -F "issue_id=$dep_id" >/dev/null ||
        echo "::warning::Could not link #$num as blocked by #$dep (maybe it is already linked)."
    done
  done

  {
    echo "Created the issues for this roadmap, in build order:"
    echo
    while read -r key num; do echo "- #$num (\`$key\`)"; done <"$work/keys"
    echo
    echo 'They have the label `agent:queued`. The dispatcher starts them in order when their blockers are closed.'
  } >"$work/comment.md"
  gh issue comment "$proposal" --body-file "$work/comment.md"
  gh issue edit "$proposal" --add-label plan:applied
  gh issue close "$proposal" --reason completed
}

case "${1:-}" in
  validate) cmd_validate "${2:?plan file}" "${3:?max tasks}" ;;
  render) cmd_render "${2:?plan file}" "${3:?summary file}" ;;
  extract) cmd_extract "${2:?issue body file}" ;;
  propose) cmd_propose "${2:?plan file}" "${3:?summary file}" "${4:?max tasks}" ;;
  apply) cmd_apply "${2:?proposal issue number}" "${3:?max tasks}" ;;
  *) die "usage: roadmap.sh validate|render|extract|propose|apply ..." ;;
esac
