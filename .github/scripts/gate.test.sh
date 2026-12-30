#!/usr/bin/env bash
# Tests when the lock of the merge opens and when not.
. "$(dirname "$0")/merge-stub.test.sh"

again() { jq -c '.label.name = "review-again"' <<< "$(label "$1")"; }
# off TIME [LOGIN]: who took that label off again. The run of the review does, when it starts.
off() { jq -c '.event = "unlabeled"' <<< "$(jq -c '.label.name = "review-again"' <<< "$(label "$1" "${2:-github-actions[bot]}")")"; }
events() { printf '%s\n' "$@" | jq -s . > "$T/events"; }
# gate start|end [NAME=VALUE...]: one run about the commit $a.
gate() { env GH_TOKEN=reader RUN= FOLLOW= MERGE= HEAD= SEEN="$a" PUBLISH= PUSHED= "${@:2}" bash "$here/gate.sh" "$1" > "$T/log" 2>&1; }
# Without a status a commit is locked.
none() { ! grep -q 'POST' "$T/calls"; }

fresh; gate start RUN=true HEAD="$b"
check "a review starts: locked, at the commit it looks at" 'marked pending "$b"'
fresh; gate start FOLLOW=true HEAD="$b"
check "a push that may get a small review: locked until that is clear" 'marked pending "$b"'
fresh; gate start
check "a push after the review: open" 'marked success "$a"'
fresh; echo '[]' > "$T/reviews"; gate start
check "no review yet: stays locked" none
fresh; review "$a" 07:00 "x" | jq -s 'map(.user.login = "someone")' > "$T/reviews"; gate start
check "a review of someone else does not count" none
fresh; events "$(again 08:00)" "$(off 08:01)"; gate start
check "another review was asked for and failed: a push does not open the lock" none
fresh; events "$(again 06:30)" "$(off 07:01)"; gate start
check "it was asked for during the review before, and failed: a push does not open the lock" none
fresh; events "$(again 06:30)"; gate start
check "it was asked for during the review before, and waits: stays locked" none
fresh; events "$(again 06:30)" "$(off 06:31)"; gate start
check "that review is there: open" 'marked success "$a"'
fresh; events "$(again 06:30)" "$(off 08:00 someone)"; gate start
check "someone took the label off after the review: open" 'marked success "$a"'
fresh; events "$(again 08:00)"; gate start MERGE=true HEAD="$b"
check "the user wants this commit merged as it is: open" 'marked success "$b"'
fresh; echo 'Resource not accessible by integration (HTTP 403)' > "$T/marks"; gate start RUN=true HEAD="$a"
check "a repository that does not grant the status: the review goes on" '[ $? -eq 0 ] && grep -q "does not grant" "$T/log" && ! grep -q "::" "$T/log"'
fresh; echo 'Server Error (HTTP 502)' > "$T/marks"; gate start RUN=true HEAD="$a"; code=$?
check "GitHub does not take the status: tried four times, and the review goes on" '[ $code -eq 0 ] && [ "$(grep -c statuses/ "$T/calls")" = 4 ] && grep -q "::error" "$T/log"'

fresh; gate end HEAD="$a" PUBLISH=success
check "no findings, or the fixer changed nothing: open at the reviewed commit" 'marked success "$a"'
fresh; gate end HEAD="$a" PUBLISH=success PUSHED="$b"
check "the fixer pushed: open at its commit" 'marked success "$b"'
for publish in failure cancelled skipped; do
  fresh; gate end HEAD="$a" PUBLISH=$publish
  check "the review ended as $publish: stays locked, and says how to go on" 'marked failure "$a" && grep -q "review-again" "$T/log"'
done
fresh; gate end FOLLOW=true HEAD="$b" PUBLISH=skipped
check "a push that needed no small review: open" 'marked success "$b"'
fresh; pr "$a" '{"labels":[{"name":"review-again"}]}' > "$T/pr"; gate end HEAD="$a" PUBLISH=success
check "another review waits already: stays locked" 'marked pending "$a"'
fresh; printf '%s\n' 'Server Error (HTTP 502)' ok > "$T/marks"; gate end HEAD="$a" PUBLISH=success
check "an outage is waited out" '[ $? -eq 0 ] && marked success "$a"'
fresh; printf '%s\n' 'You have exceeded a secondary rate limit (HTTP 403)' ok > "$T/marks"; gate end HEAD="$a" PUBLISH=success
check "a rate limit is not taken for a missing permission" '[ "$(grep -c statuses/ "$T/calls")" = 2 ] && marked success "$a"'

finish "lock"
