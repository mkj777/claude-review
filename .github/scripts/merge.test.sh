#!/usr/bin/env bash
# Tests when a pull request is merged and when not, without GitHub: `gh` is a stub.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); cat "$T/log" 2> /dev/null; fi; }

a=$(printf 'a%.0s' {1..40}) b=$(printf 'b%.0s' {1..40}) c=$(printf 'c%.0s' {1..40})
mkdir "$T/bin"
# next NAME: the next line of the file NAME; its last line stays.
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
cd "$STUB_DIR" || exit 1
next() { local line; line=$(head -n 1 "$1"); [ "$(wc -l < "$1")" -gt 1 ] && sed -i 1d "$1"; printf '%s\n' "$line"; }
jqs() { while [ $# -gt 0 ]; do [ "$1" = --jq ] && { jq -c "$2"; return; }; shift; done; cat; }
echo "${GH_TOKEN:-} $*" >> calls
case "$*" in
  "pr comment"*) while [ $# -gt 0 ]; do [ "$1" = --body ] && printf '%s\n' "$2" > comment; shift; done ;;
  *DELETE*"/labels/auto-merge") ;;
  *"/pulls/7/merge "*) line=$(next merge); [ "$line" = ok ] || { printf '{"message":"x"}gh: %s\n' "$line" >&2; exit 1; } ;;
  *"POST repos/o/r/merges"*) line=$(next update); case "$line" in *HTTP*) echo "gh: $line" >&2; exit 1 ;; *) echo "$line" ;; esac ;;
  *"/check-runs"*) line=$(next runs); case "$line" in *HTTP*) echo "gh: $line" >&2; exit 1 ;; *) jqs "$@" <<< "$line" ;; esac ;;
  *"/status?"*) next statuses | jqs "$@" ;;
  *"/pulls/7") next pr ;;
esac
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" STUB_DIR="$T" GITHUB_REPOSITORY=o/r PR=7 LABEL=review-again MERGE_LABEL=auto-merge NAP=0.05 GITHUB_STEP_SUMMARY="$T/summary"

pr() { jq -nc --arg head "$1" --argjson more "${2:-{\}}" '{state: "open", draft: false, mergeable: true, mergeable_state: "clean", labels: [{name: "auto-merge"}], head: {sha: $head, ref: "feat/x"}, base: {ref: "main"}} * $more'; }
# job NAME STATUS CONCLUSION [ID]
job() { jq -nc --arg n "$1" --arg s "$2" --arg c "$3" --argjson id "${4:-1}" '{id: $id, name: $n, status: $s, conclusion: (if $c == "" then null else $c end)}'; }
runs() { jq -sc '{check_runs: .}' <<< "$*"; }
own=$(job "review / merge" in_progress "")
green=$(runs "$own" "$(job check completed success)" "$(job other completed skipped)")
waiting=$(runs "$own" "$(job check in_progress "")")

# merge [NAME=VALUE...]: one run. The files pr, runs, statuses, merge and update hold what GitHub answers, one line per call.
fresh() { rm -f "$T"/{calls,comment,summary}; pr "$a" > "$T/pr"; echo "$green" > "$T/runs"; echo '{"statuses":[]}' > "$T/statuses"; echo ok > "$T/merge"; echo "{\"sha\":\"$c\"}" > "$T/update"; }
merge() {
  env GH_TOKEN=reader FIXER=writer MERGE= HEAD="$a" REVIEW=success PUBLISH=success PUSH=skipped COUNT=0 HAS_FIXER=true PUSHED= VERDICT= SETTLE=0 WAIT=20 "$@" \
    bash "$here/merge.sh" > "$T/log" 2>&1
}
merged() { grep -q "^writer api -X PUT repos/o/r/pulls/7/merge -f sha=$1 -f merge_method=merge" "$T/calls" && [ ! -e "$T/comment" ]; }
untouched() { ! grep -q '/merge ' "$T/calls" && ! grep -q 'POST' "$T/calls"; }
# stopped TEXT: not merged, the label is off, and the comment says why.
stopped() { ! grep -q ' already\|^Merged' "$T/log" && grep -q "DELETE repos/o/r/issues/7/labels/auto-merge" "$T/calls" && grep -qF -- "$1" "$T/comment"; }
silent() { untouched && [ ! -e "$T/comment" ] && ! grep -q DELETE "$T/calls"; }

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

