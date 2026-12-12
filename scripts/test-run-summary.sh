#!/usr/bin/env bash
# Small test for run-summary.sh. Run: bash scripts/test-run-summary.sh
set -euo pipefail
cd "$(dirname "$0")/.."

out="$(bash scripts/run-summary.sh evals/fixtures/execution-sample.json build)"

fail=0
check() {
  if grep -qF -- "$1" <<<"$out"; then
    echo "ok   - $1"
  else
    echo "FAIL - expected: $1"
    fail=1
  fi
}

check "### Agent run: build"
check "| Turns | 17 |"
check "| API-price equivalent (not billed on a subscription) | \$0.43 |"
check "| Time | 95s |"
check "| Permission denials | 2 |"
check "- \`Bash\`"

empty="$(bash scripts/run-summary.sh /nonexistent build)"
if grep -qF "No execution file found." <<<"$empty"; then
  echo "ok   - missing file handled"
else
  echo "FAIL - missing file"
  fail=1
fi

exit "$fail"
