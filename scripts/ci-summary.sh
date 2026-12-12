#!/usr/bin/env bash
# Turns the log of `make test` or the demo into markdown for the GitHub run summary page.
# Usage: ci-summary.sh test|demo <log>. Writes to $GITHUB_STEP_SUMMARY, or to stdout when it is not set.
set -uo pipefail

kind=${1:?usage: ci-summary.sh test|demo <log>}
log=${2:?usage: ci-summary.sh test|demo <log>}
out=${GITHUB_STEP_SUMMARY:-/dev/stdout}
esc=$(printf '\033')
[ -f "$log" ] || exit 0
text=$(sed -E "s/(${esc}|\^\[)\[[0-9;]*[A-Za-z]//g" "$log")

tail_block() {
  echo
  echo "<details><summary>Last 60 lines of the log</summary>"
  echo
  echo '```'
  echo "$text" | tail -60
  echo '```'
  echo "</details>"
}

summarise_test() {
  local failed=0
  echo "$text" | grep -Eq '^FAIL:|^Failure!|\.\.\. fail$|^Error' && failed=1
  [ "${JOB_STATUS:-}" = failure ] && failed=1
  if [ "$failed" -eq 1 ]; then echo "## Tests: FAILED"; else echo "## Tests: passed"; fi
  echo
  echo "| Stack | Test file | Test | Result |"
  echo "|---|---|---|---|"
  echo "$text" | awk '
    /^cd stacks\// { stack = $2; sub(/^stacks\//, "", stack) }
    /^tests\/.*\.\.\. in progress/ { file = $1; sub(/\.\.\.$/, "", file); sub(/^tests\//, "", file) }
    /^  run "/ { n = split($0, a, "\""); printf "| %s | %s | %s | %s |\n", stack, file, a[2], $NF }
  '
  echo
  local checks bad
  checks=$(echo "$text" | grep -c '^ok   ')
  bad=$(echo "$text" | grep -c '^FAIL:')
  echo "Affected-account checks (scripts/test-affected.sh): $checks ok, $bad failed."
  echo "$text" | grep -E '^(Success!|Failure!)' | sed 's/^/- /'
  [ "$failed" -eq 1 ] && tail_block
}

summarise_demo() {
  local failed=0 steps total
  echo "$text" | grep -q '^UNEXPECTED' && failed=1
  [ "${JOB_STATUS:-}" = failure ] && failed=1
  steps=$(echo "$text" | grep -c '^Step [0-9]*: ')
  total=$(echo "$text" | sed -n 's/^Total time \([0-9]*\) seconds.*/\1/p' | tail -1)
  if [ "$failed" -eq 1 ]; then echo "## Demo: FAILED"; else echo "## Demo: passed ($steps steps${total:+, $total s})"; fi
  echo
  echo "| Step | What it shows | Commands |"
  echo "|---|---|---|"
  echo "$text" | awk '
    function flush() { if (n != "") printf "| %s. %s | %s | %d |\n", n, title, desc, cmds }
    /^Step [0-9]+: / { flush(); title = $0; sub(/^Step [0-9]+: /, "", title); n = $2; sub(/:$/, "", n); desc = ""; cmds = 0; want = 1; next }
    want == 1 { want = 0; if ($0 !~ /^====/) { desc = $0; gsub(/\|/, "\\|", desc) } ; next }
    /^\$ / { cmds++ }
    END { flush() }
  '
  echo
  echo "Highlights:"
  echo "$text" | awk '
    /^== ring / && !($3 in seen) { seen[$3] = 1; c = $4; gsub(/[(]/, "", c); rings = rings (rings ? ", " : "") $3 " " c }
    / resources in state$/ { split($0, p, "/"); env = p[5]; r = $(NF - 3); if (!(env in e)) { e[env] = 1; res = res (res ? ", " : "") env " " r } }
    /^(clean|DRIFT|ERROR) +/ { if (!prev) { clean = 0; drift = 0 } if ($1 == "clean") clean++; else drift++; prev = 1; next }
    { prev = 0 }
    END {
      if (rings) printf "- Rings applied: %s accounts\n", rings
      if (res) printf "- Resources in state per account: %s\n", res
      printf "- Last drift check: %d clean, %d drifted\n", clean, drift
    }
  '
  echo "$text" | grep -m1 'overrides locked guardrails' | sed 's/^/- Locked guardrail override rejected: `/; s/$/`/'
  echo "$text" | grep -m1 '^UNEXPECTED' | sed 's/^/- /'
  [ "$failed" -eq 1 ] && tail_block
}

case "$kind" in
  test) summarise_test >> "$out" ;;
  demo) summarise_demo >> "$out" ;;
  *) echo "unknown kind: $kind" >&2; exit 1 ;;
esac
exit 0