fixed=(COUNT=2 PUSH=success PUSHED="$b" VERDICT=settled)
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
check "checks are running: merged only when they are done" 'merged "$a" && [ "$(grep -c check-runs "$T/calls")" = 3 ]'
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
} > "$T/runs"; merge SETTLE=3
check "a new run cancelled the one before: its checks are waited for" 'merged "$a"'
fresh; { runs "$(job one completed failure 1)" "$(job two in_progress "" 2)"; runs "$(job one completed failure 1)" "$(job two completed failure 2)"; } > "$T/runs"; merge
check "a red check while others still run: not merged once they are done, and all red ones are named" 'untouched && stopped "- one" && stopped "- two"'
first=$(runs "$(job plan in_progress "" 1)") plan=$(job plan completed success 1)
fresh; { for _ in {1..40}; do echo "$first"; done; runs "$plan"; runs "$plan" "$(job test in_progress "" 2)"; runs "$plan" "$(job test completed failure 2)"; } > "$T/runs"; merge SETTLE=2 NAP=0.1
check "a long first job is green before the next ones appear: not merged until they are done" 'untouched && stopped "- test"'
fresh; runs "$(job rust completed cancelled 1)" > "$T/runs"; SECONDS=0; merge SETTLE=2
check "cancelled and nothing new comes: not merged after a while" 'untouched && stopped "- rust" && [ "$SECONDS" -ge 1 ]'
fresh; runs "$(job "review / start" completed failure)" "$(job check completed success)" > "$T/runs"; merge
check "an old failed run of the review does not count" 'merged "$a"'
fresh; echo '{"statuses":[{"context":"Vercel","state":"failure"}]}' > "$T/statuses"; merge
check "a red status: not merged" 'untouched && stopped "- Vercel"'
fresh; printf '%s\n' '{"statuses":[{"context":"Vercel","state":"pending"}]}' '{"statuses":[{"context":"Vercel","state":"success"}]}' > "$T/statuses"; merge
check "a status that is pending is waited for" 'merged "$a" && [ "$(grep -c "/status?" "$T/calls")" = 2 ]'
fresh; echo "$waiting" > "$T/runs"; merge WAIT=1
check "checks that never end: not merged, and they are named" 'untouched && stopped "not all green" && stopped "- check"'
fresh; echo 'Resource not accessible by integration (HTTP 403)' > "$T/runs"; merge
check "the checks may not be read: not merged, and the missing permission is named" 'untouched && stopped "checks: read"'
fresh; printf '%s\n' 'Server Error (HTTP 502)' "$green" > "$T/runs"; merge
check "an outage while reading the checks is waited out" 'merged "$a"'
fresh; SECONDS=0; merge SETTLE=2
check "green right away: still looked at for a while, as checks appear late" 'merged "$a" && [ "$SECONDS" -ge 1 ] && [ "$(grep -c check-runs "$T/calls")" -ge 2 ]'

fresh; pr "$b" > "$T/pr"; merge
check "someone pushed in the meantime: not merged" 'untouched && stopped "commits were pushed"'
fresh; { pr "$a"; pr "$a"; pr "$b"; } > "$T/pr"; merge "${fixed[@]}" SETTLE=1
check "GitHub still names the old commit after the push: waited for" 'merged "$b"'
fresh; { pr "$a"; pr "$a"; pr "$a" '{"labels":[]}'; } > "$T/pr"; echo "$waiting" > "$T/runs"; merge
check "the label is taken off while waiting: nothing is merged or said" silent
fresh; pr "$a" '{"mergeable":false,"mergeable_state":"dirty"}' > "$T/pr"; merge
check "a conflict: not merged" 'untouched && stopped "conflicts"'
behind='{"mergeable_state":"behind"}'
fresh; { pr "$a" "$behind"; pr "$a" "$behind"; pr "$c"; } > "$T/pr"; merge
check "behind the base branch: updated with the fixer's token, then merged at the new commit" 'merged "$c" && grep -q "^writer api -X POST repos/o/r/merges -f base=feat/x -f head=main" "$T/calls"'
fresh; pr "$a" "$behind" > "$T/pr"; echo 'Merge conflict (HTTP 409)' > "$T/update"; merge
check "behind and not to be updated: not merged" 'stopped "could not be updated. GitHub says: Merge conflict"'

fresh; printf '%s\n' 'Required status check "check" is expected. (HTTP 405)' ok > "$T/merge"; merge
check "GitHub still waits for a required check: tried again" 'merged "$a" && [ "$(grep -c "/merge " "$T/calls")" = 2 ]'
fresh; echo 'Resource not accessible by personal access token (HTTP 403)' > "$T/merge"; merge
check "GitHub refuses the merge: said once, with its words" 'stopped "GitHub refused. It says: Resource not accessible" && [ "$(grep -c "/merge " "$T/calls")" = 1 ]'
fresh; echo 'Required status check "check" is expected. (HTTP 405)' > "$T/merge"; merge WAIT=1
check "a required check never comes: not merged, with the words of GitHub" 'stopped "GitHub says: Required status check"'
check "the token is never shown" '! grep -q writer "$T/comment" "$T/log" "$T/summary"'

echo
if [ "$fails" -eq 0 ]; then echo "all merge tests passed"; else echo "$fails merge test(s) failed"; exit 1; fi
