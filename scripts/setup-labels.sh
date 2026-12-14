#!/usr/bin/env bash
# Create the pipeline labels in a target repo.
# Usage: setup-labels.sh <owner/repo>
set -euo pipefail

repo="${1:?usage: setup-labels.sh <owner/repo>}"

create() {
  gh label create "$1" --repo "$repo" --color "$2" --description "$3" --force
}

create "agent:plan"  "5319e7" "Planner agent writes a plan as a comment"
create "agent:build" "0e8a16" "Builder agent implements the issue and opens a PR"
create "agent-pr"    "c5def5" "Pull request opened by an agent"
create "agent:queued" "bfdadc" "Created from an approved roadmap; add agent:build to start"
create "plan:proposal" "fbca04" "Roadmap proposal from the roadmap agent"
create "plan:approved" "0e8a16" "Owner approved the roadmap; a script creates the issues"
create "plan:applied"  "c2e0c6" "Issues for this roadmap were created"
create "needs-decision" "d93f0b" "The pipeline stopped: the owner must decide"
create "agent:ready"   "0e8a16" "Gate passed; auto-merge is off, so the owner merges"
create "fix-round-1"   "f9d0c4" "Automatic fix round 1"
create "fix-round-2"   "f9d0c4" "Automatic fix round 2"

echo "Labels ready in $repo"
