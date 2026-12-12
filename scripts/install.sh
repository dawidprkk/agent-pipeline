#!/usr/bin/env bash
# Connect a target repo to the pipeline.
# Usage: install.sh <path-to-local-target-repo> <owner/repo>
#
# It copies the caller workflow, the issue template and (if missing) a
# CLAUDE.md template, then creates the labels. It does not commit anything.
set -euo pipefail

target="${1:?usage: install.sh <path-to-target-repo> <owner/repo>}"
repo="${2:?usage: install.sh <path-to-target-repo> <owner/repo>}"
here="$(cd "$(dirname "$0")/.." && pwd)"

mkdir -p "$target/.github/workflows" "$target/.github/ISSUE_TEMPLATE"
cp "$here/templates/agent.yml" "$target/.github/workflows/agent.yml"
cp "$here/templates/ISSUE_TEMPLATE/agent-task.yml" "$target/.github/ISSUE_TEMPLATE/agent-task.yml"
[[ -f "$target/.github/CODEOWNERS" ]] || cp "$here/templates/CODEOWNERS" "$target/.github/CODEOWNERS"

if [[ ! -f "$target/CLAUDE.md" ]]; then
  cp "$here/templates/CLAUDE.md" "$target/CLAUDE.md"
  echo "Added CLAUDE.md template. Fill it in before the first run."
else
  echo "CLAUDE.md already exists. Left it alone."
fi

bash "$here/scripts/setup-labels.sh" "$repo"

cat <<EOF

Done. Next steps:
  1. Fill in $target/CLAUDE.md (most important: the exact test command).
  2. Add the secret CLAUDE_CODE_OAUTH_TOKEN to $repo
     (create it with: claude setup-token).
  3. Install the Claude GitHub app on $repo: https://github.com/apps/claude
  4. Commit and push the new files.
EOF
