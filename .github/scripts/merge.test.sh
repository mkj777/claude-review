#!/usr/bin/env bash
# Tests when a pull request is merged and when not, where a push starts nothing.
. "$(dirname "$0")/merge-stub.test.sh"

fresh; merge
check "no findings, all green: merged at the reviewed commit" 'merged "$a"'
fresh; pr "$a" '{"labels":[]}' > "$T/pr"; merge
check "without the label nothing is merged or said" silent
fresh; pr "$a" '{"draft":true}' > "$T/pr"; merge
check "a draft is not merged and keeps its label" silent
fresh; pr "$a" '{"state":"closed"}' > "$T/pr"; merge
check "a closed pull request: nothing" silent
fresh; pr "$a" '{"labels":[{"name":"auto-merge"},{"name":"review-again"}]}' > "$T/pr"; merge
check "another review is asked for: this run leaves the merge to it" silent

fresh; pr "$b" > "$T/pr"; merge "${fixed[@]}"
check "findings settled by the fixer: merged at the commit it pushed" 'merged "$b"'
fresh; pr "$b" > "$T/pr"; merge "${fixed[@]}" VERDICT=open
check "a finding is left open: not merged" 'untouched && stopped "findings of the review are open"'
fresh; pr "$b" > "$T/pr"; merge "${fixed[@]}" VERDICT=beyond
check "the fixer names something to look at first: not merged" 'untouched && stopped "something to look at first" && stopped "Look at this before the merge"'
fresh; pr "$b" > "$T/pr"; merge "${fixed[@]}" VERDICT=
check "no verdict: not merged" 'untouched && stopped "findings of the review are open"'
for push in failure cancelled skipped; do
  fresh; merge COUNT=2 PUSH=$push
  check "findings, the push ended as $push: not merged" 'untouched && stopped "findings of the review are open"'
done
fresh; merge COUNT=1 HAS_FIXER=false
check "findings and no fixer: not merged" 'untouched && stopped "there is no fixer"'
for review in failure cancelled skipped; do
  fresh; merge REVIEW=$review PUBLISH=skipped COUNT=
  check "the review ended as $review: not merged" 'untouched && stopped "the review did not run through"'
done
fresh; merge PUBLISH=failure COUNT=
check "the review was not published: not merged" 'untouched && stopped "the review did not run through"'
fresh; merge COUNT=
check "the number of findings is unknown: not merged" 'untouched && stopped "findings of the review are open"'
fresh; merge FIXER=
check "no FIXER_TOKEN: not merged" 'untouched && stopped "FIXER_TOKEN is not set"'
fresh; merge MERGE=true REVIEW=skipped PUBLISH=skipped COUNT=
check "the user decided after the review: merged as it is" 'merged "$a"'

fresh; printf '%s\n' "$waiting" "$waiting" "$green" > "$T/runs"; merge
check "checks are running: merged only when they are done" 'merged "$a" && [ "$(took)" -ge 80 ]'
fresh; runs "$own" "$(job check completed success)" "$(job "e2e @x" completed failure)" > "$T/runs"; merge
check "a red check, required or not: not merged, and it is named without a mention" 'untouched && stopped "- e2e @" && ! grep -q "e2e @x" "$T/comment"'
for end in cancelled timed_out action_required startup_failure stale; do
  fresh; runs "$(job check completed $end)" > "$T/runs"; merge
  check "a check ended as $end: not merged" 'untouched && stopped "- check"'
