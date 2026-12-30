#!/usr/bin/env bash
# Runs in the job `compare`, before the model of the job `judge`, in a checkout of HEAD with all branches: finds out what was changed by hand since the commit whose merge failed, and refuses what is never merged by itself.
# Prints the step outputs `refused` (why not, if so), or `ask` (true: the model decides about the rest; false: nothing was changed by hand), `old`, `tree` (what `old` would be with the base branch merged in; HEAD is compared with it. Only for tests, as it is only in this checkout), `reason` (why the merge failed), `red` (the names of the red checks as JSON)
# and, after a conflict, `part` (what PART says: whether a review may look at what the push does beyond that).
# Env: STATE PART (of review-start.sh), HEAD, BASE (the base branch), GH_TOKEN (reads the checks) GITHUB_REPOSITORY; REMOTE_URL only in tests.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
refuse() { printf 'refused=%s\n' "$(tr -s '\000-\037' ' ' <<< "$1" | clean)"; exit 0; }
state() { jq -r "$1" <<< "$STATE"; }

old=$(state .head)
found=$(since "$old" "$HEAD" "$BASE") || refuse "$found"
read -r tree conflict <<< "$found"

# Read again, as more checks may have ended since. What the push cancelled is not red.
red=$(checks "$old") || red=""
red=$(grep '^red ' <<< "$red" | cut -d' ' -f2- | names | jq -c --argjson before "$(state .checks)" '$before + . | unique')
[ "$(state .for)" != conflict ] || conflict=true
[ "$red" != '[]' ] || [ "$conflict" = true ] \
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
   (if $conflict then "it had conflicts with the base branch " + $base else empty end)] | join("; ")' <<< "$STATE")
# Only after a conflict: a push that does more than fix a red check ends the merge.
part=""
if [ "$conflict" = true ]; then part=${PART:-used}; fi
printf 'ask=%s\nold=%s\ntree=%s\nreason=%s\nred=%s\npart=%s\n' "$ask" "$old" "$tree" "$reason" "$red" "$part"
