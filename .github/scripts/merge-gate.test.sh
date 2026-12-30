#!/usr/bin/env bash
# Tests what counts as changed by hand and what is refused, with real commits, and the whole way from a red check or a conflict to the merge.
. "$(dirname "$0")/merge-stub.test.sh"

# merge-gate.sh, with real commits. `main` and the pull requests branch off after the first commit.
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name test
git config --global user.email test@example.com
git config --global init.defaultBranch main
repo=$T/repo
git init -q "$repo"
r() { git -C "$repo" "$@"; }
put() { mkdir -p "$(dirname "$repo/$1")"; printf '%s\n' "${@:2}" > "$repo/$1"; }
save() { r add -A; r commit -qm x --allow-empty; r rev-parse HEAD; }
put app.txt 1 2 3; put tests/app.test.js 'it("a", a)' 'it("b", b)'; put .github/workflows/ci.yml ci; root=$(save)
put other.txt from-main; put app.txt main 2 3; put .github/workflows/ci.yml ci-of-main; base=$(save)
r checkout -q -b easy "$root"; put app.txt 1 2 work; easy=$(save)
r checkout -q -b hard "$root"; put app.txt work 2 3; hard=$(save)
r update-ref refs/remotes/origin/main "$base"
# gate OLD FOR CHECKS: judges what lies in the repository now.
gate() {
  local waited
  waited=$(jq -nc --arg head "$1" --arg for "$2" --argjson checks "$3" '{state: "waiting", for: $for, head: $head, checks: $checks, tries: 0, until: 1}')
  out=$(cd "$repo" && STATE="$waited" HEAD=$(save) BASE=main GH_TOKEN=reader REMOTE_URL="${REMOTE_URL:-$repo}" bash "$here/merge-gate.sh" 2> "$T/log")
}
refused() { [[ "$out" == refused=*"$1"* ]] && [ "$(wc -l <<< "$out")" = 1 ]; }
by_hand() { r diff --name-only "$(get tree)" HEAD | xargs; }
from() { r checkout -q -f -B fix "$1"; fresh; }

from "$easy"; put app.txt 1 fixed work; gate "$easy" checks '["check"]'
check "gate: a fix for a red check is a question for the model" '[ "$(get ask) $(by_hand)" = "true app.txt" ] && [ "$(get reason)" = "these checks were red: check" ] && [ "$(get old)" = "$easy" ]'
from "$easy"; r merge -q --no-edit "$base" > /dev/null; gate "$easy" checks '["check"]'
check "gate: only the base branch came in, with its workflows: nothing by hand" '[ "$(get ask)" = false ]'
from "$easy"; r rebase -q "$base" 2> /dev/null; gate "$easy" checks '["check"]'
check "gate: the same as a rebase" '[ "$(get ask)" = false ]'
from "$hard"; r merge -q "$base" > /dev/null 2>&1; put app.txt both 2 3; gate "$hard" conflict '[]'
check "gate: a resolved conflict: only the resolution counts as changed by hand" '[ "$(get ask) $(by_hand)" = "true app.txt" ] && [ "$(get reason)" = "it had conflicts with the base branch main" ] && r diff "$(get tree)" HEAD | grep "^-<<<<<<<" > /dev/null'
from "$hard"; r merge -q "$base" > /dev/null 2>&1; put app.txt both 2 3; put new.txt more; gate "$hard" conflict '[]'
check "gate: what is slipped into the merge is seen" '[ "$(by_hand)" = "app.txt new.txt" ]'
from "$base"; put app.txt both 2 3; gate "$hard" conflict '[]'
check "gate: a conflict resolved in a rebase" '[ "$(get ask) $(by_hand)" = "true app.txt" ]'
from "$hard"; r merge -q "$base" > /dev/null 2>&1; put app.txt both 2 3; gate "$hard" push '[]'
check "gate: a push during the merge that resolved a conflict is a fix" '[ "$(get ask)" = true ]'
from "$easy"; put app.txt 1 fixed work; gate "$easy" push '[]'
check "gate: a push during the merge with nothing broken before: refused" 'refused "although no check was red"'
from "$easy"; put app.txt 1 fixed work; runs "$(job check completed cancelled)" > "$T/runs"; gate "$easy" push '[]'
check "gate: a check that the push itself cancelled was not broken" 'refused "although no check was red"'
from "$easy"; put app.txt 1 fixed work; echo "$red" > "$T/runs"; gate "$easy" push '[]'
check "gate: a push during the merge, a check was red before: a fix" '[ "$(get ask)" = true ] && [ "$(get reason)" = "these checks were red: check" ]'
from "$hard"; r merge -q "$base" > /dev/null 2>&1; put app.txt both 2 3; echo "$red" > "$T/runs"; gate "$hard" conflict '[]'
check "gate: a check that turned red after the conflict counts too" '[ "$(get reason)" = "these checks were red: check; it had conflicts with the base branch main" ]'

