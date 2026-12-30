#!/usr/bin/env bash
# Tests what happens after a red check or a conflict where a push starts the workflow: what the merge waits for, and what a push does then.
. "$(dirname "$0")/merge-stub.test.sh"

renew; echo "$red" > "$T/runs"; merge
check "a red check: the merge waits for a fix, says until when, and how to end that" 'waits checks "$a" "[\"check\"]" 0 && grep -qF -- "- check" "$T/comment" && grep -q "until 2027-01-16 08:0. UTC and with 2 of 2" "$T/comment" && grep -q "Taking the label off ends that" "$T/comment"'
renew; runs "$(job 'x --> @y `z' completed failure)" > "$T/runs"; merge
check "the name of a check cannot end the line for programs" 'waits checks "$a" "[\"x -- y z\"]" 0'
renew; pr "$a" "$conflict" > "$T/pr"; merge
check "a conflict: the merge waits for a fix, without a deadline or attempts" 'waits conflict "$a" "[]" 0 && [ "$(state | jq .left)" = 86400 ] && ! grep -q "until\|attempts left" <<< "$(grep -v "^<!--" "$T/comment")"'
renew; pr "$a" "$behind" > "$T/pr"; echo 'Merge conflict (HTTP 409)' > "$T/update"; merge
check "a conflict that only shows when the branch is updated: the same" '! grep -q DELETE "$T/calls" && [ "$(state | jq -r .for)" = conflict ]'
renew; pr "$b" > "$T/pr"; echo "$red" > "$T/runs"; merge "${fixed[@]}"
check "red after the fixer: what counts is the commit the fixer pushed" 'waits checks "$b" "[\"check\"]" 0'
renew; { pr "$a"; pr "$a"; pr "$b"; } > "$T/pr"; echo "$waiting" > "$T/runs"; merge
check "a push while the merge waits for checks: its own run decides whether it is a fix" 'waits push "$a" "[]" 0'
for review in failure cancelled skipped; do
  renew; merge REVIEW=$review PUBLISH=skipped COUNT=
  check "the review ended as $review: the label still goes off" 'untouched && stopped "the review did not run through"'
done
for verdict in open beyond; do
  renew; pr "$b" > "$T/pr"; merge "${fixed[@]}" VERDICT=$verdict
  check "the fixer ended as $verdict: the label still goes off" 'untouched && stopped "Not merged: "'
done
renew; echo "$waiting" > "$T/runs"; STUB_TICK=900 merge
check "checks that never end: the label still goes off" 'untouched && stopped "not all green"'

# follow TRIES [NAME=VALUE...]: the run after a push of $b, when $a had a red check and TRIES fixes failed before.
follow() {
  local waited
  waited=$(jq -nc --arg head "$a" --argjson tries "$1" --argjson until "$((begin + 5000))" '{state: "waiting", for: "checks", head: $head, checks: ["check"], tries: $tries, until: $until}')
  shift
  merge REVIEW=skipped PUBLISH=skipped COUNT= HAS_FIXER= FOLLOW=true STATE="$waited" HEAD="$b" JUDGE=success ASK=true ANSWER='{"only_fix":true,"reason":"It fixes the check."}' "$@"
}
pushed() { renew; pr "$b" > "$T/pr"; }
pushed; follow 0
check "a push that only fixes the check: merged at that commit" 'merged "$b"'
pushed; printf '%s\n' "$waiting" "$waiting" "$green" > "$T/runs"; follow 1
check "its checks are waited for" 'merged "$b" && [ "$(took)" -ge 80 ]'
pushed; follow 0 ASK=false ANSWER=
check "nothing was changed by hand, only the base branch came in: merged without asking the model" 'merged "$b"'
pushed; follow 0 ANSWER='{"only_fix":false,"reason":"It adds <!-- x --> a page for @someone."}'
check "it does more: not merged, with the reason, cleaned" 'untouched && stopped "may do more than fix what was broken. It adds" && ! grep -q "@someone\|<!-- x" "$T/comment"'
pushed; follow 0 ANSWER='{"only_fix":false,"reason":"See sk-ant-1234"}'
check "a reason with a token is not shown" 'untouched && stopped "No reason was given" && ! grep -q sk-ant "$T/comment"'
for answer in "" null '{}' '{"only_fix":"true"}' 'yes'; do
  pushed; follow 0 ANSWER="$answer"
  check "the answer '$answer' is no yes: not merged" 'untouched && stopped "may do more"'
done
pushed; follow 0 REFUSED="the new commits skip a test." ASK= ANSWER=
check "refused before the model: not merged, with the reason" 'untouched && stopped "the new commits skip a test."'
for judge in failure cancelled skipped; do
  pushed; follow 0 JUDGE=$judge
  check "the judge ended as $judge: not merged" 'untouched && stopped "could not be checked"'
