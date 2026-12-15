# shellcheck shell=bash
# Sourced by gate.sh and dispatch.sh. Wraps `gh`: when GitHub itself has a
# temporary problem (5xx, timeout, dropped connection), try again. Every other
# error is returned at once, with the same output and exit code as `gh`.
# Don't use it for calls that must never run twice, such as creating an issue:
# GitHub can answer 502 after it did the work.
GH_TEMPORARY='HTTP 5[0-9][0-9]|status code: 5[0-9][0-9]|50[234] (Bad Gateway|Service Unavailable|Gateway Time)|Something went wrong while executing your query|i/o timeout|TLS handshake timeout|connection reset|connection refused|unexpected EOF'

gh() {
  local try code out err wait="${GH_RETRY_INTERVAL:-5}"
  out=$(mktemp) err=$(mktemp)
  for try in 1 2 3 4; do
    code=0
    command gh "$@" >"$out" 2>"$err" || code=$?
    if ((code == 0 || try == 4)) || ! grep -qE "$GH_TEMPORARY" "$err"; then break; fi
    echo "GitHub had a temporary problem (attempt $try): gh $1 ${2:-}. Trying again in ${wait}s." >&2
    sleep "$wait"
    wait=$((wait * 2))
  done
  cat "$out"
  cat "$err" >&2
  rm -f "$out" "$err"
  return "$code"
}
