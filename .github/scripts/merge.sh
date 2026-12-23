#!/usr/bin/env bash
# Runs in the job `merge`, on a fresh runner without the model: merges the pull request if the user asked for it with the label MERGE_LABEL.
# It waits for the checks of exactly the commit that was reviewed or that the fixer pushed. On any doubt it does not merge, says why and takes the label off.
# Env: GH_TOKEN (reads and comments), FIXER (merges, so that the merge starts the workflows of the base branch), LABEL MERGE_LABEL PR GITHUB_REPOSITORY,
#   MERGE (true: reviewed before, the user decided after that), HEAD (the commit of the review, or the one the user decided on),
#   REVIEW PUBLISH PUSH (results of these jobs), COUNT (findings), HAS_FIXER, PUSHED VERDICT (of fixer-push.sh). Only in tests: NAP SETTLE WAIT.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
api="repos/$GITHUB_REPOSITORY"
nap=${NAP:-20} settle=${SETTLE:-60} wait=${WAIT:-3600}

note() { printf '%s\n' "$1" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; echo "$1"; }
leave() { note "$1"; exit 0; }
stop() {
  gh api -X DELETE "$api/issues/$PR/labels/$MERGE_LABEL" > /dev/null 2>&1
  local text="Not merged: $1"$'\n\n'"Setting the label \`$MERGE_LABEL\` again merges it as it is, once its checks are green. If there is no review yet, that starts one first."
  gh pr comment "$PR" -R "$GITHUB_REPOSITORY" --body "$text" > /dev/null
  leave "$text"
}
# Reads the pull request into $pr and ends here if nothing is to be merged (any more).
look() {
  pr=$(gh api "$api/pulls/$PR") || return 1
  [ "$(jq -r .state <<< "$pr")" = open ] || leave "The pull request is closed or merged already."
  labelled "$MERGE_LABEL" || leave "The label $MERGE_LABEL is not set; nothing is merged."
  [ "$(jq -r .draft <<< "$pr")" = false ] || leave "A draft is not merged. The label counts once it is ready for review."
  ! labelled "$LABEL" || leave "Another review is asked for; it decides about the merge."
}
labelled() { jq -e --arg l "$1" 'any(.labels[]; .name == $l)' <<< "$pr" > /dev/null; }
# The merge and the update of the branch use FIXER. Prints GitHub's answer.
write() { GH_TOKEN=$FIXER gh api "$@" 2>&1; }
why() { grep -o 'gh: .*' <<< "$1" | head -n 1 | cut -c5- | clean; }

look || { sleep "$nap"; look; } || { echo "::error title=claude-review::The pull request could not be read."; exit 1; }

if [ "${MERGE:-}" = true ]; then want=$HEAD
elif [ "${REVIEW:-}" != success ] || [ "${PUBLISH:-}" != success ]; then stop "the review did not run through."
elif [ "${COUNT:-}" = 0 ]; then want=$HEAD
elif [ "${HAS_FIXER:-}" != true ]; then stop "the review has findings, and there is no fixer here."
elif [ "${PUSH:-}" = success ] && [ -n "${PUSHED:-}" ] && [ "${VERDICT:-}" = settled ]; then want=$PUSHED
elif [ "${PUSH:-}" = success ] && [ -n "${PUSHED:-}" ] && [ "${VERDICT:-}" = beyond ]; then stop "the fixer changed more than the findings asked for. Its comment says what, under \"Beyond the findings\"."
else stop "findings of the review are open."
fi
[[ "$want" =~ ^[0-9a-f]{40}$ ]] || stop "the commit to merge is unknown."
[ -n "${FIXER:-}" ] || stop "the repository secret FIXER_TOKEN is not set."