done
pushed; follow 0 FOLLOW=late JUDGE=skipped
check "the time is over: not merged, and the label goes off" 'untouched && stopped "the time for a fix is over"'
pushed; follow 0 FOLLOW=failed JUDGE=skipped STATE=
check "what the merge waits for is unknown: not merged" 'untouched && stopped "could not be read"'
pushed; echo "$red" > "$T/runs"; follow 0
check "still red after the first fix: waits for another one, and the time does not start again" 'waits checks "$b" "[\"check\"]" 1 && [ "$(state | jq .until)" = "$((begin + 5000))" ]'
pushed; echo "$red" > "$T/runs"; follow 1
check "still red after the second fix: that was the last one" 'untouched && stopped "That is after 2 fixes" && stopped "- check"'
pushed; pr "$b" "$conflict" > "$T/pr"; follow 0
check "a conflict after the fix: waits again, and nobody knows yet whether the check is fixed" 'waits conflict "$b" "[\"check\"]" 0 && [ "$(state | jq .left)" -le 5000 ] && [ "$(state | jq .left)" -gt 4900 ]'
# conflicts CHECKS LEFT [NAME=VALUE...]: the same when $a had a conflict, long ago.
conflicts() { follow 0 STATE="$(jq -nc --arg head "$a" --argjson checks "$1" --argjson left "$2" --argjson until "$((begin - 90000))" '{state: "waiting", for: "conflict", head: $head, checks: $checks, tries: 0, until: $until} + if $left then {left: $left} else {} end')" "${@:3}"; }
pushed; echo "$red" > "$T/runs"; conflicts '["check"]' 5000
check "red after a conflict: only the time before the conflict counts" 'waits checks "$b" "[\"check\"]" 1 && [ "$(state | jq .until)" = $((begin + 5000)) ]'
pushed; echo "$red" > "$T/runs"; conflicts '[]' null
check "red for the first time after a conflict: no attempt, and a whole day for the fix" 'waits checks "$b" "[\"check\"]" 0 && [ "$(state | jq .until)" -ge $((begin + 86400)) ]'
pushed; echo "$red" > "$T/runs"; conflicts '["check"]' 30 ANSWER='{"only_fix":true}'
check "red after a conflict, and the time from before it ran out: not merged" 'untouched && stopped "The time for a fix is over"'
pushed; runs "$own" "$(job check completed success)" "$(job other in_progress "")" > "$T/runs"; { pr "$b"; pr "$b"; pr "$b"; pr "$b" "$conflict"; } > "$T/pr"; follow 0
check "a conflict after the check became green: it does not count as red any more" 'waits conflict "$b" "[]" 0'
renew; { pr "$a"; pr "$c" "$conflict"; } > "$T/pr"; merge
check "a push with a conflict during the merge: GitHub starts no run for it, so the merge waits for the solution" 'waits conflict "$a" "[]" 0'
pushed; echo "$red" > "$T/runs"; follow 0 STATE="$(jq -nc --arg head "$a" --argjson until "$((begin + 30))" '{state: "waiting", for: "checks", head: $head, checks: ["check"], tries: 0, until: $until}')"
check "red, and the time ran out meanwhile: not merged" 'untouched && stopped "The time for a fix is over"'
pushed; runs "$own" "$(job other completed success)" > "$T/runs"; follow 0
check "the red check does not run any more: not merged" 'untouched && stopped "did not run on" && stopped "- check"'
renew; pr "$c" > "$T/pr"; follow 0 ANSWER='{"only_fix":false,"reason":"x"}'
check "another push came meanwhile: its own run decides, and nothing is said" silent
renew; { pr "$b"; pr "$b"; pr "$c"; } > "$T/pr"; echo "$waiting" > "$T/runs"; follow 0
check "another push while its checks run: the same" silent
pushed; pr "$b" '{"labels":[]}' > "$T/pr"; follow 0
check "the label is off: nothing is merged or said" silent

# GitHub starts no run for a push with a conflict, so the run before it has to say what the merge waits for.
renew; pr "$c" "$conflict" > "$T/pr"; follow 1
check "a newer push with a conflict: the merge waits for its solution, and all commits since the red check are looked at then" 'waits conflict "$a" "[\"check\"]" 1'
renew; pr "$c" "$conflict" > "$T/pr"; follow 1 FOLLOW=newer JUDGE=skipped
check "the same if the newer push was there from the start" 'waits conflict "$a" "[\"check\"]" 1'
renew; { pr "$c" '{"mergeable":null}'; pr "$c" '{"mergeable":null}'; pr "$c" "$conflict"; } > "$T/pr"; follow 0 FOLLOW=newer JUDGE=skipped
check "GitHub does not know yet whether the newer push has a conflict: waited for" 'waits conflict "$a" "[\"check\"]" 0'
renew; { pr "$b"; pr "$b"; pr "$b"; pr "$b"; pr "$b"; pr "$c" '{"mergeable":null}'; pr "$c" "$conflict"; } > "$T/pr"; echo "$waiting" > "$T/runs"; follow 0
check "the same while its checks run" 'waits conflict "$b" "[\"check\"]" 0'
renew; pr "$c" > "$T/pr"; follow 0 FOLLOW=newer JUDGE=skipped
check "a newer push without a conflict has its own run: nothing is said" silent

