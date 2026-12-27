#!/usr/bin/env bash
# Runs in fixer-test.yml, on a runner without any secret, as it builds and runs code of the pull request and of the fixer.
#   fixer-test.sh prepare  commits the patch from the file PATCH_FILE (gzip in base64) to the checkout and prints the output `code`
#   fixer-test.sh run      runs the repository's checks and prints the outputs `passed`, `ran` and `log`
# Env of `run`: CODE, CHECK and CHECK_DOCS (commands, one per line). The commands see BASE, and the state before the patch is HEAD~1.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
tmp=$(mktemp -d)

prepare() {
  base64 -d < "$PATCH_FILE" | gunzip > "$tmp/fix.patch" || { echo "::error::The patch is not readable." >&2; exit 1; }
  if unsafe < "$tmp/fix.patch"; then echo "::error::The patch may contain a token." >&2; exit 1; fi
  git apply --cached --binary "$tmp/fix.patch" >&2 \
    && git -c user.name=fixer -c user.email=noreply@anthropic.com -c core.hooksPath=/dev/null commit -q -m patch >&2 \
    && git reset -q --hard >&2 || { echo "::error::The patch does not apply." >&2; exit 1; }
  local name code=false
  while IFS= read -r -d '' name; do
    case "$name" in
      *.md | docs/*) ;;
      *) code=true ;;
    esac
  done < <(git diff --name-only -z --no-renames HEAD~1 HEAD)
  printf 'code=%s\n' "$code"
}

# The names of failed tests in the output of cargo test, cargo nextest, vitest and playwright. nextest repeats them after its summary, without those that passed on a retry.
failed_tests() {
  { sed -n '/^ *Summary \[/,$p' "$tmp/out" | grep . || cat "$tmp/out"; } | sed -nE \
    -e 's/^test (.*) \.\.\. FAILED$/FAIL \1/p' \
    -e 's/^ *(TRY [0-9]+ )?(FAIL|TMT|TIMEOUT|ABORT|SIG[A-Z]+) +(\[[^]]*\] +)?(\([^)]*\) +)?/\2 /p' \
    -e 's/ (─)+$//; s/^ *[0-9]+\) (\[[^]]+\] › .*)$/FAIL \1/p' | sort -u | head -n 10
}

passed=true
# part COMMAND: runs one line of the checks, notes the result and the last line of its output, or the last heading of a scripts/check.sh.
part() {
  local state=passed line start status=0
  bash -c "$1" < /dev/null > "$tmp/raw" 2>&1 || status=$?
  cat "$tmp/raw" >&2
  sed -e 's/\x1b\[[0-9;]*[A-Za-z]//g' -e 's/\r$//' "$tmp/raw" | cut -c1-300 > "$tmp/out"
  line=$(grep -E '^(check\.sh: |==> )' "$tmp/out" | tail -n 1)
  [ -n "$line" ] || line=$(grep -E '[^[:space:]]' "$tmp/out" | tail -n 1 | sed -E 's/^ +//')
  # Not a failed test: a second turn of the fixer could not change it. With 2 and such a line a scripts/check.sh says that a tool is missing.
  if [ "$status" -eq 127 ] || [[ "$status $line" == "2 check.sh: "* ]]; then
    printf 'ran=`%s`: could not run (%s)\n' "${1:0:100}" "$line"
    echo "::error::A command of the checks, or a file it names, is missing on this branch or runner." >&2
    exit 1
  fi
  [ "$status" -eq 0 ] || state=FAILED passed=false
  echo "\`${1:0:100}\`: $state${line:+ ($line)}" >> "$tmp/ran"
  [ "$state" = FAILED ] || return 0
  failed_tests >> "$tmp/ran"
  start=$(grep -n -m 1 -E '^error|: FAILED$|^==> FAILED|^ *(TRY [0-9]+ )?FAIL |^ *1\) \[' "$tmp/out" | cut -d: -f1)
  [ -n "$start" ] || start=$(grep -n '^==> ' "$tmp/out" | tail -n 1 | cut -d: -f1)
  {
    echo "== $1"
    [ -z "$start" ] || tail -n "+$start" "$tmp/out" | head -n 80
    echo "== the end of its output"
    tail -n 80 "$tmp/out"
  } | head -c 20000 >> "$tmp/log"
}

run() {
  : > "$tmp/ran"
  : > "$tmp/log"
  local commands=$CHECK command
  if [ "${CODE:-}" != true ] && [[ "${CHECK_DOCS:-}" =~ [^[:space:]] ]]; then commands=$CHECK_DOCS; fi
  mapfile -t commands <<< "$commands"
  for command in "${commands[@]}"; do
    if [[ "$command" =~ [^[:space:]] ]]; then part "$command"; fi
  done
  [ -s "$tmp/ran" ] || { echo "::error::No checks are given." >&2; exit 1; }
  local end="END_$RANDOM$RANDOM$RANDOM"
  echo "passed=$passed"
  printf 'ran<<%s\n%s\n%s\n' "$end" "$(cat "$tmp/ran")" "$end"
  printf 'log<<%s\n%s\n%s\n' "$end" "$(cat "$tmp/log")" "$end"
}

case "${1:-}" in
  prepare | run) "$1" ;;
  *) echo "usage: fixer-test.sh prepare|run" >&2; exit 2 ;;
esac