for path in .github/workflows/ci.yml .github/actions/setup/action.yml .GitHub/x CLAUDE.md .claude/settings.json; do
  from "$easy"; put "$path" changed; gate "$easy" checks '["check"]'
  check "gate: a change to $path is refused" 'refused "$path"'
done
from "$easy"; r rm -q tests/app.test.js; gate "$easy" checks '["check"]'
check "gate: a deleted test is refused" 'refused "delete the test"'
for line in 'it.skip("b", b)' 'describe.concurrent.only("b", b)' 'xit("b", b)' '#[ignore = "flaky"]' '#[cfg_attr(windows, ignore)]' '@pytest.mark.skip' 'pytest.skip("x")' '  t.Skip("x")' '[Fact(Skip = "x")]' '@Disabled'; do
  from "$easy"; put tests/app.test.js 'it("a", a)' "$line"; gate "$easy" checks '["check"]'
  check "gate: a skipped test is refused: $line" 'refused "skip a test"'
done
from "$easy"; put app.txt 1 'rows.iter().skip(1)' work; put tests/app.test.js 'it("a", a)' 'it("b", c)'; gate "$easy" checks '["check"]'
check "gate: skip() in ordinary code and a changed test are left to the model" '[ "$(get ask)" = true ]'
from "$easy"; put app.txt 1 fixed work; REMOTE_URL=$T/none gate "$c" checks '["check"]'
check "gate: the old commit is gone: refused" 'refused "could not be read"'
r checkout -q --orphan alone; fresh; gate "$easy" checks '["check"]'
check "gate: nothing in common with the base branch: refused" 'refused "nothing in common"'

# The way from the comment to the merge, through all three scripts.
from "$easy"; renew; pr "$easy" > "$T/pr"; echo "$red" > "$T/runs"; merge HEAD="$easy"; said
put app.txt 1 try work; round; said
check "from red to red: the second comment waits for the fix of the new commit" 'waits checks "$(r rev-parse HEAD)" "[\"check\"]" 1'
echo "$green" > "$T/runs"; put app.txt 1 fixed work; round
check "from red to green: merged without the user" 'merged "$(r rev-parse HEAD)"'
from "$hard"; renew; pr "$hard" "$conflict" > "$T/pr"; merge HEAD="$hard"; said
r merge -q "$base" > /dev/null 2>&1; put app.txt both 2 3; round
check "from a conflict to green: merged without the user" 'merged "$(r rev-parse HEAD)"'
from "$easy"; renew; pr "$easy" > "$T/pr"; echo "$red" > "$T/runs"; merge HEAD="$easy"; said; echo "$green" > "$T/runs"
put .github/workflows/ci.yml off; round
check "green by a changed workflow: not merged" 'untouched && stopped ".github/workflows/ci.yml"'

# moves TEXT: the base branch changes the line that the pull request changes too, so there is a conflict again.
moves() {
  local mine
  mine=$(r rev-parse HEAD)
  r checkout -q -f --detach refs/remotes/origin/main
  put app.txt "$1" 2 3
  r update-ref refs/remotes/origin/main "$(save)"
  r checkout -q -f -B fix "$mine"
}
resolve() { r merge -q refs/remotes/origin/main > /dev/null 2>&1; put app.txt "$1" 2 3; }
# conflicted: a pull request that was reviewed and waits for the solution of its first conflict.
conflicted() { r update-ref refs/remotes/origin/main "$base"; from "$hard"; renew; pr "$hard" "$conflict" > "$T/pr"; merge HEAD="$hard"; said; }