# Prints "red NAME", "pending NAME" or "green NAME" for every check of the commit. The jobs of the review itself, this one among them, do not count.
# A job that ran more than once counts with its last run.
checks() {
  local runs statuses
  runs=$(gh api --paginate "$api/commits/$want/check-runs?per_page=100" --jq '.check_runs[] | {id, name, status, conclusion}' 2>&1) || { echo "$runs"; return 1; }
  statuses=$(gh api --paginate "$api/commits/$want/status?per_page=100" --jq '.statuses[] | {context, state}' 2>&1) || { echo "$statuses"; return 1; }
  jq -rs '
    [.[] | select(.name) | select(.name | startswith("review / ") | not) | select(.conclusion != "skipped")] | group_by(.name)[]
    | (if any(.status != "completed") then "pending" elif max_by(.id).conclusion | IN("success", "neutral") then "green" else "red" end) + " " + .[0].name' <<< "$runs" || return 1
  jq -rs '.[] | ({success: "green", pending: "pending"}[.state] // "red") + " " + .context' <<< "$statuses" || return 1
}
list() { grep "^$1 " <<< "$state" | cut -d' ' -f2- | head -n 10 | sed 's/^/- /' | clean; }

updates=0 last="" state=""
since=$SECONDS busy=$SECONDS
end=$((SECONDS + wait))
while [ "$SECONDS" -lt "$end" ]; do
  if ! look; then sleep "$nap"; continue; fi
  head=$(jq -r .head.sha <<< "$pr")
  # GitHub may still name the old commit for a moment after the push of the fixer or the update.
  if [ "$head" != "$want" ]; then
    [ $((SECONDS - since)) -lt "$settle" ] || stop "commits were pushed to it in the meantime."
    sleep "$nap"
    continue
  fi
  [ "$(jq -r .mergeable <<< "$pr")" != false ] || stop "it has conflicts with the base branch."

  if [ "$(jq -r .mergeable_state <<< "$pr")" = behind ] && [ "$updates" -lt 5 ]; then
    updates=$((updates + 1))
    if answer=$(write -X POST "$api/merges" -f base="$(jq -r .head.ref <<< "$pr")" -f head="$(jq -r .base.ref <<< "$pr")"); then
      new=$(jq -r '.sha // empty' <<< "${answer:-null}")
      if [[ "$new" =~ ^[0-9a-f]{40}$ ]]; then
        note "The base branch was merged into the pull request, as this repository only merges what is up to date."
        want=$new since=$SECONDS busy=$SECONDS
      fi
    else
      stop "the pull request is behind the base branch and could not be updated. GitHub says: $(why "$answer")"
    fi
    sleep "$nap"
    continue
  fi

  if ! state=$(checks); then
    grep -q 'HTTP 403' <<< "$state" && stop "its checks may not be read. \`.github/workflows/claude-review.yml\` needs the permissions \`checks: read\` and \`statuses: read\`."
    state=""
    sleep "$nap"
    continue
  fi
  if grep -q '^pending ' <<< "$state"; then busy=$SECONDS; sleep "$nap"; continue; fi
  # A new run of the CI cancels the one before it, and its checks appear one after another. So red counts only once nothing has run for a while.
  if grep -q '^red ' <<< "$state"; then
    [ $((SECONDS - busy)) -lt "$settle" ] || stop "these checks are red on ${want:0:7}:"$'\n'"$(list red)"
    sleep "$nap"
    continue
  fi
  # For the same reason a commit is green only after a while.
  if [ $((SECONDS - since)) -lt "$settle" ]; then sleep "$nap"; continue; fi

  if answer=$(write -X PUT "$api/pulls/$PR/merge" -f sha="$want" -f merge_method=merge); then
    leave "Merged at ${want:0:7}, with these checks green:"$'\n'"$(list green)"
  fi
  last=$(why "$answer")
  # GitHub knows which checks are required and refuses until they are there.
  grep -qiE 'status check|not mergeable|base branch was modified|out of date|HTTP 5' <<< "$last" || stop "GitHub refused. It says: $last"
  sleep "$nap"
done
stop "its checks were not all green after $((wait / 60)) minutes.${last:+ GitHub says: $last}$(grep -q '^pending ' <<< "$state" && printf '\nStill running:\n%s' "$(list pending)")"
