# shellcheck shell=bash
# Shared by the tests of the merge, which run at the same time. Sourced, never run.
# They test when a pull request is merged and when not, without GitHub: `gh` is a stub. So are `date` and `sleep`: a wait only moves the clock, so nothing here depends on how fast it runs.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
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
jqs() { while [ $# -gt 0 ]; do [ "$1" = --jq ] && { jq -rc "$2"; return; }; shift; done; cat; }
echo "${GH_TOKEN:-} $*" >> calls
case "$*" in
  "pr comment"*) while [ $# -gt 0 ]; do [ "$1" = --body ] && printf '%s\n' "$2" > comment; shift; done ;;
  *"/issues/7/comments"*) jqs "$@" < comments ;;
  *"/issues/7/events"*) jqs "$@" < events ;;
  *"/pulls/7/reviews"*) jqs "$@" < reviews ;;
  *"/collaborators/reader/permission "*) echo read ;;
  *"/permission "*) echo admin ;;
  *"/contents/.github/workflows/claude-review.yml?ref=main "*) cat caller ;;
  *DELETE*"/labels/auto-merge") ;;
  *"/pulls/7/merge "*) line=$(next merge); [ "$line" = ok ] || { printf '{"message":"x"}gh: %b\n' "$line" >&2; exit 1; } ;;
  *"POST repos/o/r/merges"*) line=$(next update); case "$line" in *HTTP*) echo "gh: $line" >&2; exit 1 ;; *) echo "$line" ;; esac ;;
  *"/check-runs"*) line=$(next runs); case "$line" in *HTTP*) echo "gh: $line" >&2; exit 1 ;; *) jqs "$@" <<< "$line" ;; esac ;;
  *"POST repos/o/r/statuses/"*) line=$(next marks); [ "$line" = ok ] || { echo "gh: $line" >&2; exit 1; } ;;
  *"/status?"*) next statuses | jqs "$@" ;;
  *"/pulls/7" | *"/pulls/7 --jq"*) next pr | jqs "$@" ;;
esac
STUB
# STUB_TICK: how far one wait moves the clock, to get through an hour in a few steps.
printf '#!/usr/bin/env bash\necho $(($(cat "$STUB_DIR/clock") + ${STUB_TICK:-$1})) > "$STUB_DIR/clock"\n' > "$T/bin/sleep"
printf '#!/usr/bin/env bash\nif [ "$*" = +%%s ]; then cat "$STUB_DIR/clock"; else exec /usr/bin/date "$@"; fi\n' > "$T/bin/date"
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" STUB_DIR="$T" GITHUB_REPOSITORY=o/r PR=7 LABEL=review-again MERGE_LABEL=auto-merge WORKFLOW_REF=o/r/.github/workflows/claude-review.yml@refs/pull/7/merge GITHUB_STEP_SUMMARY="$T/summary"

pr() { jq -nc --arg head "$1" --argjson more "${2:-{\}}" '{state: "open", draft: false, mergeable: true, mergeable_state: "clean", labels: [{name: "auto-merge"}], head: {sha: $head, ref: "feat/x"}, base: {ref: "main"}} * $more'; }
# job NAME STATUS CONCLUSION [ID]
job() { jq -nc --arg n "$1" --arg s "$2" --arg c "$3" --argjson id "${4:-1}" '{id: $id, name: $n, status: $s, conclusion: (if $c == "" then null else $c end)}'; }
runs() { jq -sc '{check_runs: .}' <<< "$*"; }
own=$(job "review / merge" in_progress "")
green=$(runs "$own" "$(job check completed success)" "$(job other completed skipped)")
waiting=$(runs "$own" "$(job check in_progress "")")

# review COMMIT TIME [MARKER]: a review of this workflow, and label TIME [LOGIN]: who set the label for the merge, both at that time on 2027-01-15.
review() { jq -nc --arg id "$1" --arg at "2027-01-15T$2:00Z" --arg more "${3:-}" '{user: {login: "github-actions[bot]"}, submitted_at: $at, commit_id: $id, body: ("x\n\n" + $more + "<!-- claude-review -->")}'; }
label() { jq -nc --arg at "2027-01-15T$1:00Z" --arg by "${2:-someone}" '{event: "labeled", label: {name: "auto-merge"}, actor: {login: $by}, created_at: $at}'; }
part='<!-- claude-review-part -->'