conflicted
resolve one; MORE=$conflict round; first=$(waits conflict "$(r rev-parse HEAD)" "[]" 0 && echo yes); said; moves second
resolve two; MORE=$conflict round; second=$(waits conflict "$(r rev-parse HEAD)" "[]" 0 && echo yes); said; moves third
resolve three; MORE=$conflict round; third=$(waits conflict "$(r rev-parse HEAD)" "[]" 0 && echo yes); said; moves fourth
resolve four; round
check "conflict after conflict: none takes the label off, and none counts as an attempt" '[ "$first $second $third" = "yes yes yes" ] && merged "$(r rev-parse HEAD)"'

from "$easy"; renew; pr "$easy" > "$T/pr"; echo "$red" > "$T/runs"; merge HEAD="$easy"; said
put app.txt 1 try work; round; said
put app.txt 1 again work; round
check "red, and red after two fixes: the label goes off" 'untouched && stopped "That is after 2 fixes"'
r update-ref refs/remotes/origin/main "$base"; from "$hard"; renew; pr "$hard" > "$T/pr"; echo "$red" > "$T/runs"; merge HEAD="$hard"; said
put app.txt try 2 3; MORE=$conflict round; said
check "a conflict after a fix of a red check: what was red is kept, without an attempt" 'waits conflict "$(r rev-parse HEAD)" "[\"check\"]" 0'
resolve one; round; said
check "still red after the conflict: that is the first failed fix" 'waits checks "$(r rev-parse HEAD)" "[\"check\"]" 1'
put app.txt two 2 3; round
check "and the next one is the last" 'untouched && stopped "That is after 2 fixes"'

conflicted
resolve both; put new.txt more; YES=false round
check "more than the conflict needs: that part is reviewed, then it is merged" '[ $reviewed = true ] && merged "$(r rev-parse HEAD)"'
conflicted
resolve both; put new.txt more; YES=false FOUND=2 round
check "the review of that part leaves a finding open: the label goes off" '[ $reviewed = true ] && untouched && stopped "findings of the review are open"'
conflicted
resolve both; put new.txt more; YES=false MORE=$conflict round; said
check "a conflict right after that review: the merge waits again" '[ $reviewed = true ] && waits conflict "$(r rev-parse HEAD)" "[]" 0'
moves again; resolve again; put new.txt even more; YES=false round
check "more than the conflict needs a second time: no review, and the label goes off" '[ $reviewed = false ] && untouched && stopped "has been used"'
from "$easy"; renew; pr "$easy" > "$T/pr"; echo "$red" > "$T/runs"; merge HEAD="$easy"; said; echo "$green" > "$T/runs"
put app.txt 1 fixed work; put new.txt more; YES=false round
check "more than a red check needs: no review, and the label goes off" '[ $reviewed = false ] && untouched && stopped "may do more"'
conflicted
resolve both; put .github/workflows/ci.yml off; YES=false round
check "a changed workflow with the conflict: no review, and the label goes off" '[ $reviewed = false ] && untouched && stopped ".github/workflows/ci.yml"'

# review-range.sh, in another checkout: the review sees the same as merge-gate.sh, though the tree is new there.
conflicted
resolve both; put new.txt more; new=$(save); r push -q "$T/origin.git" 2> /dev/null; git clone -q "$repo" "$T/clone"
git -C "$T/clone" update-ref refs/remotes/origin/main "$(r rev-parse refs/remotes/origin/main)"
out=$(cd "$T/clone" && STATE="$(jq -nc --arg head "$hard" '{head: $head}')" HEAD="$new" BASE=main REMOTE_URL="$repo" bash "$here/review-range.sh")
check "the range of that review: only what was changed by hand" '[ "$(git -C "$T/clone" diff --name-only $(get range) | xargs)" = "app.txt new.txt" ] && git -C "$T/clone" diff $(get range) -- app.txt | grep "^-<<<<<<<" > /dev/null'
out=$(cd "$T/clone" && STATE="$(jq -nc --arg head "$c" '{head: $head}')" HEAD="$new" BASE=main REMOTE_URL="$T/none" bash "$here/review-range.sh" 2> /dev/null); code=$?
check "without the old commit there is no range, and the review fails" '[ $code -ne 0 ] && [ -z "$out" ]'

check "the token is never shown" '! grep -q writer "$T/comment" "$T/log" "$T/summary"'

finish "merge gate"
