#!/usr/bin/env bash
# Runs in the job `judge`, before the model, in a checkout of HEAD with all branches: finds out what was changed by hand since the commit whose merge failed, and refuses what is never merged by itself.
# Prints the step outputs `refused` (why not, if so), or `ask` (true: the model decides about the rest; false: nothing was changed by hand), `old`, `tree` (what `old` would be with the base branch merged in; HEAD is compared with it) and `reason` (why the merge failed).
# Env: STATE (of review-start.sh), HEAD, BASE (the base branch), GH_TOKEN (reads the checks) GITHUB_REPOSITORY; REMOTE_URL only in tests.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
g() { git -c core.hooksPath=/dev/null -c core.fsmonitor=false "$@"; }
refuse() { printf 'refused=%s\n' "$(tr -s '\000-\037' ' ' <<< "$1" | clean)"; exit 0; }
state() { jq -r "$1" <<< "$STATE"; }

old=$(state .head)
# After a rebase the old commit is on no branch any more.
if ! g cat-file -e "$old^{commit}" 2> /dev/null; then
  remote=${REMOTE_URL:-https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git}
  g fetch -q --no-tags --no-write-fetch-head "$remote" "$old" > /dev/null 2>&1 || refuse "the commit before the new ones could not be read."
fi
base=$(g merge-base "$HEAD" "refs/remotes/origin/$BASE") || refuse "the new commits have nothing in common with the base branch."

# What git makes of the old commit and the part of the base branch that is in the new one, with conflict markers where it cannot decide.
# So what came from the base branch does not count as changed by hand, whether it was merged or rebased.
merged=$(g merge-tree --write-tree --no-messages "$old" "$base" 2> /dev/null)
case $? in
  0) conflict=false ;;
  1) conflict=true ;;
  *) refuse "the new commits could not be compared with the ones before." ;;
esac
tree=$(head -n 1 <<< "$merged")

# Read again, as more checks may have ended since. What the push cancelled is not red.
red=$(checks "$old") || red=""
red=$(grep '^red ' <<< "$red" | cut -d' ' -f2- | names | jq -c --argjson before "$(state .checks)" '$before + . | unique')
[ "$red" != '[]' ] || [ "$conflict" = true ] || [ "$(state .for)" = conflict ] \
  || refuse "commits were pushed to it in the meantime, although no check was red and there was no conflict."

list=$(mktemp)
g diff --name-only -z --no-renames "$tree" "$HEAD" > "$list" || refuse "the changed files could not be listed."
while IFS= read -r -d '' name; do
  ! blocked_path "$name" || refuse "the new commits change \`$name\`. Workflows and rules for agents are not merged without a look at them."
done < "$list"

g diff --name-only -z --find-renames --diff-filter=D "$tree" "$HEAD" > "$list.gone" || refuse "the changed files could not be listed."
while IFS= read -r -d '' name; do
  ! grep -qiE '(^|/)(tests?|__tests__|specs?|e2e)/|(^|[/._-])(tests?|spec)[._-]|[._-](tests?|spec)$' <<< "$name" || refuse "the new commits delete the test \`$name\`."
done < "$list.gone"

g diff --text --no-ext-diff --no-textconv --no-color "$tree" "$HEAD" > "$list.diff" || refuse "the changes could not be read."
off='\b(describe|it|test|suite|context)(\.[a-z]+)*\.(skip|skipIf|todo|fixme|only|fails|failing)\b|\b(xit|xtest|xdescribe)\(|#\[(ignore|cfg_attr\(.*\bignore\b)|@(pytest\.mark\.|unittest\.)?(skip|skipif|skipIf|skipUnless|xfail|expectedFailure|Disabled|Ignore)\b|\b(pytest|self)\.(skip|skipTest|xfail)\(|\bt\.Skip(Now|f)?\(|\[Ignore\b|\bSkip *= *"'
! grep -a '^+' "$list.diff" | grep -aE "$off" > /dev/null || refuse "the new commits skip a test."

if [ -s "$list" ]; then ask=true; else ask=false; fi
reason=$(jq -r --argjson conflict "$conflict" --argjson red "$red" --arg base "$BASE" '
  [(if $red != [] then "these checks were red: " + ($red | join(", ")) else empty end),
   (if $conflict or .for == "conflict" then "it had conflicts with the base branch " + $base else empty end)] | join("; ")' <<< "$STATE")
printf 'ask=%s\nold=%s\ntree=%s\nreason=%s\n' "$ask" "$old" "$tree" "$reason"