begin=1800000000
took() { echo $(($(cat "$T/clock") - begin)); }
# merge [NAME=VALUE...]: one run. The files pr, runs, statuses, merge and update hold what GitHub answers, one line per call.
fresh() { rm -f "$T"/{calls,comment,summary}; pr "$a" > "$T/pr"; echo "$green" > "$T/runs"; echo '{"statuses":[]}' > "$T/statuses"; echo ok > "$T/merge"; echo ok > "$T/marks"; echo '[]' > "$T/comments"; review "$a" 07:00 | jq -s . > "$T/reviews"; label 06:00 | jq -s . > "$T/events"; echo "{\"sha\":\"$c\"}" > "$T/update"; echo "$begin" > "$T/clock"; echo '    types: [ready_for_review, labeled] # not synchronize' > "$T/caller"; }
merge() {
  env GH_TOKEN=reader FIXER=writer MERGE= HEAD="$a" REVIEW=success PUBLISH=success PUSH=skipped COUNT=0 HAS_FIXER=true PUSHED= VERDICT= "$@" \
    bash "$here/merge.sh" > "$T/log" 2>&1
}
merged() { grep -q "^writer api -X PUT repos/o/r/pulls/7/merge -f sha=$1 -f merge_method=merge" "$T/calls" && [ ! -e "$T/comment" ]; }
untouched() { ! grep -q '/merge ' "$T/calls" && ! grep -q 'POST' "$T/calls"; }
# stopped TEXT: not merged, the label is off, and the comment says why.
stopped() { ! grep -q ' already\|^Merged' "$T/log" && grep -q "DELETE repos/o/r/issues/7/labels/auto-merge" "$T/calls" && grep -qF -- "$1" "$T/comment"; }
# marked STATE COMMIT: that is what the status of the lock was set to last.
marked() { grep 'statuses/' "$T/calls" | tail -n 1 | grep -q "^reader api -X POST repos/o/r/statuses/$2 -f state=$1 -f context=review / settled "; }
silent() { untouched && [ ! -e "$T/comment" ] && ! grep -q DELETE "$T/calls"; }

fixed=(COUNT=2 PUSH=success PUSHED="$b" VERDICT=settled)
behind='{"mergeable_state":"behind"}'

# Like fresh, but a push starts the workflow, so a red check or a conflict leaves the label on.
renew() { fresh; echo '    types: [ready_for_review, labeled, synchronize]' > "$T/caller"; }
state() { sed -n 's/^<!-- claude-review-merge \(.*\) -->$/\1/p' "$T/comment"; }
# round: the run that follows the push of what lies in the repository $repo now. YES is what the model says to it, FOUND how many findings a review has if there is one,
# and AFTER [NAME=VALUE...] what its fixer did. $reviewed says whether there was a review.
round() {
  local new waited verdict yes=${YES:-true} more=()
  new=$(save)
  rm -f "${T:?}"/{calls,comment}
  pr "$new" "${MORE:-{\}}" > "$T/pr"
  start PUSHED=true SEEN="$new" NOW="$begin"
  [ "$(get follow)" = true ] || return 1
  waited=$(get state)
  verdict=$(cd "$repo" && STATE="$waited" PART=$(get part) HEAD="$new" BASE=main GH_TOKEN=reader bash "$here/merge-gate.sh")
  of() { sed -n "s/^$1=//p" <<< "$verdict"; }
  # As the job \`judge\` decides it in review.yml.
  reviewed=false
  if [ "$(of part)" = true ] && [ "$(of ask)" = true ] && [ "$yes" = false ]; then
    reviewed=true more=(REVIEW=success PUBLISH=success COUNT="${FOUND:-0}")
    jq -c --argjson new "$(review "$new" 09:00 "$part")" '. + [$new]' "$T/reviews" > "$T/reviews.new" && mv "$T/reviews.new" "$T/reviews"
  fi
  merge REVIEW=skipped PUBLISH=skipped COUNT= FOLLOW=true STATE="$waited" HEAD="$new" JUDGE=success REFUSED="$(of refused)" ASK="$(of ask)" RED="$(of red)" PART="$(of part)" \
    ANSWER="{\"only_fix\":$yes,\"reason\":\"x\"}" "${more[@]}" "$@"
}
# waits FOR HEAD CHECKS TRIES: not merged, the label is on, and the comment says what the merge waits for.
waits() {
  untouched && ! grep -q DELETE "$T/calls" && grep -q "^Not merged yet: " "$T/comment" \
    && [ "$(state | jq -c '[.state, .for, .head, .checks, .tries]')" = "$(jq -nc --arg for "$1" --arg head "$2" --argjson checks "$3" --argjson tries "$4" '["waiting", $for, $head, $checks, $tries]')" ]
}
red=$(runs "$own" "$(job check completed failure)" "$(job other completed success)")
conflict='{"mergeable":false,"mergeable_state":"dirty"}'
get() { sed -n "s/^$1=//p" <<< "$out"; }
start() { out=$(env GH_TOKEN=reader SET="${SET:-}" ACTOR=someone HAS_TOKEN=true HAS_FIXER=true "$@" bash "$here/review-start.sh" 2> "$T/log"); }
# said [LOGIN]: GitHub shows the last comment, by the workflow or someone else.
said() { jq -nc --rawfile body "$T/comment" --arg login "${1:-github-actions[bot]}" '[{user: {login: $login}, created_at: "2027-01-15T08:01:00Z", body: $body}]' > "$T/comments"; }
finish() {
  echo
  if [ "$fails" -eq 0 ]; then echo "all $1 tests passed"; else echo "$fails $1 test(s) failed"; exit 1; fi
}