done
fresh; runs "$(job check completed cancelled 1)" "$(job check completed success 2)" > "$T/runs"; merge
check "a check that ran twice counts with its last run: green" 'merged "$a"'
fresh; runs "$(job check completed success 1)" "$(job check completed failure 2)" > "$T/runs"; merge
check "a check that ran twice counts with its last run: red" 'untouched && stopped "- check"'
# As on 2026-12-23: the label started the CI again, which cancelled the run before it. The checks of the new run appear one after another, the gate last.
old=("$(job rust completed cancelled 1)" "$(job gate completed failure 2)" "$(job check completed success 3)")
plan=$(job plan completed success 4)
fresh; {
  runs "${old[@]}" "$(job plan in_progress "" 4)"
  runs "${old[@]}" "$plan"
  runs "${old[@]}" "$plan" "$(job rust in_progress "" 5)" "$(job check in_progress "" 6)"
  runs "${old[@]}" "$plan" "$(job rust completed success 5)" "$(job check completed success 6)"
  runs "${old[@]}" "$plan" "$(job rust completed success 5)" "$(job check completed success 6)" "$(job gate completed success 7)"
} > "$T/runs"; merge
check "a new run cancelled the one before: its checks are waited for" 'merged "$a"'
fresh; { runs "$(job one completed failure 1)" "$(job two in_progress "" 2)"; runs "$(job one completed failure 1)" "$(job two completed failure 2)"; } > "$T/runs"; merge
check "a red check while others still run: not merged once they are done, and all red ones are named" 'untouched && stopped "- one" && stopped "- two"'
first=$(runs "$(job plan in_progress "" 1)") plan=$(job plan completed success 1)
fresh; { for _ in {1..6}; do echo "$first"; done; runs "$plan"; runs "$plan" "$(job test in_progress "" 2)"; runs "$plan" "$(job test completed failure 2)"; } > "$T/runs"; merge
check "a long first job is green before the next ones appear: not merged until they are done" 'untouched && stopped "- test"'
fresh; runs "$(job rust completed cancelled 1)" > "$T/runs"; merge
check "cancelled and nothing new comes: not merged after a while" 'untouched && stopped "- rust" && [ "$(took)" -ge 60 ]'
fresh; runs "$(job "review / start" completed failure)" "$(job check completed success)" > "$T/runs"; merge
check "an old failed run of the review does not count" 'merged "$a"'
fresh; echo '{"statuses":[{"context":"Vercel","state":"failure"}]}' > "$T/statuses"; merge
check "a red status: not merged" 'untouched && stopped "- Vercel"'
fresh; printf '%s\n' '{"statuses":[{"context":"Vercel","state":"pending"}]}' '{"statuses":[{"context":"Vercel","state":"success"}]}' > "$T/statuses"; merge
check "a status that is pending is waited for" 'merged "$a" && [ "$(took)" -ge 60 ]'
fresh; echo '{"statuses":[{"context":"review / settled","state":"pending"}]}' > "$T/statuses"; merge
check "the merge does not wait for the lock as for a check" 'merged "$a"'
fresh; echo "$waiting" > "$T/runs"; STUB_TICK=900 merge
check "checks that never end: not merged, and they are named" 'untouched && stopped "not all green" && stopped "- check"'
fresh; echo 'Resource not accessible by integration (HTTP 403)' > "$T/runs"; merge
check "the checks may not be read: not merged, and the missing permission is named" 'untouched && stopped "checks: read"'
fresh; printf '%s\n' 'Server Error (HTTP 502)' "$green" > "$T/runs"; merge
check "an outage while reading the checks is waited out" 'merged "$a"'
fresh; merge
check "green right away: still looked at for a while, as checks appear late" 'merged "$a" && [ "$(took)" -ge 60 ] && [ "$(grep -c check-runs "$T/calls")" -ge 2 ]'

fresh; pr "$b" > "$T/pr"; merge
check "someone pushed in the meantime: not merged" 'untouched && stopped "commits were pushed"'
fresh; { pr "$a"; pr "$a"; pr "$b"; } > "$T/pr"; merge "${fixed[@]}"
check "GitHub still names the old commit after the push: waited for" 'merged "$b"'
fresh; { pr "$a"; pr "$a"; pr "$a" '{"labels":[]}'; } > "$T/pr"; echo "$waiting" > "$T/runs"; merge
check "the label is taken off while waiting: nothing is merged or said" silent
fresh; pr "$a" '{"mergeable":false,"mergeable_state":"dirty"}' > "$T/pr"; merge
check "a conflict: not merged" 'untouched && stopped "conflicts"'
fresh; { pr "$a" "$behind"; pr "$a" "$behind"; pr "$c"; } > "$T/pr"; merge
check "behind the base branch: updated with the fixer's token, then merged at the new commit" 'merged "$c" && grep -q "^writer api -X POST repos/o/r/merges -f base=feat/x -f head=main" "$T/calls"'
check "the new commit is not locked: its own run waits for this one" 'marked success "$c"'
fresh; pr "$a" "$behind" > "$T/pr"; echo 'Merge conflict (HTTP 409)' > "$T/update"; merge
check "behind and not to be updated: not merged" 'stopped "conflicts"'

fresh; printf '%s\n' 'Required status check "check" is expected. (HTTP 405)' ok > "$T/merge"; merge
check "GitHub still waits for a required check: tried again" 'merged "$a" && [ "$(grep -c "/merge " "$T/calls")" = 2 ]'
fresh; { printf 'Repository rule violations found\\n\\nRequired status check "review / settled" is expected. (HTTP 405)\n'; echo ok; } > "$T/merge"; merge
check "the same if a ruleset requires it, where GitHub names the check in a later line" 'merged "$a" && [ "$(grep -c "/merge " "$T/calls")" = 2 ]'
fresh; echo 'Resource not accessible by personal access token (HTTP 403)' > "$T/merge"; merge
check "GitHub refuses the merge: said once, with its words" 'stopped "GitHub refused. It says: Resource not accessible" && [ "$(grep -c "/merge " "$T/calls")" = 1 ]'
fresh; echo 'Required status check "check" is expected. (HTTP 405)' > "$T/merge"; STUB_TICK=900 merge
check "a required check never comes: not merged, with the words of GitHub" 'stopped "GitHub says: Required status check"'
fresh; echo 'refusing to allow a Personal Access Token to create or update workflow `.github/workflows/ci.yml` without `workflow` scope (HTTP 403)' > "$T/merge"; merge
check "it changes a workflow: the comment says to merge by hand, and not to set the label again" 'stopped "it changes a workflow" && stopped "merge it by hand" && ! grep -q "Setting the label" "$T/comment"'
check "a final no is there for programs too" 'grep -qxF "<!-- claude-review-merge {\"state\":\"stopped\"} -->" "$T/comment"'

check "the token is never shown" '! grep -q writer "$T/comment" "$T/log" "$T/summary"'

finish "merge"
