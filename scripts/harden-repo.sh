#!/usr/bin/env bash
# Apply the security settings from docs/security.md to a GitHub repo.
#
# Usage: harden-repo.sh <owner/repo> [--check NAME]... [--allow ACTION_PATTERN]...
#
#   --check NAME           CI job that must pass before merging (repeatable)
#   --allow PATTERN        extra non-GitHub action to allow, e.g. "astral-sh/setup-uv@*"
#
# Safe to run again: it updates the "Protect main" ruleset if it exists.
set -euo pipefail

repo="${1:?usage: harden-repo.sh <owner/repo> [--check NAME]... [--allow PATTERN]...}"
shift
owner="${repo%%/*}"
checks=()
# claude-code-action uses oven-sh/setup-bun inside, so it must be allowed too.
allow=("anthropics/claude-code-action@*" "oven-sh/setup-bun@*" "astral-sh/setup-uv@*" "${owner}/agent-pipeline/*")

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) checks+=("$2"); shift 2 ;;
    --allow) allow+=("$2"); shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 1 ;;
  esac
done

api="repos/${repo}"

echo "1/4 Allow only GitHub actions plus: ${allow[*]}"
gh api -X PUT "$api/actions/permissions" -F enabled=true -f allowed_actions=selected
jq -n --args '{github_owned_allowed: true, verified_allowed: false, patterns_allowed: $ARGS.positional}' "${allow[@]}" \
  | gh api -X PUT "$api/actions/permissions/selected-actions" --input -

echo "2/4 Read-only default token; Actions cannot approve PRs"
gh api -X PUT "$api/actions/permissions/workflow" \
  -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false

echo "3/4 Fork PR workflows need approval"
gh api -X PUT "$api/actions/permissions/fork-pr-contributor-approval" \
  -f approval_policy=all_external_contributors

echo "4/4 Ruleset 'Protect main' (required checks: ${checks[*]:-none})"
ruleset="$(jq -n --args '
  ($ARGS.positional | map({context: .})) as $checks |
  {
    name: "Protect main",
    target: "branch",
    enforcement: "active",
    conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
    bypass_actors: [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always"}],
    rules: ([
      {type: "deletion"},
      {type: "non_fast_forward"},
      {type: "pull_request", parameters: {
        required_approving_review_count: 1,
        require_code_owner_review: true,
        dismiss_stale_reviews_on_push: true,
        require_last_push_approval: false,
        required_review_thread_resolution: false}}
    ] + (if ($checks | length) > 0 then [{type: "required_status_checks", parameters: {
        strict_required_status_checks_policy: false,
        required_status_checks: $checks}}] else [] end))
  }' "${checks[@]+"${checks[@]}"}")"

existing="$(gh api "$api/rulesets" --jq '.[] | select(.name == "Protect main") | .id')"
if [[ -n "$existing" ]]; then
  gh api -X PUT "$api/rulesets/$existing" --input - <<<"$ruleset" >/dev/null
else
  gh api -X POST "$api/rulesets" --input - <<<"$ruleset" >/dev/null
fi

echo
echo "Collaborators (anyone here can trigger agents):"
gh api "$api/collaborators" --jq '.[] | "  \(.login) (\(.role_name))"'
echo "Done: $repo"
