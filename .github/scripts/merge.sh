#!/usr/bin/env bash
# Runs in the job `merge`, on a fresh runner without the model: merges the pull request if the user asked for it with the label MERGE_LABEL.
# It waits for the checks of exactly the commit that was reviewed or that the fixer pushed. On any doubt it does not merge, says why and takes the label off.
# Only a red check or a conflict leaves the label on: then the comment says that the merge waits for a fix, and the push of the fix starts a run that ends here again (FOLLOW).
# If that push resolved a conflict and does more, REVIEW and the fixer looked at what it does more, and count as after the first review.
# Every comment ends with a line for programs, see README.md: <!-- claude-review-merge {"state": ...} -->
# Env: GH_TOKEN (reads and comments), FIXER (merges, so that the merge starts the workflows of the base branch), LABEL MERGE_LABEL PR GITHUB_REPOSITORY,
#   MERGE (true: reviewed before, the user decided after that), HEAD (the commit of the review, or the one the user decided on, or the pushed one),
#   REVIEW PUBLISH PUSH (results of these jobs), COUNT (findings), HAS_FIXER, PUSHED VERDICT (of fixer-push.sh), WORKFLOW_REF (the workflow that called this one),
#   FOLLOW STATE (of review-start.sh; FOLLOW is `failed` if that did not run through), JUDGE (result of that job), REFUSED ASK RED PART (of merge-gate.sh), ANSWER (of the model).
set -uo pipefail
. "$(dirname "$0")/lib.sh"
api="repos/$GITHUB_REPOSITORY"
# Seconds: between two looks, without a running check until it counts, for the checks, and for the fixes from the first failure on.
nap=20 settle=60 wait=3600 patience=86400
# How many fixes of red checks may fail. shellrunner wakes the agent as often.
max=2
# In tests, `date` and `sleep` are stubs.
clock() { date +%s; }

