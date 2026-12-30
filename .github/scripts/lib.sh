# shellcheck shell=bash
# Shared by the scripts of the fixer and the merge. Sourced, never run.

# Model text is data: no HTML comments (they could carry the review marker), no mentions, short lines.
clean() {
  sed -e ':a' -e 's/<!--//g; s/-->//g' -e 'ta' -e 's/@/@\xe2\x80\x8b/g' | cut -c1-500
}

# Reads stdin. Succeeds when it contains a token, and also when grep itself fails: the answer is "unsafe" unless grep says "nothing found".
unsafe() {
  local pat rc
  pat=$(mktemp)
  { [ -z "${SECRET:-}" ] || printf '%s\n' "$SECRET"; [ -z "${FIXER:-}" ] || printf '%s\n' "$FIXER"; printf '%s\n' sk-ant- github_pat_ ghp_ ghs_; } > "$pat"
  grep -qF -f "$pat"
  rc=$?
  rm -f "$pat"
  [ "$rc" -ne 1 ]
}

# What claude-code-action puts back to the base branch before the model runs (SENSITIVE_PATHS in its restore-config.ts).
restored=(.claude .mcp.json .claude.json .gitmodules .ripgreprc CLAUDE.md CLAUDE.local.md AGENTS.md .husky)

restored_path() {
  local r
  for r in "${restored[@]}"; do
    case "$1" in "$r" | "$r"/*) return 0 ;; esac
  done
  return 1
}

# Paths the fixer never changes. Case-insensitive, one path per call, no globbing of the name.
blocked_path() {
  local p=${1,,} r
  case "$p" in
    .github | .github/* | .claude-pr | .claude-pr/* | */claude.md) return 0 ;;
  esac
  for r in "${restored[@],,}"; do
    case "$p" in "$r" | "$r"/*) return 0 ;; esac
  done
  return 1
}

# The status that says whether the review and the fixer are done with a commit. Its name is also in review.yml and connect.mjs. It starts like the jobs of the review, so `checks` leaves it out.
# shellcheck disable=SC2034
GATE="review / settled" DONE="Review and fixer are done"
# mark STATE COMMIT TEXT: sets it.
mark() {
  local answer nap
  # The last wait is for a rate limit, which GitHub also answers with 403.
  for nap in 5 15 60 0; do
    if answer=$(gh api -X POST "repos/$GITHUB_REPOSITORY/statuses/$2" -f state="$1" -f context="$GATE" -f description="$3" \
      -f target_url="${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/actions/runs/${GITHUB_RUN_ID:-}" 2>&1); then echo "$GATE is $1 on $2: $3"; return 0; fi
    # A repository whose claude-review.yml is from before the lock. There the status is not required.
    if grep -q 'Resource not accessible by integration' <<< "$answer"; then echo "$GATE was not set: claude-review.yml does not grant \`statuses: write\`."; return 0; fi
    sleep "$nap"
  done
  echo "::error title=claude-review::The status $GATE could not be set to $1 on $2: $(grep -o 'gh: .*' <<< "$answer" | head -n 1)"
  return 1
}

# checks COMMIT: prints "red NAME", "cancelled NAME", "pending NAME" or "green NAME" for every check of the commit. The jobs of the review do not count.
# A job that ran more than once counts with its last run.
checks() {
  local runs statuses api="repos/$GITHUB_REPOSITORY"
  runs=$(gh api --paginate "$api/commits/$1/check-runs?per_page=100" --jq '.check_runs[] | {id, name, status, conclusion}' 2>&1) || { echo "$runs"; return 1; }
  statuses=$(gh api --paginate "$api/commits/$1/status?per_page=100" --jq '.statuses[] | {context, state}' 2>&1) || { echo "$statuses"; return 1; }
  jq -rs '
    [.[] | select(.name) | select(.name | startswith("review / ") | not) | select(.conclusion != "skipped")] | group_by(.name)[]
    | (if any(.status != "completed") then "pending" else max_by(.id).conclusion | if IN("success", "neutral") then "green" elif . == "cancelled" then . else "red" end end) + " " + .[0].name' <<< "$runs" || return 1
  jq -rs '.[] | select(.context | startswith("review / ") | not) | ({success: "green", pending: "pending"}[.state] // "red") + " " + .context' <<< "$statuses" || return 1
}

# Reads names of checks, one per line, and prints them as a JSON array that can stand in a comment.
names() { jq -Rnc '[inputs | gsub("[<>@`[:cntrl:]]"; "") | .[0:200]]'; }

g() { git -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"; }

# since OLD HEAD BASE: what git makes of the commit OLD and the part of the base branch that is in HEAD, with conflict markers where it cannot decide.
# HEAD is compared with that, so what came from the base branch does not count as changed by hand, whether it was merged or rebased.
# Prints the tree and whether there was a conflict (true or false), or why it is not known. Needs a checkout with all branches.
since() {
  local base merged rc
  # After a rebase the old commit is on no branch any more.
  if ! g cat-file -e "$1^{commit}" 2> /dev/null; then
    g fetch -q --no-tags --no-write-fetch-head "${REMOTE_URL:-https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git}" "$1" > /dev/null 2>&1 \
      || { echo "the commit before the new ones could not be read."; return 1; }
  fi
  base=$(g merge-base "$2" "refs/remotes/origin/$3") || { echo "the new commits have nothing in common with the base branch."; return 1; }
  merged=$(g merge-tree --write-tree --no-messages "$1" "$base" 2> /dev/null)
  rc=$?
  case $rc in
    0) echo "$(head -n 1 <<< "$merged") false" ;;
    1) echo "$(head -n 1 <<< "$merged") true" ;;
    *) echo "the new commits could not be compared with the ones before."; return 1 ;;
  esac
}