# A check that turned red next to the conflict, so nobody waited for it.
another=$(runs "$own" "$(job other completed success)")
pushed; echo "$another" > "$T/runs"; conflicts '[]' 5000 RED='["check"]'
check "red during a conflict, and it does not run after it: not merged" 'untouched && stopped "did not run on" && stopped "- check"'
pushed; echo "$red" > "$T/runs"; conflicts '[]' 5000 RED='["check"]'
check "red during a conflict and after it: no attempt yet" 'waits checks "$b" "[\"check\"]" 0'
pushed; pr "$b" "$conflict" > "$T/pr"; conflicts '[]' 5000 RED='["check"]'
check "red during a conflict, then the next conflict: it is kept, but not as an attempt" 'waits conflict "$b" "[]" 0 && [ "$(state | jq -c .open)" = "[\"check\"]" ]'
kept=$(state); pushed; echo "$another" > "$T/runs"; follow 0 STATE="$kept"
check "and it still has to run" 'untouched && stopped "did not run on" && stopped "- check"'

# The push resolved a conflict and did more, and that was reviewed.
rest=(REVIEW=success PUBLISH=success PART=true ANSWER='{"only_fix":false,"reason":"It adds a page."}')
pushed; conflicts '[]' 5000 "${rest[@]}" COUNT=0
check "the review of the rest has no findings: merged" 'merged "$b"'
pushed; pr "$c" > "$T/pr"; conflicts '[]' 5000 "${rest[@]}" COUNT=1 HAS_FIXER=true PUSH=success PUSHED="$c" VERDICT=settled
check "its findings are settled: merged at the commit the fixer pushed" 'merged "$c"'
pushed; conflicts '[]' 5000 "${rest[@]}" COUNT=1 HAS_FIXER=true PUSH=success PUSHED="$c" VERDICT=open
check "a finding stays open: not merged" 'untouched && stopped "findings of the review are open"'
pushed; conflicts '[]' 5000 "${rest[@]}" REVIEW=failure PUBLISH=skipped
check "that review failed: not merged" 'untouched && stopped "the review did not run through"'
renew; pr "$c" > "$T/pr"; conflicts '[]' 5000 "${rest[@]}" COUNT=0
check "another push during that review: its own run looks only at what is new" 'waits push "$b" "[]" 0'
pushed; conflicts '[]' 5000 PART=used ANSWER='{"only_fix":false,"reason":"It adds a page."}'
check "there was such a review before: not merged, and the comment says so" 'untouched && stopped "It adds a page. The one review for what comes with a conflict has been used."'

# What a run does that starts while a merge waits, at the commit $a.
renew; echo "$red" > "$T/runs"; merge; said; pr "$b" > "$T/pr"
start PUSHED=true SEEN="$b" NOW="$begin"
check "start: a push while the merge waits is followed, and no review runs" '[ "$(get follow) $(get head) $(get run) $(get part) $(get agents)" = "true $b false true 0" ]'
start PUSHED=true SEEN="$b" NOW=$((begin + 90000))
check "start: after a day it is too late" '[ "$(get follow)" = late ]'
{ review "$a" 07:00; review "$a" 07:30 "$part"; } | jq -s . > "$T/reviews"; start PUSHED=true SEEN="$b" NOW="$begin"
check "start: there was a review of what came with a conflict: no second one" '[ "$(get follow) $(get part)" = "true used" ]'
start PUSHED=true SEEN="$c" NOW="$begin"
check "start: a newer push has its own run, or a conflict: merge.sh finds out" '[ "$(get follow) $(get run)" = "newer false" ]'
{ pr "$a"; pr "$a"; pr "$b"; } > "$T/pr"; start PUSHED=true SEEN="$b" NOW="$begin"
check "start: GitHub still names the commit before the push: waited for" '[ "$(get follow)" = true ]'
pr "$a" > "$T/pr"; start PUSHED=true SEEN="$a" NOW="$begin"
check "start: the push of the fixer, whose checks were waited for already, is no fix" '[ "$out" = run=false ]'
SET=auto-merge start SEEN="$a" AT=2027-01-15T08:00:00Z
check "start: the label was set before the merge began to wait: nothing to add" '[ "$out" = run=false ]'
pr "$b" > "$T/pr"; SET=auto-merge start SEEN="$a" AT=2027-01-15T08:00:00Z
check "start: the same if the fixer pushed since" '[ "$out" = run=false ]'
SET=auto-merge start SEEN="$b" AT=2027-01-15T08:00:00Z
check "start: the label was set at a newer commit than the one that waits: the user decided on that" '[ "$(get merge) $(get head)" = "true $b" ]'
pr "$a" > "$T/pr"; SET=auto-merge start SEEN="$a" AT=2027-01-15T09:00:00Z
check "start: the label is set again: the user decided on it as it is" '[ "$(get merge) $(get head)" = "true $a" ]'
pr "$b" '{"labels":[]}' > "$T/pr"; start PUSHED=true SEEN="$b" NOW="$begin"
check "start: a push without the label does nothing" '[ "$out" = run=false ]'
pr "$b" > "$T/pr"; said someone; start PUSHED=true SEEN="$b" NOW="$begin"
check "start: only a comment of the workflow itself counts" '[ "$out" = run=false ]'
fresh; echo "$red" > "$T/runs"; merge; said; pr "$b" > "$T/pr"; start PUSHED=true SEEN="$b" NOW="$begin"
check "start: after a final no, a push does nothing" '[ "$out" = run=false ]'