note() { printf '%s\n' "$1" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"; echo "$1"; }
leave() { note "$1"; exit 0; }
say() { gh pr comment "$PR" -R "$GITHUB_REPOSITORY" --body "$1"$'\n\n'"<!-- claude-review-merge $2 -->" > /dev/null; }
# stop WHY [WHAT NEXT]
stop() {
  gh api -X DELETE "$api/issues/$PR/labels/$MERGE_LABEL" > /dev/null 2>&1
  local text="Not merged: $1"$'\n\n'"${2:-"Setting the label \`$MERGE_LABEL\` again merges it as it is, once its checks are green. If there is no review yet, that starts one first."}"
  say "$text" '{"state":"stopped"}'
  leave "$text"
}
# Whether a push starts this workflow. If not, nobody would come back to a label that stays.
listens() {
  local file base text
  file=${WORKFLOW_REF#"$GITHUB_REPOSITORY/"}
  base=$(jq -r '.base.ref | @uri' <<< "$pr")
  text=$(gh api "$api/contents/${file%%@*}?ref=$base" -H "Accept: application/vnd.github.raw" 2> /dev/null) || return 1
  sed 's/#.*//' <<< "$text" | grep -w synchronize > /dev/null
}
# hold FOR WHY: not merged, but the label stays, as a fix may come. FOR is checks, conflict or push.
# Only red checks count as attempts and have a deadline. $before are the ones that were red and have not been green since: a conflict in between keeps them, and stops the clock.
hold() {
  listens || stop "$2"
  local mark text red left green open
  green=$(grep '^green ' <<< "$state" | cut -d' ' -f2- | names)
  [ "$before" != '[]' ] || until=$(($(clock) + patience))
  if [ "$1" = checks ]; then
    [ "$before" = '[]' ] || tries=$((tries + 1))
    [ "$tries" -lt "$max" ] || stop "$2"$'\n\n'"That is after $max fixes, so it does not wait for another one."
    [ "$(clock)" -lt "$until" ] || stop "$2"$'\n\n'"The time for a fix is over."
    red=$(grep -E '^(red|cancelled) ' <<< "$state" | cut -d' ' -f2- | names)
  else
    red=$(jq -c --argjson green "$green" '. - $green' <<< "$before")
  fi
  open=$(jq -c --argjson green "$green" --argjson red "$red" '. - $green - $red' <<< "$must")
  left=$((until - $(clock)))
  mark=$(jq -c --arg for "$1" --arg head "$want" --argjson tries "$tries" --argjson until "$until" --argjson left "$left" --argjson open "$open" \
    '{state: "waiting", for: $for, head: $head, checks: .[0:10], tries: $tries, until: $until} + if $for == "conflict" then {left: $left} else {} end + if $open != [] then {open: $open[0:10]} else {} end' <<< "$red")
  text="Not merged yet: $2"$'\n\n'"The label \`$MERGE_LABEL\` still counts: "
  if [ "$1" = conflict ]; then
    text+="a push that resolves this is merged by itself once all checks are green. There is no deadline for it, and it does not count as an attempt. If the push does more than that, a small review looks at the rest first, once per pull request."
  else
    text+="a push that fixes only this is merged by itself once all checks are green, until $(date -u -d "@$until" '+%Y-%m-%d %H:%M UTC') and with $((max - tries)) of $max attempts left."
  fi
  text+=" Taking the label off ends that. To merge without a push, for example after a check ran again, take it off and set it again."
  say "$text" "$mark" || stop "$2"
  leave "$text"
}
# reviewed: sets $want to the commit that may be merged after the review and the fixer, or ends here.
reviewed() {
  if [ "${REVIEW:-}" != success ] || [ "${PUBLISH:-}" != success ]; then stop "the review did not run through."
  elif [ "${COUNT:-}" = 0 ]; then want=$HEAD
  elif [ "${HAS_FIXER:-}" != true ]; then stop "the review has findings, and there is no fixer here."
  elif [ "${PUSH:-}" = success ] && [ -n "${PUSHED:-}" ] && [ "${VERDICT:-}" = settled ]; then want=$PUSHED
  elif [ "${PUSH:-}" = success ] && [ -n "${PUSHED:-}" ] && [ "${VERDICT:-}" = beyond ]; then stop "there is something to look at first. The comment of the fixer names it under \"Look at this before the merge\"."
  else stop "findings of the review are open."
  fi
}
# Reads the pull request into $pr and ends here if nothing is to be merged (any more).
look() {
  local now
  now=$(gh api "$api/pulls/$PR") || return 1
  pr=$now
  [ "$(jq -r .state <<< "$pr")" = open ] || leave "The pull request is closed or merged already."
  labelled "$MERGE_LABEL" || leave "The label $MERGE_LABEL is not set; nothing is merged."
  [ "$(jq -r .draft <<< "$pr")" = false ] || leave "A draft is not merged. The label counts once it is ready for review."
  ! labelled "$LABEL" || leave "Another review is asked for; it decides about the merge."
}
# After a push GitHub needs a moment to find out whether there is a conflict.
known() {
  local from
  from=$(clock)
  while [ "$(jq -r .mergeable <<< "$pr")" = null ] && [ $(($(clock) - from)) -lt "$settle" ]; do sleep "$nap"; look || true; done
}
conflict() { hold conflict "it has conflicts with the base branch."; }
# newer: this run is not about the newest commit. That one has its own run, but not if it has a conflict: GitHub starts none then.
# What the merge waits for stays as it was, so the next run looks at all commits since.
newer() {
  known
  if [ "$(jq -r .mergeable <<< "$pr")" = false ]; then want=$(jq -r .head <<< "$STATE"); conflict; fi
  leave "Newer commits were pushed. Their own run decides."
}
labelled() { jq -e --arg l "$1" 'any(.labels[]; .name == $l)' <<< "$pr" > /dev/null; }
# The merge and the update of the branch use FIXER. Prints GitHub's answer.
write() { GH_TOKEN=$FIXER gh api "$@" 2>&1; }
# GitHub names the rule that is broken only in the lines after the first.
why() { sed -n '/gh: /,$p' <<< "$1" | sed 's/^.*gh: //' | tr -s '\n' ' ' | sed 's/ $//' | clean; }

# refused ANSWER [BEFORE]: GitHub did not take it.
refused() {
  ! grep -qiE 'workflow.{0,3} (scope|permission)' <<< "$1" || stop "it changes a workflow, and FIXER_TOKEN may not merge that." "Please merge it by hand; the label would end here again."
  stop "$2 It says: $(why "$1")"
}

look || { sleep "$nap"; look; } || { echo "::error title=claude-review::The pull request could not be read."; exit 1; }

# $must are the checks that have to run and be green: $before, and what turned red without counting as an attempt, as nobody waited for it.
tries=0 before='[]' must='[]' until=$(($(clock) + patience)) state=""
# Empty, or `true` if the run follows a push and nothing but the model has looked at it.
follow=""
if [ -n "${FOLLOW:-}" ]; then
  [ "$FOLLOW" != late ] || stop "commits were pushed, but the time for a fix is over."
  [ "$FOLLOW" = true ] || [ "$FOLLOW" = newer ] || stop "commits were pushed, and it could not be read what the merge waits for."
  tries=$(jq .tries <<< "$STATE")
  # After a push during the merge, merge-gate.sh found out what was red.
  before=$(jq -c --argjson red "${RED:-[]}" 'if .for == "push" then .checks + $red | unique else .checks end' <<< "$STATE")
  must=$(jq -c --argjson red "${RED:-[]}" '.checks + $red + (.open // []) | unique' <<< "$STATE")
  until=$(jq --argjson now "$(clock)" --argjson patience "$patience" 'if .for == "conflict" then $now + (.left | numbers // $patience) else .until end' <<< "$STATE")
  [ "$FOLLOW" != newer ] || newer
fi
if [ -n "${FOLLOW:-}" ] && [ "${REVIEW:-skipped}" = skipped ]; then
  follow=true
  since=$(clock)
  # GitHub may still name the commit before the push for a moment.
  while [ "$(jq -r .head.sha <<< "$pr")" != "$HEAD" ]; do
    [ $(($(clock) - since)) -lt "$settle" ] || newer
    sleep "$nap"
    look || true
  done
  [ "${JUDGE:-}" = success ] || stop "it could not be checked whether the new commits only fix what was broken. The Claude limit may be used up."
  [ -z "${REFUSED:-}" ] || stop "$REFUSED"
  if [ "${ASK:-}" != false ] && ! jq -e '.only_fix == true' <<< "${ANSWER:-null}" > /dev/null 2>&1; then
    reason=$(jq -r '.reason // empty | gsub("\\s+"; " ")' <<< "${ANSWER:-null}" 2> /dev/null | clean)
    if [ -z "$reason" ] || unsafe <<< "$reason"; then reason="No reason was given."; fi
    [ "${PART:-}" != used ] || reason+=" The one review for what comes with a conflict has been used."
    stop "the new commits may do more than fix what was broken. $reason"
  fi
  want=$HEAD
elif [ "${MERGE:-}" = true ]; then want=$HEAD
else reviewed
fi
[[ "$want" =~ ^[0-9a-f]{40}$ ]] || stop "the commit to merge is unknown."
[ -n "${FIXER:-}" ] || stop "the repository secret FIXER_TOKEN is not set."

list() { grep -E "^($1) " <<< "$state" | cut -d' ' -f2- | head -n 10 | sed 's/^/- /' | clean; }

updates=0 last=""
since=$(clock) busy=$(clock)
end=$(($(clock) + wait))
while [ "$(clock)" -lt "$end" ]; do
  if ! look; then sleep "$nap"; continue; fi
  head=$(jq -r .head.sha <<< "$pr")
  # GitHub may still name the old commit for a moment after the push of the fixer or the update.
  if [ "$head" != "$want" ]; then
    if [ $(($(clock) - since)) -lt "$settle" ]; then sleep "$nap"; continue; fi
    # GitHub starts no run for a push while there is a conflict.
    known
    [ "$(jq -r .mergeable <<< "$pr")" != false ] || conflict
    # What the merge waits for stays as it was, so the run of the newer push looks at all commits since.
    [ -z "$follow" ] || leave "Newer commits were pushed. Their own run decides."
    # The push may be the fix already, for a check that was red or a conflict. merge-gate.sh finds out.
    hold push "commits were pushed to it in the meantime."
  fi
  [ "$(jq -r .mergeable <<< "$pr")" != false ] || conflict

  if [ "$(jq -r .mergeable_state <<< "$pr")" = behind ] && [ "$updates" -lt 5 ]; then
    updates=$((updates + 1))
    if answer=$(write -X POST "$api/merges" -f base="$(jq -r .head.ref <<< "$pr")" -f head="$(jq -r .base.ref <<< "$pr")"); then
      new=$(jq -r '.sha // empty' <<< "${answer:-null}")
      if [[ "$new" =~ ^[0-9a-f]{40}$ ]]; then
        note "The base branch was merged into the pull request, as this repository only merges what is up to date."
        want=$new since=$(clock) busy=$(clock)
        # The run of this push waits for this one, so it cannot open the lock.
        mark success "$new" "$DONE" || true
      fi
    elif grep -q 'HTTP 409' <<< "$answer"; then
      conflict
    else
      refused "$answer" "the pull request is behind the base branch, and GitHub did not update it."
    fi
    sleep "$nap"
    continue
  fi

  if ! state=$(checks "$want"); then
    grep -q 'HTTP 403' <<< "$state" && stop "its checks may not be read. \`.github/workflows/claude-review.yml\` needs the permissions \`checks: read\` and \`statuses: read\`."
    state=""
    sleep "$nap"
    continue
  fi
  if grep -q '^pending ' <<< "$state"; then busy=$(clock); sleep "$nap"; continue; fi
  # The checks of a run appear one after another, and a new run cancels the one before it. So neither red nor green counts until nothing has run for a while.
  if [ $(($(clock) - busy)) -lt "$settle" ]; then sleep "$nap"; continue; fi
  ! grep -qE '^(red|cancelled) ' <<< "$state" || hold checks "these checks are red on ${want:0:7}:"$'\n'"$(list 'red|cancelled')"
  # Green because it did not run is not fixed.
  gone=$(grep '^green ' <<< "$state" | cut -d' ' -f2- | names | jq -r --argjson must "$must" '$must - . | .[] | "- " + .' | clean)
  [ -z "$gone" ] || stop "these checks were red before and did not run on ${want:0:7}:"$'\n'"$gone"

  if answer=$(write -X PUT "$api/pulls/$PR/merge" -f sha="$want" -f merge_method=merge); then
    leave "Merged at ${want:0:7}, with these checks green:"$'\n'"$(list green)"
  fi
  last=$(why "$answer")
  # GitHub knows which checks are required and refuses until they are there.
  grep -qiE 'status check|not mergeable|base branch was modified|out of date|HTTP 5' <<< "$last" || refused "$answer" "GitHub refused."
  sleep "$nap"
done
stop "its checks were not all green after $((wait / 60)) minutes.${last:+ GitHub says: $last}$(grep -q '^pending ' <<< "$state" && printf '\nStill running:\n%s' "$(list pending)")"
