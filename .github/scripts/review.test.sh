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
  *"/reviews --input"*)
    cat > "$STUB_DIR/body"
    if [ -n "${STUB_OFF_DIFF:-}" ] && grep -q '"comments":' "$STUB_DIR/body"; then exit 1; fi
    cat "$STUB_DIR/body" >> "$STUB_DIR/published"
    if [ -n "${STUB_TIMEOUT:-}" ]; then echo "https://example.com/late-$(wc -l < "$STUB_DIR/published")" > "$STUB_DIR/newest"; exit 1; fi
    echo https://example.com/review ;;
  *"/reviews "*) [ "${STUB_REVIEWS:-}" != error ] || exit 1; if [ -e "$STUB_DIR/newest" ]; then cat "$STUB_DIR/newest"; else printf '%s' "${STUB_REVIEWS:-}"; fi ;;
  *"/pulls/7 --jq .state"*) printf '%b\n' "${STUB_NOW-open}" ;;
  *"/pulls/7 "*) printf '%b\n' "${STUB_HEAD-0123456789abcdef0123456789abcdef01234567}${STUB_LABELS:-}" ;;
esac
STUB
printf '#!/usr/bin/env bash\necho "$1" >> "$STUB_DIR/slept"\n' > "$T/bin/sleep"
chmod +x "$T/bin/gh" "$T/bin/sleep"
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

check "every size has its agents, their model and its effort" '[ "$(for size in normal large deep; do SIZE=$size start ""; sed -n "s/^\(agents\|model\|effort\)=//p" <<< "$out" | xargs; done)" = "$(printf "%s\n" "3 claude-sonnet-5-6 medium" "5 claude-opus-5-6 medium" "10 claude-opus-5-6 high")" ]'
# size SIZE LABELS: the size of a review in a repository of that size, with these labels on the pull request.
size() { SIZE=$1 STUB_LABELS=$2 start ""; sed -n 's/^size=//p' <<< "$out"; }
check "a repository that names no size gets a normal review" '[ "$(size "" "")" = normal ]'
check "an unknown size is normal, never more" 'SIZE=huge start "" && grep -qx size=normal <<< "$out" && grep -qx agents=3 <<< "$out" && grep -q "size huge is unknown" "$T/err"'
check "a label counts more than the repository, in both directions" '[ "$(size deep "\nbug\nreview-normal") $(size normal "\nreview-large") $(size large "\nreview-deep")" = "normal large deep" ]'
check "of two labels the larger counts" '[ "$(size normal "\nreview-deep\nreview-large")" = deep ]'
check "the label for another review is no size" '[ "$(size large "\nreview-again")" = large ]'

# allowed MAX STARTS: how many of that many agents may start when all ask at once.
allowed() {
  rm -rf "$T/agents" "$T/allowed"
  for ((n = 0; n < $2; n++)); do
    { if bash "$here/agent-slot.sh" "$1" "$T/agents" 2> "$T/refused"; then echo yes >> "$T/allowed"; fi; } &
  done
  wait
  if [ -e "$T/allowed" ]; then wc -l < "$T/allowed"; else echo 0; fi
}
check "of 12 agents that start at once, 3 may, every time" '[ "$(for try in 1 2 3 4 5 6 7 8; do allowed 3 12; done | xargs)" = "3 3 3 3 3 3 3 3" ]'
check "with fewer than allowed, all may" '[ "$(allowed 10 5)" -eq 5 ]'
check "with none left, Claude is told to do it itself" '[ "$(allowed 0 1)" -eq 0 ] && grep -q "Do the rest yourself" "$T/refused"'
check "the refusal is exit code 2, the only one that stops a start" 'bash "$here/agent-slot.sh" 0 "$T/agents" 2> /dev/null; [ $? -eq 2 ]'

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

