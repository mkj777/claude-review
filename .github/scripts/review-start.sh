#!/usr/bin/env bash
# Runs in the job `start`, without a model: decides whether a review runs and on which commit.
# Prints the step outputs `run`, `head`, `fixer`, `size`, `agents` (how many the review may start), `model` (theirs), `effort` (of the whole review), `merge` (true: reviewed before, only the merge of `head` is left)
# and, if a review that was due cannot run, `reason`.
# After a push (PUSHED) no review ever starts. If the merge waits for a fix, it prints `follow` (true, or late: the time for it is over), `head` (the pushed commit) and `state` (what merge.sh left in its comment).
# Env: PUSHED (true: this run started with a push), AT (when the pull request was changed last, as of the start of this run), NOW (only in tests), SET (the label this run started with, if any), ACTOR (who set it), SEEN (the head commit at that time), LABEL MERGE_LABEL, SIZE (of the repository: normal, large or deep), HAS_TOKEN HAS_FIXER, PR, GITHUB_REPOSITORY.
set -euo pipefail

skip() {
  echo "$1" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
  echo "run=false"
  exit 0
}
# What merge.sh said last, if it waits for a fix: its state as one line of JSON, with the time of the comment as `at`.
waiting() {
  local comments
  comments=$(gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$PR/comments?per_page=100" --jq '.[] | select(.user.login == "github-actions[bot]") | {at: .created_at, body}')
  jq -cs '[.[] | .at as $at | .body | capture("<!-- claude-review-merge (?<state>[{].*[}]) -->") | .state | fromjson? | . + {at: $at}] | last // empty
    | select(.state == "waiting" and (.for | IN("checks", "conflict", "push")) and (.head | test("^[0-9a-f]{40}$"))
      and (.checks | type == "array" and all(.[]; type == "string")) and ([.tries, .until] | all(type == "number")))' <<< "$comments"
}

if [ "${PUSHED:-}" = true ]; then
  now=$(gh api "repos/$GITHUB_REPOSITORY/pulls/$PR" --jq '.state, .labels[].name')
  [ "$(head -n 1 <<< "$now")" = open ] || skip "The pull request is closed or merged already."
  grep -qxF -e "$MERGE_LABEL" <<< "$now" || skip "The label $MERGE_LABEL is not set."
  state=$(waiting)
  [ -n "$state" ] || skip "No merge waits for a fix."
  # The push of the fixer, or of the merge itself: its checks were waited for already.
  [ "$(jq -r .head <<< "$state")" != "$SEEN" ] || skip "This commit is the one that needs a fix."
  follow=true
  [ "$(jq .until <<< "$state")" -gt "${NOW:-$(date +%s)}" ] || follow=late
  printf 'follow=%s\nhead=%s\nstate=%s\n' "$follow" "$SEEN" "$state"
  skip "The merge waits for a fix, and commits were pushed."
fi

if [ "${SET:-}" = "$LABEL" ]; then
  gh api -X DELETE "repos/$GITHUB_REPOSITORY/issues/$PR/labels/$LABEL" > /dev/null 2>&1 \
    || echo "::warning title=claude-review::The label $LABEL could not be removed; remove it before setting it again." >&2
fi
if [ -n "${SET:-}" ]; then
  permission=$(gh api "repos/$GITHUB_REPOSITORY/collaborators/$ACTOR/permission" --jq .permission 2> /dev/null) || permission=
  case "$permission" in
    admin | write) ;;
    *) skip "The label was set by someone without write access; no review." ;;
  esac
fi
if [ "${SET:-}" != "$LABEL" ]; then
  # A run may have waited for a review that merged the pull request or took the label off.
  now=$(gh api "repos/$GITHUB_REPOSITORY/pulls/$PR" --jq '.state, .labels[].name')
  [ "$(head -n 1 <<< "$now")" = open ] || skip "The pull request is closed or merged already."
  wanted=false
  if grep -qxF -e "$MERGE_LABEL" <<< "$now"; then wanted=true; fi
  [ -z "${SET:-}" ] || [ "$wanted" = true ] || skip "The label $MERGE_LABEL is not set any more."
  reviews=$(gh api --paginate "repos/$GITHUB_REPOSITORY/pulls/$PR/reviews" \
    --jq '.[] | select(.user.login == "github-actions[bot]" and ((.body // "") | contains("<!-- claude-review -->"))) | .id')
  if [ -n "$reviews" ]; then
    if [ "$wanted" = true ]; then
      # "Ready" and the label are two runs. If the first one waits for a fix since, the second has nothing to add.
      # It is a new decision only if it came after that comment, or if the user saw a newer commit than the one that needs the fix.
      state=$(waiting)
      if [ -n "$state" ] && [[ "$(jq -r .at <<< "$state")" > "$AT" ]]; then
        head=$(gh api "repos/$GITHUB_REPOSITORY/pulls/$PR" --jq .head.sha)
        [ "$head" = "$SEEN" ] && [ "$(jq -r .head <<< "$state")" != "$SEEN" ] || skip "The merge waits for a fix already."
      fi
    fi
    [ "$wanted" = false ] || printf 'merge=true\nhead=%s\n' "$SEEN"
    skip "This pull request was reviewed already; no second review."
  fi
fi

if [ "${HAS_TOKEN:-}" != true ]; then
  echo "reason=no-token"
  skip "CLAUDE_CODE_OAUTH_TOKEN is not set, no review."
fi

pull=$(gh api "repos/$GITHUB_REPOSITORY/pulls/$PR" --jq '.head.sha, .labels[].name')
head=$(head -n 1 <<< "$pull")
[[ "$head" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::The head commit of the pull request is unknown." >&2; exit 1; }

# A label on the pull request counts more than the size of the repository; of several labels, the largest.
size=${SIZE:-normal}
for label in normal large deep; do
  if grep -qxF -e "review-$label" <<< "$pull"; then size=$label; fi
done
case "$size" in
  normal) agents=3 model=claude-sonnet-5-6 effort=medium ;;
  large) agents=5 model=claude-opus-5-6 effort=medium ;;
  deep) agents=10 model=claude-opus-5-6 effort=high ;;
  *)
    echo "::warning title=claude-review::The size $size is unknown, so this review is normal. There are normal, large and deep." >&2
    size=normal agents=3 model=claude-sonnet-5-6 effort=medium ;;
esac
printf 'run=true\nhead=%s\nfixer=%s\nsize=%s\nagents=%s\nmodel=%s\neffort=%s\n' "$head" "${HAS_FIXER:-false}" "$size" "$agents" "$model" "$effort"
