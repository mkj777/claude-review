#!/usr/bin/env bash
# Decides about the status GATE (lib.sh), which connect.mjs makes required: without a green one on its newest commit GitHub merges a pull request for nobody.
# A new commit has none, so it is locked until this script opens it, also the one the fixer pushes.
# gate.sh start: in the job `start`, after review-start.sh. Locks what is reviewed now, and opens a commit that needs no review any more, such as a push after it.
#   Env: RUN FOLLOW MERGE HEAD (of review-start.sh), SEEN (the head commit when this run started).
# gate.sh end: in the job `merge`, once the review and the fixer are done.
#   Env: FOLLOW HEAD, PUBLISH (result of that job), PUSHED (the commit of the fixer, if any).
# Env of both: LABEL PR GITHUB_REPOSITORY GH_TOKEN.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
api="repos/$GITHUB_REPOSITORY"

# Whether there is a review, and no other one was asked for since. One that failed leaves no review, so the pull request stays locked.
# A review starts when its run takes the label off, not when the label is set: that may have been during the review before, which ends after it and does not answer it.
reviewed() {
  local last events asked
  last=$(gh api --paginate "$api/pulls/$PR/reviews" \
    --jq '.[] | select(.user.login == "github-actions[bot]" and ((.body // "") | contains("<!-- claude-review -->"))) | .submitted_at') || return 1
  events=$(gh api --paginate "$api/issues/$PR/events?per_page=100" --jq ".[] | select(.label.name == \"$LABEL\") | \"\(.event) \(.created_at) \(.actor.login)\"") || return 1
  # Still set, so its run is yet to come.
  [[ "$(tail -n 1 <<< "$events")" != "labeled "* ]] || return 1
  # Whoever else takes it off starts nothing.
  asked=$(grep -E '^labeled |^unlabeled .* github-actions\[bot\]$' <<< "$events" | tail -n 1 | cut -d' ' -f2)
  last=$(tail -n 1 <<< "$last")
  [ -n "$last" ] && [[ ! "$asked" > "$last" ]]
}

case "$1" in
  start)
    if [ "${RUN:-}" = true ]; then mark pending "$HEAD" "The review is running, then the fixer"
    elif [ "${FOLLOW:-}" = true ]; then mark pending "$HEAD" "Looking at what was pushed"
    # The user decided on this commit as it is.
    elif [ "${MERGE:-}" = true ]; then mark success "$HEAD" "$DONE"
    elif reviewed; then mark success "$SEEN" "$DONE"
    else echo "No review yet, so $GATE stays open."
    fi
    # The review matters more than this status.
    exit 0 ;;
  end)
    # A push is followed only after a review.
    if [ "${PUBLISH:-}" != success ] && [ "${FOLLOW:-}" != true ]; then
      mark failure "$HEAD" "The review did not run through. The label $LABEL starts it again"
    elif gh api "$api/pulls/$PR" --jq '.labels[].name' | grep -qxF -e "$LABEL"; then
      mark pending "${PUSHED:-$HEAD}" "Another review is asked for"
    else
      mark success "${PUSHED:-$HEAD}" "$DONE"
    fi ;;
esac