# GitHub starts nothing while there is a conflict, so the first run is the one of the push that resolves it.
quiet() { renew; pr "$b" > "$T/pr"; echo '[]' > "$T/reviews"; }
pushes() { start PUSHED=true SEEN="$b" NOW="$begin"; }
quiet; pushes
check "start: ready with a conflict: the push that resolves it starts the first review, with its usual size" '[ "$(get run) $(get head) $(get size) $(get agents) $(get follow)" = "true $b normal 3 " ]'
quiet; label 06:00 reader | jq -s . > "$T/events"; pushes
check "start: the label was set by someone without write access: no review" '[ "$out" = run=false ]'
quiet; pr "$b" '{"draft":true}' > "$T/pr"; pushes
check "start: a draft gets no review" '[ "$out" = run=false ]'
quiet; pr "$b" '{"labels":[]}' > "$T/pr"; pushes
check "start: without the label a push starts no review" '[ "$out" = run=false ]'
quiet; echo '[]' > "$T/events"; pushes
check "start: nobody knows who set the label: no review" '[ "$out" = run=false ]'
quiet; echo x > "$T/comment"; echo '<!-- claude-review-merge {"state":"stopped"} -->' >> "$T/comment"; said; pushes
check "start: the review failed and said so: a push starts no other" '[ "$out" = run=false ]'
label 09:00 | jq -s . > "$T/events"; pushes
check "start: the label was set again since: it does" '[ "$(get run)" = true ]'
quiet; review "$a" 07:00 | jq -s . > "$T/reviews"; pushes
check "start: reviewed after the label was set: the merge had its say, so nothing" '[ "$out" = run=false ]'
label 08:00 | jq -s . > "$T/events"; pushes
check "start: reviewed, then the label with a conflict: what came since the review is looked at, no second review" '[ "$(get follow) $(get run) $(get state | jq -r "[.for, .head] | join(\" \")")" = "true false conflict $a" ]'
{ label 06:00; echo '{"event":"ready_for_review","actor":{"login":"someone"},"created_at":"2027-01-15T08:00:00Z"}'; } | jq -s . > "$T/events"; pushes
check "start: the same if it became ready again with the label" '[ "$(get follow)" = true ]'
quiet; review "$a" 07:00 | jq -s . > "$T/reviews"; echo "<!-- claude-review-merge $(jq -nc --arg head "$c" '{state: "waiting", for: "checks", head: $head, checks: ["check"], tries: 1, until: 5}') -->" > "$T/comment"; said; pushes
check "start: the merge waits, and nobody set the label again: attempts and deadline stay" '[ "$(get follow) $(get state | jq .tries)" = "late 1" ]'
label 09:00 | jq -s . > "$T/events"; pushes
check "start: the label was set again with a conflict: attempts and deadline start again, from the commit that waited" '[ "$(get follow) $(get state | jq -r "[.for, .head, .tries, (.checks | length)] | join(\" \")")" = "true conflict $c 0 0" ]'
label 09:00 reader | jq -s . > "$T/events"; pushes
check "start: not if it was set by someone without write access" '[ "$(get follow) $(get state | jq .tries)" = "late 1" ]'
check "the token is never shown" '! grep -q writer "$T/comment" "$T/log" "$T/summary"'

finish "merge follow"
