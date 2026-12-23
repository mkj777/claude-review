#!/usr/bin/env bash
# Tests when a review starts and what is said when it does not run through, without GitHub: `gh` is a stub.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }

mkdir "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/calls"
case "$*" in
  "pr comment"*) while [ $# -gt 0 ]; do [ "$1" = --body ] && printf '%s\n' "$2" > "$STUB_DIR/comment"; shift; done ;;
  *"/labels/"*) exit "${STUB_LABEL:-0}" ;;
  *"/permission "*) [ -n "${STUB_PERMISSION:-}" ] && echo "$STUB_PERMISSION" ;;
  *"/reviews --input"*) cat > "$STUB_DIR/published"; echo https://example.com/review ;;
  *"/reviews "*) [ "${STUB_REVIEWS:-}" != error ] || exit 1; printf '%s' "${STUB_REVIEWS:-}" ;;
  *"/pulls/7 --jq .state"*) printf '%b\n' "${STUB_NOW-open}" ;;
  *"/pulls/7 "*) echo "${STUB_HEAD-0123456789abcdef0123456789abcdef01234567}" ;;
esac
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" STUB_DIR="$T" GITHUB_REPOSITORY=o/r PR=7 LABEL=review-again MERGE_LABEL=auto-merge SEEN=5555555555555555555555555555555555555555 GITHUB_STEP_SUMMARY="$T/summary" RUN_URL=https://example.com/run

start() { rm -f "$T/calls"; out=$(SET=$1 ACTOR=someone HAS_TOKEN="${HAS_TOKEN-true}" HAS_FIXER=true bash "$here/review-start.sh" 2> "$T/err"); }
runs() { grep -qx run=true <<< "$out"; }

start ""
check "the first review runs by itself, on the current head" 'runs && grep -qx head=0123456789abcdef0123456789abcdef01234567 <<< "$out" && grep -qx fixer=true <<< "$out"'
STUB_REVIEWS=123 start ""
check "a reviewed pull request gets no second review by itself" '[ "$out" = run=false ]'
STUB_REVIEWS=error start ""
check "if the earlier reviews are unknown, none starts" '! runs'
STUB_REVIEWS=123 STUB_PERMISSION=admin start review-again
check "the label starts one on a reviewed pull request" runs
check "the label is taken off again" 'grep -q "DELETE repos/o/r/issues/7/labels/review-again" "$T/calls"'
STUB_LABEL=1 STUB_PERMISSION=write start review-again
check "a label that stays does not stop the review" 'runs && grep -q "could not be removed" "$T/err"'
for permission in read none ""; do
  STUB_PERMISSION=$permission start review-again
  check "the label of someone with the permission '$permission' starts none" '[ "$out" = run=false ]'
done
STUB_REVIEWS=123 STUB_NOW='open\nauto-merge' start ""
check "ready again with the label for the merge: no second review, but the merge of what the user saw" '[ "$out" = "$(printf "merge=true\nhead=$SEEN\nrun=false")" ]'
STUB_REVIEWS=123 STUB_NOW='open\nauto-merge' STUB_PERMISSION=admin start auto-merge
check "the label for the merge after the review: only the merge is left" '[ "$out" = "$(printf "merge=true\nhead=$SEEN\nrun=false")" ]'
STUB_NOW='open\nauto-merge' STUB_PERMISSION=admin start auto-merge
check "the label for the merge without a review starts one" 'runs && ! grep -q merge= <<< "$out"'
check "the label for the merge stays on" '! grep -q DELETE "$T/calls"'
STUB_REVIEWS=123 STUB_NOW='open\nauto-merge' STUB_PERMISSION=read start auto-merge
check "the label for the merge of someone without write access does nothing" '[ "$out" = run=false ]'
STUB_REVIEWS=123 STUB_NOW=open STUB_PERMISSION=admin start auto-merge
check "the label for the merge was taken off while the run waited: nothing" '[ "$out" = run=false ]'
STUB_REVIEWS=123 STUB_NOW='closed\nauto-merge' STUB_PERMISSION=admin start auto-merge
check "the pull request was merged while the run waited: nothing" '[ "$out" = run=false ]'
HAS_TOKEN=false start ""
check "without the token none runs, and the reason is handed on" '[ "$out" = "$(printf "reason=no-token\nrun=false")" ]'
STUB_HEAD=null start ""
check "without a head commit none runs" '! runs'

# comment LOG [RESULT]: the comment for a run that left these messages, through both scripts.
comment() {
  printf '%s' "$1" > "$T/log"
  rm -f "$T/comment"
  outputs=$(LOG="$T/log" bash "$here/review-reason.sh")
  get() { sed -n "s/^$1=//p" <<< "$outputs"; }
  RESULT="${2:-failure}" REASON=$(get reason) LIMIT=$(get limit) RESET=$(get reset) bash "$here/review-report.sh"
}
says() { grep -qF -- "$1" "$T/comment"; }
init='{"type":"system","subtype":"init"}'
failed='{"type":"assistant","error":"rate_limit","message":{"content":[{"type":"text","text":"TEXT"}]}},{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"num_turns":1,"result":"TEXT"}'
rejected='{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1798002000,"rateLimitType":"five_hour"}}'

