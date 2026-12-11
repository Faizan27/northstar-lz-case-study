#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

if [ $# -gt 0 ]; then
  files=$(printf '%s\n' "$@")
else
  cd "$ROOT"
  files=$({ git diff --name-only "${BASE:-HEAD}"; git ls-files -o --exclude-standard; } | sort -u)
fi

all() { for f in "$ROOT"/config/accounts/*.yaml; do basename "$f" .yaml; done; }

{
  while IFS= read -r f; do
    case "$f" in
      config/global.yaml|modules/*|stacks/baseline/*|scripts/lib.sh) all ;;
      config/envs/*.yaml)
        env=$(basename "$f" .yaml)
        for a in $(all); do
          if [ "$(acct_field "$a" environment)" = "$env" ]; then echo "$a"; fi
        done ;;
      config/accounts/*.yaml)
        a=$(basename "$f" .yaml)
        if [ -f "$ROOT/$f" ]; then echo "$a"; fi ;;
    esac
  done <<< "$files"
} | sort -u | paste -sd' ' -