# publish RESULT: runs the steps that take what the model returned and publish it. GitHub puts the result into the first one, as one line of JSON.
step_of() { awk -v name="      - name: $1" '$0 == name { step = 1 } step && on { if (!/^          /&& NF) exit; sub(/^          /, ""); print } step && /^        run: \|$/ { on = 1 }' "$here/../workflows/review.yml"; }
step_of "Take the result" > "$T/take-step"
step_of "Publish result" > "$T/publish-step"
publish() {
  rm -f "$T/published" "$T/output" "$T/result.json" "$T/newest" "$T/slept"
  printf '%s' "$1" | jq -Rs . > "$T/json"
  sed -e "/toJSON(/{r $T/json" -e 'd}' "$T/take-step" > "$T/take"
  RUNNER_TEMP="$T" bash -e "$T/take" > "$T/log" 2>&1 || return 1
  SECRET=oauth-secret-1234 HEAD=abc RUNNER_TEMP="$T" GITHUB_OUTPUT="$T/output" bash -e "$T/publish-step" >> "$T/log" 2>&1
}
result() { jq -nc --arg body "$1" '{summary: "1 finding", findings: [{path: "a.ts", line: 3, body: $body}]}'; }
check "a result is published, with its marker and count" 'publish "$(result "wrong <!-- x --> @someone")" && grep -qx count=1 "$T/output" && grep -qF "<!-- claude-review -->" "$T/published" && ! grep -qF "@someone" "$T/published"'
check "a finding that names the beginning of a token is published" 'publish "$(result "accepts any text after sk-ant- or github_pat_")" && [ -s "$T/published" ]'
for token in oauth-secret-1234 sk-ant-oat01-abcdefghijklmnop ghs_abcdefghijklmnopqrst; do
  check "a result with a token is not published: ${token:0:6}" '! publish "$(result "it is $token")" && grep -qx reason=token-in-result "$T/output" && [ ! -e "$T/published" ]'
done
# many COUNT LENGTH: a result with that many findings, each with a body of that length.
many() { jq -nc --argjson n "$1" --argjson length "$2" '{summary: "\($n) findings", findings: [range($n) | {path: "a\(.).ts", line: 3, body: ("x" * $length)}]}'; }
check "all findings are published inline, however many, 25 at once" 'publish "$(many 110 700)" && grep -qx count=110 "$T/output" && [ "$(jq -sc "map(.comments | length)" "$T/published")" = "[25,25,25,25,10]" ] && [ "$(xargs < "$T/slept")" = "20 20 20 20" ]'
check "no finding is published twice or lost" '[ "$(jq -r ".comments[].path" "$T/published" | sort -u | wc -l)" = 110 ]'
check "GitHub gives no answer but has the review: nothing is posted twice" 'STUB_TIMEOUT=1 publish "$(many 60 700)" && [ "$(jq -sc "map(.comments | length)" "$T/published")" = "[25,25,10]" ] && grep -q "example.com/late-3" "$T/summary"'
check "without the list of reviews, nothing is posted that could be there twice" '! STUB_REVIEWS=error publish "$(many 3 700)" && grep -qx reason=publish-failed "$T/output" && [ ! -e "$T/published" ]'
check "no findings: one review with the summary and the marker" 'publish "$(many 0 0)" && [ "$(jq -s length "$T/published")" = 1 ] && jq -r .body "$T/published" | grep -qx "0 findings" && grep -qF "<!-- claude-review -->" "$T/published"'
check "a normal review has no marker of the small one" '! grep -q claude-review-part "$T/published"'
check "the review of what came with a conflict says so, and has both markers" 'PART=true publish "$(many 0 0)" && jq -r .body "$T/published" | head -n 1 | grep -q "^Only what the push changed" && [ "$(jq -r .body "$T/published" | grep -c "^<!-- claude-review\(-part\)\? -->$")" = 2 ]'
check "all findings go on to the fixer" 'publish "$(many 220 700)" && [ "$(sed -n 3p "$T/output" | jq length)" = 220 ]'
check "a line that is not in the diff: all findings are in the text, one review if they fit" 'STUB_OFF_DIFF=1 publish "$(many 3 700)" && [ "$(jq -s length "$T/published")" = 1 ] && [ "$(jq -r .body "$T/published" | grep -c "^- .a[0-9]*.ts:3")" = 3 ]'
check "too long for one comment: several, none over the limit of GitHub, no finding lost" 'STUB_OFF_DIFF=1 publish "$(many 60 2000)" && [ "$(jq -r .body "$T/published" | grep -c "^- .a[0-9]*.ts:3")" = 60 ] && jq -se "length > 2 and all(.[]; .body | length < 65536)" "$T/published" > /dev/null'
check "several comments: only the last has the marker, so a review that broke off does not count" '[ "$(jq -s -c "map(.body | contains(\"<!-- claude-review -->\"))" "$T/published" | tr -d "[]" | tr , "\n" | uniq | xargs)" = "false true" ]'
check "text that looks like the end of the here-document stays text" 'publish "$(result $'"'"'one\nRESULT_END\ntouch "$STUB_DIR/ran"\n$(touch "$STUB_DIR/ran")'"'"')" && [ ! -e "$T/ran" ] && jq -r ".comments[0].body" "$T/published" | grep -qx RESULT_END'
check "no result: the reason is handed on" '! publish "" && grep -qx reason=no-result "$T/output"'
check "an invalid result: the reason is handed on" '! publish "{\"summary\":1}" && grep -qx reason=invalid-result "$T/output"'

echo
if [ "$fails" -eq 0 ]; then echo "all review tests passed"; else echo "$fails review tests failed"; exit 1; fi