comment "[$init,$rejected,${failed//TEXT/"You've hit your session limit · resets 5am (UTC)"}]"
check "full limit: the comment names it and when it ends" 'says "The review did not run through: the 5-hour Claude limit is used up. It is free again from 2026-12-23 05:00 UTC."'
check "full limit: the comment says how to start again, and where the log is" 'says "Only the user starts it again, by setting the label \`review-again\`" && says "(https://example.com/run)"'
comment "[$init,${failed//TEXT/"You've hit your weekly limit · resets Dec 27, 2am (Europe/Berlin)"}]"
check "full limit, only the text: its time is taken over" 'says "the weekly Claude limit is used up. It is free again from Dec 27, 2am (Europe/Berlin)."'
comment "[$init,${failed//TEXT/"You've hit your limit"}]"
check "full limit without a time: the comment says that it is not known" 'says "the Claude limit is used up. When it is free again is not known."'
comment "[$init,${failed//TEXT/"You've hit your limit · resets <!-- claude-review --> @someone"}]"
check "only a time is taken over from the text" 'says "is not known" && ! says "@" && ! says "<!--"'
comment "[$init,${failed//TEXT/API Error: Rate limited}]"
check "a short rate limit of the API is not called a full limit" 'says "the Claude API was overloaded" && ! says "limit is used up"'
comment "[$init,{\"type\":\"assistant\",\"error\":\"authentication_failed\",\"message\":{\"content\":[]}},{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"result\":\"Invalid token\"}]"
check "another error: a refused sign-in" 'says "Claude refused the sign-in" && ! says "limit is used up"'
comment "[$init,{\"type\":\"result\",\"subtype\":\"error_max_turns\",\"is_error\":true}]"
check "another error: too many turns" 'says "highest number of turns"'
comment "[$init,{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"result\":\"something else\"}]"
check "an unknown error is called unknown" 'says "the reason could not be determined. A full Claude limit is possible, but the log does not say so." && ! says "something else"'
comment "[$init,{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"allowed_warning\",\"resetsAt\":1798002000}},{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"result\":\"You've hit your limit\"}]"
check "a text about limits in a run without an error is no full limit" '! says "is used up"'
comment "not json"
check "an unreadable log is an unknown reason" 'says "could not be determined"'
comment ""
check "no log: started or not is open" 'says "Claude did not start or was stopped"'
comment "[]" cancelled
check "a cancelled review" 'says "it was cancelled or ran out of time"'
REASON=token-in-result RESULT=failure bash "$here/review-report.sh"
check "a result that is not published" 'says "contained a token"'
REASON='' RESULT=skipped bash "$here/review-report.sh"
check "the job before the review failed" 'says "a step before it failed"'
REASON=no-token RESULT=skipped bash "$here/review-report.sh"
check "no token" 'says "CLAUDE_CODE_OAUTH_TOKEN is not set" && says "claude-review#tokens"'
REASON='' RESULT=success bash "$here/review-report.sh"
check "a review with findings and no fixer" 'says "No fixer ran"'

# publish RESULT: runs the step that publishes what the model returned.
awk '/^      - name: Publish result$/ { step = 1 } step && on { if (!/^          /&& NF) exit; sub(/^          /, ""); print } step && /^        run: \|$/ { on = 1 }' "$here/../workflows/review.yml" > "$T/publish-step"
publish() {
  rm -f "$T/published" "$T/output"
  RESULT=$1 SECRET=oauth-secret-1234 HEAD=abc RUNNER_TEMP="$T" GITHUB_OUTPUT="$T/output" bash -e "$T/publish-step" > "$T/log" 2>&1
}
result() { jq -nc --arg body "$1" '{summary: "1 finding", findings: [{path: "a.ts", line: 3, body: $body}]}'; }
check "a result is published, with its marker and count" 'publish "$(result "wrong <!-- x --> @someone")" && grep -qx count=1 "$T/output" && grep -qF "<!-- claude-review -->" "$T/published" && ! grep -qF "@someone" "$T/published"'
check "a finding that names the beginning of a token is published" 'publish "$(result "accepts any text after sk-ant- or github_pat_")" && [ -s "$T/published" ]'
for token in oauth-secret-1234 sk-ant-oat01-abcdefghijklmnop ghs_abcdefghijklmnopqrst; do
  check "a result with a token is not published: ${token:0:6}" '! publish "$(result "it is $token")" && grep -qx reason=token-in-result "$T/output" && [ ! -e "$T/published" ]'
done
check "no result: the reason is handed on" '! publish "" && grep -qx reason=no-result "$T/output"'
check "an invalid result: the reason is handed on" '! publish "{\"summary\":1}" && grep -qx reason=invalid-result "$T/output"'

echo
if [ "$fails" -eq 0 ]; then echo "all review tests passed"; else echo "$fails review tests failed"; exit 1; fi
