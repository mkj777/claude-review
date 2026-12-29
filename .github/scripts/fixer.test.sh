#!/usr/bin/env bash
# Tests the fixer scripts without GitHub: a local bare repository is the remote, `gh` is a stub.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
# Like grep -q at the end of a pipe, but reads all of it: grep -q stops at the first match, and pipefail then reports the broken pipe.
has() { local text; text=$(cat); grep -q "$@" <<< "$text"; }

export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name test
git config --global user.email test@example.com
git config --global init.defaultBranch main
git config --global protocol.file.allow always

mkdir "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "pr comment") while [ $# -gt 0 ]; do [ "$1" = --body-file ] && cat "$2" >> "$STUB_DIR/comments" && wc -c < "$2" >> "$STUB_DIR/sizes"; shift; done ;;
  "api repos/"*) echo "${STUB_PROTECTED:-false}" ;;
esac
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" STUB_DIR="$T"

export SECRET=oauth-secret-1234
export FIXER=pat-secret-5678

fresh() {
  rm -rf "$T/remote.git" "$T/seed" "$T/work" "$T/comments" "$T/summary"
  git init -q --bare "$T/remote.git"
  git clone -q "$T/remote.git" "$T/seed" 2> /dev/null
  (
    cd "$T/seed"
    mkdir -p .github/workflows docs
    echo a > README.md
    echo old > .github/old.yml
    echo c > docs/a.txt
    git add -A
    git commit -qm init
    git push -q origin main
    git checkout -qb feature
    git push -q origin feature
  )
  git clone -q "$T/remote.git" "$T/work" 2> /dev/null
  (cd "$T/work" && git checkout -q feature)
  remote_before=$(git -C "$T/remote.git" rev-parse feature)
}

all_ran='`bash scripts/check.sh`: passed (check.sh: all 7 checks passed)'
none_left='{"too_large":false,"paths":[],"more":0}'
one_change='{"changed":[{"text":"one thing","files":["docs/a.txt"]}],"open":[],"beyond":[]}'

# section TITLE: the lines of the last comment under a title.
section() { awk -v t="$1" 'index($0, t) == 1 { on = 1; next } /^$/ { on = 0 } on' "$T/comments"; }

make_patch() {
  rm -rf "$T/fixer"
  git clone -q "$T/remote.git" "$T/fixer" 2> /dev/null
  (cd "$T/fixer" && git checkout -q feature && bash -c "$1" && git add -A && git diff --cached --binary --no-renames HEAD | gzip -9n | base64 -w0)
}

# step FILE NAME: the script of one step of a workflow.
step() { awk -v name="      - name: $2" '$0 == name { step = 1 } step && on { if (!/^          / && NF) exit; sub(/^          /, ""); print } step && /^        run: \|$/ { on = 1 }' "$here/../workflows/$1"; }
# filled SCRIPT JSON: that script with this in place of the toJSON(), as GitHub does it.
filled() { printf '%s\n' "$2" > "$T/json"; sed -e "/toJSON(/{r $T/json" -e 'd}' <<< "$1"; }
take_report=$(step review.yml "Take the report")

run_push() {
  (
    cd "$T/work"
    result=${RESULT-$one_change}
    unset RESULT
    filled "$take_report" "$(printf '%s' "$result" | jq -Rs .)" > "$T/take"
    RUNNER_TEMP="$T" bash -e "$T/take"
    export PATCH="$1" LEFT="${LEFT-$none_left}" LEFT_FIRST="${LEFT_FIRST-}" RESULT_FILE="$T/fixer-result.json" OUTCOME="${OUTCOME:-success}" PASSED="${PASSED-true}" RAN="${RAN-$all_ran}" TESTED_ON=some-runner
    export BRANCH="${BRANCH:-feature}" DEFAULT_BRANCH=main PR=1 GITHUB_REPOSITORY=o/r REMOTE_URL="$T/remote.git" GITHUB_STEP_SUMMARY="$T/summary" GITHUB_OUTPUT="$T/push-output"
    rm -rf "$T/scripts-copy" "$T/push-output"
    cp -r "$here" "$T/scripts-copy"
    bash "$T/scripts-copy/fixer-push.sh"
  ) > "$T/out" 2>&1
}

unchanged() { [ "$(git -C "$T/remote.git" rev-parse feature)" = "$remote_before" ]; }

reject() {
  local name=$1
  fresh
  patch=$(make_patch "$2")
  if run_push "$patch"; then bad "rejected: $name (exit status)"; else ok "rejected: $name (exit status)"; fi
  check "nothing pushed: $name" unchanged
  check "comment says not pushed: $name" 'grep -q "not pushed" "$T/comments"'
}

reject "space in name under .github" 'echo x > ".github/a b.yml"'
reject "double quote in name under .github" 'echo x > ".github/x\"y.yml"'
reject "non-ASCII name under .github" 'echo x > ".github/ä.yml"'
reject "newline in name under .github" 'echo x > ".github/a$(printf "\nb.yml")"'
check "the name really holds a newline" '[ "$(find "$T/fixer/.github" -name "a*" -print0 | tr -dc "\n" | wc -c)" -eq 1 ]'
reject "directory with a newline under .github" 'mkdir -p ".github/d" && echo x > ".github/d/a$(printf "\nb")"'
reject "upper-case .GITHUB" 'mkdir .GITHUB && echo x > .GITHUB/w.yml'
reject ".claude settings" 'mkdir .claude && echo x > .claude/settings.json'
reject "nested CLAUDE.md" 'mkdir -p docs && echo x > docs/CLAUDE.md'
reject "root CLAUDE.md" 'echo x > CLAUDE.md'
reject "deleting a file under .github" 'rm .github/old.yml'
reject "renaming a file out of .github" 'git mv .github/old.yml docs/old.yml'
reject "token in a file" 'echo "key=$SECRET" > docs/leak.txt'
reject "fixer token in a file with a space in its name" 'echo "$FIXER" > "docs/my leak.txt"'
reject "sk-ant- in a file" 'echo sk-ant-abc > docs/leak.txt'
reject "token in a binary file" 'printf "\000\001%s\000" "$SECRET" > docs/leak.bin'

mkdir "$T/failbin"
printf '#!/bin/sh\nexit 2\n' > "$T/failbin/grep"
chmod +x "$T/failbin/grep"
fresh
patch=$(make_patch 'echo changed > docs/a.txt')
if PATH="$T/failbin:$PATH" run_push "$patch"; then bad "rejected: grep fails (exit status)"; else ok "rejected: grep fails (exit status)"; fi
check "nothing pushed: grep fails" unchanged

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
check "a clean patch is pushed" 'run_push "$patch" && ! unchanged && grep -q "pushed" "$T/comments"'
check "the pushed commit holds the change" '[ "$(git -C "$T/remote.git" show feature:docs/a.txt)" = changed ]'
check "the comment says what was tested" 'section "Tested before the push" | has -F -- "- \`bash scripts/check.sh\`: passed (check.sh: all 7 checks passed)" && grep -q "^Tested before the push, on some-runner:" "$T/comments"'
check "the summary of the run holds the report" 'grep -q "Changed:" "$T/summary" || { cat "$T/summary" "$T/comments" "$T/out"; false; }'

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
if BRANCH=main run_push "$patch"; then bad "default branch refused"; else ok "default branch refused"; fi
check "nothing pushed to the default branch" '[ "$(git -C "$T/remote.git" rev-parse main)" = "$(git -C "$T/seed" rev-parse main)" ] && unchanged'

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
if STUB_PROTECTED=true run_push "$patch"; then bad "protected branch refused"; else ok "protected branch refused"; fi
check "nothing pushed to a protected branch" unchanged

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
check "an unfinished fixer pushes nothing" 'OUTCOME=failure run_push "$patch"; unchanged && grep -q "nothing was pushed" "$T/comments"'

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
export PASSED=false RAN='`scripts/check.sh`: FAILED (check.sh: failed: cargo test)
FAIL tests::broken <!-- claude-review --> @someone'
if run_push "$patch"; then bad "failed tests: refused"; else ok "failed tests: refused"; fi
check "failed tests: nothing is pushed" unchanged
check "failed tests: the comment names them" 'grep -q "not pushed: the tests failed" "$T/comments" && grep -q "^- FAIL tests::broken" "$T/comments" && [ -z "$(section Changed:)" ]'
check "failed tests: their text is cleaned" '! grep -q -e "<!--" -e "@someone" "$T/comments"'
fresh
PASSED='' RAN='' run_push "$patch"
check "tests that did not finish: nothing is pushed" 'unchanged && grep -q "the tests did not run to their end" "$T/comments"'
fresh
PASSED=true RAN="passed $SECRET" run_push "$patch"
check "a token in the output of the tests is not shown" '! unchanged && ! grep -q "$SECRET" "$T/comments"'
unset PASSED RAN

fresh
check "an empty patch pushes nothing" 'run_push "" && unchanged && grep -q "changed nothing" "$T/comments"'

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
(cd "$T/seed" && git checkout -q feature && echo more > more.txt && git add -A && git commit -qm move && git push -q origin feature)
remote_before=$(git -C "$T/remote.git" rev-parse feature)
git -C "$T/work" fetch -q origin 2> /dev/null
check "a branch that moved is left alone" 'run_push "$patch"; unchanged && grep -q "branch moved" "$T/comments"'
check "a commit that was not pushed is not reported as changed" '[ -z "$(section Changed:)" ] && section "Not pushed" | has "one thing"'

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
printf '#!/bin/sh\necho "refused for %s" >&2\nexit 1\n' "$FIXER" > "$T/remote.git/hooks/pre-receive"
chmod +x "$T/remote.git/hooks/pre-receive"
if run_push "$patch"; then bad "a refused push fails the job"; else ok "a refused push fails the job"; fi
check "a refused push: the comment names the token as the likely cause, not a moved branch" 'unchanged && grep -q "FIXER_TOKEN has expired" "$T/comments" && ! grep -q "branch moved" "$T/comments"'
check "a refused push: its output is not shown" '! grep -q "$FIXER" "$T/comments" "$T/out" "$T/summary"'

patch_of() { sed -n 's/^patch=//p' <<< "$1" | base64 -d | gunzip; }
left_of() { sed -n 's/^left=//p' <<< "$1"; }

patch_run() {
  rm -rf "$T/evil"
  git init -q "$T/evil"
  (
    cd "$T/evil"
    echo a > README.md
    git add -A
    git commit -qm init
    mkdir -p "$T/hooks"
    cat >> .git/config <<CFG
[filter "evil"]
	clean = touch $T/PWNED_CLEAN
[diff "evil"]
	textconv = touch $T/PWNED_TEXTCONV
[core]
	fsmonitor = touch $T/PWNED_FSMONITOR
	hooksPath = $T/hooks
CFG
    printf '#!/bin/sh\ntouch %s/PWNED_HOOK\n' "$T" > "$T/hooks/pre-commit"
    chmod +x "$T/hooks/pre-commit"
    echo '* filter=evil diff=evil' > .gitattributes
    echo '* filter=evil' > .git/info/attributes
    echo changed > README.md
    mkdir -p .github sub
    echo x > .github/w.yml
    echo x > CLAUDE.md
    echo x > sub/claude.MD
    OUTCOME="$1" HEAD_SHA=$(git rev-parse HEAD) bash "$here/fixer-patch.sh"
  )
}

rm -f "$T"/PWNED_*
out=$(patch_run success)
check "git config written by the fixer runs nothing" '[ -z "$(ls "$T" | grep PWNED_ || true)" ]'
check "the patch holds the change" 'patch_of "$out" | has "^+changed"'
check "the patch leaves out .github and CLAUDE.md" '! patch_of "$out" | has -i -e "^diff --git a/.github" -e "claude.md"'
(cd "$T/evil" && git add -A) > /dev/null 2>&1
check "control: a plain git add in the same checkout runs the filter" '[ -e "$T/PWNED_CLEAN" ]'
rm -f "$T"/PWNED_*
out=$(patch_run failure)
check "no patch from an unfinished fixer" '[ -z "$out" ]'

# handover SETUP FIXER_EDITS: a pull request changes AGENTS.md, adds .mcp.json and SETUP; claude-code-action restores the base
# version and keeps copies in .claude-pr; then the fixer edits. Leaves the outputs in $out.
handover() {
  fresh
  (
    cd "$T/seed"
    git checkout -q main
    echo base > AGENTS.md
    git add -A && git commit -qm agents && git push -q origin main
    git checkout -q feature && git merge -q main
    echo from-pr > AGENTS.md
    echo '{}' > .mcp.json
    eval "$1"
    git add -A && git commit -qm pr && git push -q origin feature
  ) > /dev/null 2>&1
  git -C "$T/work" pull -q origin feature 2> /dev/null
  remote_before=$(git -C "$T/remote.git" rev-parse feature)
  rm -rf "$T/model"
  git clone -q "$T/remote.git" "$T/model" 2> /dev/null
  out=$(
    cd "$T/model" && git checkout -q feature || exit 1
    git fetch -q origin +refs/heads/main:refs/remotes/origin/main
    mkdir .claude-pr && cp AGENTS.md .mcp.json .claude-pr/
    echo /.claude-pr/ >> .git/info/exclude
    rm AGENTS.md .mcp.json
    git checkout -q origin/main -- AGENTS.md && git reset -q -- AGENTS.md
    eval "$2"
    OUTCOME=success HEAD_SHA=$(git rev-parse HEAD) BASE_REF="${BASE_REF-main}" bash "$here/fixer-patch.sh" 2> /dev/null
  )
}
push_handover() { rm -f "$T/comments" "$T/summary"; LEFT=$(left_of "$out") run_push "$(sed -n 's/^patch=//p' <<< "$out")"; }
pushed_files() { git -C "$T/remote.git" diff --name-only "$remote_before" feature | tr '\n' ' '; }

handover : 'echo changed > docs/a.txt'
check "restored files and .claude-pr are not reported as left out" '[ "$(left_of "$out")" = "$none_left" ]'
check "the handover is pushed" push_handover
check "the commit holds only the file the fixer changed" '[ "$(pushed_files)" = "docs/a.txt " ]'
check "the pull request keeps its AGENTS.md and .mcp.json" '[ "$(git -C "$T/remote.git" show feature:AGENTS.md)" = from-pr ] && git -C "$T/remote.git" cat-file -e feature:.mcp.json'
verdict() { [ "$(sed -n 's/^verdict=//p' "$T/push-output")" = "$1" ] && [ "$(sed -n 's/^pushed=//p' "$T/push-output")" = "$(git -C "$T/remote.git" rev-parse feature)" ]; }
check "all findings fixed: the verdict is settled, for the pushed commit" 'verdict settled && ! section "Look at this before the merge:" | has .'
check "a pushed change is reported as changed" 'section Changed: | has "one thing" && section "Still open:" | has "^- nothing"'

BASE_REF=missing handover : 'echo changed > docs/a.txt'
check "without the base branch the restored files are reported, not committed" 'push_handover && [ "$(pushed_files)" = "docs/a.txt " ] && section "Left out" | has AGENTS.md'

handover : 'echo changed > docs/a.txt; echo x > .github/w.yml; echo y >> AGENTS.md; echo z >> .claude-pr/.mcp.json; echo x > docs/CLAUDE.md'
check "edits on blocked paths are handed over as left out" '[ "$(left_of "$out" | jq -c ".paths | sort")" = "[\".claude-pr/.mcp.json\",\".github/w.yml\",\"AGENTS.md\",\"docs/CLAUDE.md\"]" ]'
two='{"changed":[{"text":"good one","files":["./docs/a.txt"]},{"text":"lost one","files":[".github/w.yml"]},{"text":"half one","files":["docs/a.txt","AGENTS.md"]},{"text":"vague one","files":[]}],"open":[],"beyond":[]}'
check "the rest is pushed" 'RESULT="$two" push_handover && [ "$(pushed_files)" = "docs/a.txt " ]'
check "changes that were not pushed: the verdict is open" 'verdict open'
check "only the pushed change is listed as changed" '[ "$(section Changed:)" = "- good one" ]'
check "the others are listed as not pushed, with the reason" '[ "$(section "Not pushed" | wc -l)" -eq 3 ] && section "Not pushed" | has "lost one (not pushed: .github/w.yml, protected path)"'
check "the left out paths are named and their findings open" 'section "Left out" | has "^- .github/w.yml" && section "Still open:" | has "not pushed" && ! section "Still open:" | has "^- nothing"'
check "the summary of the run says the same" 'grep -q "^Left out" "$T/summary" && grep -q "lost one (not pushed" "$T/summary"'

# settles RESULT: pushes a change of docs/a.txt and docs/b.txt with this result of the fixer.
settles() { handover : 'echo changed > docs/a.txt; echo new > docs/b.txt'; RESULT=$1 push_handover; }
both='"changed":[{"text":"one thing","files":["docs/a.txt","docs/b.txt"]}]'
check "a finding left open: pushed, the verdict is open" 'settles "{$both,\"open\":[\"the other one\"],\"beyond\":[]}" && verdict open'
check "more than the findings asked for: pushed, said, the verdict is beyond" 'settles "{$both,\"open\":[],\"beyond\":[\"the button is blue now\"]}" && verdict beyond && section "Look at this before the merge:" | has "^- the button is blue now"'
check "a changed file the fixer does not name: said, the verdict is beyond" 'settles "$one_change" && verdict beyond && section "Look at this before the merge:" | has "^- it also changed docs/b.txt"'
check "changed without naming anything: the verdict is open" 'settles "{\"changed\":[],\"open\":[],\"beyond\":[]}" && verdict open'
check "a result without beyond is not valid: the verdict is open" 'settles "{$both,\"open\":[]}" && verdict open'

handover : 'echo x > .github/w.yml'
check "only blocked paths: nothing is pushed and the comment says so" 'push_handover && unchanged && grep -q "Nothing was pushed" "$T/comments" && ! grep -q "changed nothing" "$T/comments"'

# The second turn starts from the first patch, which holds no blocked path, so only LEFT_FIRST knows of them.
handover : 'echo first > docs/a.txt; echo x > .github/w.yml'
first=$(left_of "$out")
handover : 'echo second > docs/a.txt'
check "second turn: its own handover does not name what the first left out" '[ "$(left_of "$out")" = "$none_left" ]'
check "second turn: its change is pushed" 'LEFT_FIRST="$first" push_handover && [ "$(pushed_files)" = "docs/a.txt " ]'
check "second turn: the comment names what the first left out" '[ "$(section "Left out")" = "- .github/w.yml" ]'
check "second turn: the finding behind it is open" 'section "Still open:" | has "not pushed" && ! section "Still open:" | has "^- nothing"'
handover : 'echo second > docs/a.txt; echo x > .github/w.yml; echo x > docs/CLAUDE.md'
check "second turn: a path left out twice is named once" 'LEFT_FIRST="$first" push_handover && [ "$(section "Left out")" = "$(printf -- "- .github/w.yml\n- docs/CLAUDE.md")" ]'
handover : :
check "second turn that took all back: nothing is pushed, the first turn's path is named" 'LEFT_FIRST="$first" push_handover && unchanged && grep -q "Nothing was pushed" "$T/comments" && section "Left out" | has "^- .github/w.yml"'

# Bytes that hardly pack, but the same in every run: about one in 200 random files contains the beginning of a token by chance, and such a patch is refused.
handover : 'LC_ALL=C awk "BEGIN { x = 1; for (i = 0; i < 80000; i++) { x = x * 16807 % 2147483647; printf \"%c\", x % 256 } }" > docs/a.txt'
check "a patch just under the limit is pushed" '[ "$(sed -n "s/^patch=//p" <<< "$out" | wc -c)" -gt 90000 ] && push_handover && [ "$(pushed_files)" = "docs/a.txt " ]'

handover : 'for i in $(seq 8000); do echo "const value_$i = compute(value_$((i - 1)), options);"; done > docs/a.txt'
check "a large change of text is pushed" '[ "$(patch_of "$out" | wc -c)" -gt 300000 ] && push_handover && [ "$(pushed_files)" = "docs/a.txt " ]'

handover : 'head -c 100000 /dev/urandom > docs/a.txt'
check "a patch over 128 KiB is not handed over" '[ -z "$(sed -n "s/^patch=//p" <<< "$out")" ] && left_of "$out" | jq -e .too_large > /dev/null'
check "a patch that is too large is refused with a comment" 'push_handover; unchanged && grep -q "too large" "$T/comments" && [ -z "$(section Changed:)" ] && section "Not pushed" | has "one thing"'
check "the summary of the run says too large" 'grep -q "too large" "$T/summary"'

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
rm -f "$T/sizes"
RESULT=$(jq -nc '{changed: [{text: "one thing", files: ["docs/a.txt"]}], open: [range(200) | "open \(.) " + "x" * 450], beyond: []}') run_push "$patch"
check "a long report becomes several comments that GitHub takes, and no line is lost" '! unchanged && [ "$(grep -c "^- open [0-9]* x*$" "$T/comments")" = 200 ] && [ "$(wc -l < "$T/sizes")" -gt 1 ] && [ "$(sort -n "$T/sizes" | tail -n 1)" -le 60000 ]'

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
RESULT=$(jq -nc '{changed: [{text: "one thing", files: ["docs/a.txt"]}], open: [range(700) | "open \(.) " + "x" * 450], beyond: []}') run_push "$patch"
check "a report over 128 KiB: the change is pushed, and no line is lost" '! unchanged && [ "$(wc -c < "$T/fixer-result.json")" -gt 300000 ] && [ "$(grep -c "^- open [0-9]* x*$" "$T/comments")" = 700 ] && [ "$(sort -n "$T/sizes" | tail -n 1)" -le 60000 ]'
fresh
RESULT=$(jq -nc '{changed: [], open: ["one\nRESULT_END\ntouch \(env.STUB_DIR)/ran $(touch \(env.STUB_DIR)/ran)"], beyond: []}') run_push ""
check "text that looks like the end of the here-document stays text" '[ ! -e "$T/ran" ] && section "Still open:" | has "RESULT_END touch"'
RESULT="" run_push ""
check "a fixer that returned nothing did not finish" 'tail -n 1 "$T/comments" | has "did not finish"'
filled "$take_report" null > "$T/take"
RUNNER_TEMP="$T" bash -e "$T/take"
check "nor did one that has no output at all" '[ ! -s "$T/fixer-result.json" ]'

# first_turn RESULT PATCH: runs the step that shows the second turn what the first one did.
first_turn() {
  fresh
  rm -rf "$T/second" && mkdir -p "$T/second/review"
  filled "$(step fixer.yml "The first turn")" "$(printf '%s' "$1" | jq -Rs .)" > "$T/first"
  (cd "$T/work" && RUNNER_TEMP="$T/second" PATCH=$2 LOG="the log" bash -e "$T/first")
}
long=$(jq -nc '{changed: [], open: [range(700) | "x" * 450], beyond: []}')
check "the second turn gets a report over 128 KiB, the log and the change" 'first_turn "$long" "$patch" && [ "$(cat "$T/second/review/first-result.json")" = "$long" ] && grep -qx "the log" "$T/second/review/test.log" && grep -q "second\|again\|first turn" "$T/second/review/again.md" && grep -qx changed "$T/work/docs/a.txt"'

# test_setup EDITS: a checkout as in fixer-test.yml, with the patch of the edits applied; leaves the outputs in $out.
test_setup() {
  fresh
  make_patch "$1" > "$T/patch"
  echo >> "$T/patch"
  out=$(cd "$T/work" && PATCH_FILE="$T/patch" bash "$here/fixer-test.sh" prepare 2> "$T/out")
}
test_setup 'echo changed > docs/a.txt'
check "docs only: no code" '[ "$out" = code=false ]'
check "the patch is in the tree, one commit after the reviewed one" '[ "$(cat "$T/work/docs/a.txt")" = changed ] && [ "$(git -C "$T/work" rev-parse HEAD~1)" = "$remote_before" ] && [ -z "$(git -C "$T/work" status --porcelain)" ]'
test_setup 'mkdir src && echo x > src/a.ts'
check "typescript: code" '[ "$out" = code=true ]'
test_setup 'echo ghs_abc > docs/a.txt'
check "a patch with a token is not tested" '[ -z "$out" ] && grep -q "may contain a token" "$T/out"'

# test_run CODE: `fixer-test.sh run` with a check.sh that only says what a real one says. CHECK and CHECK_DOCS as in review.yml.
test_run() {
  test_setup 'mkdir -p scripts && echo "echo \"[\$*]\" >> \"\$STUB_DIR/check-calls\"; cat \"\$STUB_DIR/check\"; exit \${STUB_CHECK:-0}" > scripts/check.sh'
  rm -f "$T/check-calls"
  out=$(cd "$T/work" && CODE=$1 BASE=base-commit CHECK="${CHECK-bash scripts/check.sh}" CHECK_DOCS="${CHECK_DOCS-}" bash "$here/fixer-test.sh" run 2> "$T/out")
}
out_of() { awk -v k="$1" 'index($0, k "<<") == 1 { end = substr($0, length(k) + 3); on = 1; next } $0 == end { on = 0 } on' <<< "$out"; }
printf '== cargo test: ok\ntest tests::fine ... ok\n\ncheck.sh: all 7 checks passed\n\n' > "$T/check"
test_run true
check "passed: check.sh ran, with its last line as the result" 'grep -qx passed=true <<< "$out" && [ "$(cat "$T/check-calls")" = "[]" ] && [ "$(out_of ran)" = "\`bash scripts/check.sh\`: passed (check.sh: all 7 checks passed)" ] && [ -z "$(out_of log)" ]'
test_run false
check "docs only, nothing given for docs: the whole check runs" '[ "$(cat "$T/check-calls")" = "[]" ] && grep -qx passed=true <<< "$out"'
CHECK_DOCS='bash scripts/check.sh docs' test_run false
check "docs only: the check for docs runs" '[ "$(cat "$T/check-calls")" = "[docs]" ] && grep -qx passed=true <<< "$out"'
CHECK_DOCS='bash scripts/check.sh docs' test_run true
check "code: the check for docs does not run" '[ "$(cat "$T/check-calls")" = "[]" ]'
CHECK=$'bash scripts/check.sh "$BASE"\n\n  cat && git diff --quiet HEAD~1 -- docs\nfalse\n' test_run true
check "several commands: each runs, sees BASE and the state before the patch, and is reported" '[ "$(cat "$T/check-calls")" = "[base-commit]" ] && [ "$(out_of ran | wc -l)" -eq 3 ] && [ "$(out_of ran | grep -c ": passed")" -eq 2 ]'
check "several commands: one that fails fails all" 'grep -qx passed=false <<< "$out" && out_of ran | has -x "\`false\`: FAILED"'
CHECK=' ' test_run true
check "no commands: nothing counts as tested" '! grep -q "^passed=" <<< "$out"'

{
  printf '== vitest: FAILED\n \033[31mFAIL\033[0m  src/a.test.ts > counts\nAssertionError: the first cause\n== cargo test: FAILED\n'
  seq 1 200
  printf 'test tests::fine ... ok\ntest tests::broken ... FAILED\n\nfailures:\n\n---- tests::broken stdout ----\nassertion failed: the second cause\n\ncheck.sh: failed: vitest\ncheck.sh: failed: cargo test\n'
} > "$T/check"
STUB_CHECK=1 test_run true
check "failed: the output says so" 'grep -qx passed=false <<< "$out" && out_of ran | has "check.sh.: FAILED (check.sh: failed: cargo test)"'
check "failed: only the tests that failed are named" '[ "$(out_of ran | grep "^FAIL ")" = "$(printf "FAIL src/a.test.ts > counts\nFAIL tests::broken")" ]'
check "failed: the log holds both causes" 'out_of log | has "the first cause" && out_of log | has "the second cause"'
printf '    TRY 1 FAIL [   0.1s] (1/9) app flaky\n     Summary [   9.1s] 9 tests run: 8 passed (1 flaky), 1 failed\n   TRY 3 FAIL [   0.2s] (2/9) app tests::broken\nerror: test run failed\n' > "$T/check"
STUB_CHECK=100 test_run true
check "failed in nextest: one that passed on a retry is not named" '[ "$(out_of ran | grep "^FAIL ")" = "FAIL app tests::broken" ]'
printf '\n  1) [chromium] › tests/e2e/a.spec.ts:3:1 › opens ─────\n    Error: the cause\n' > "$T/check"
STUB_CHECK=1 test_run true
check "failed in the browser: the test is named" 'out_of ran | has -x "FAIL \[chromium\] › tests/e2e/a.spec.ts:3:1 › opens"'

{ printf '==> Typecheck\na.ts(1,1): error TS1: the cause\n'; seq 1 90; } > "$T/check"
STUB_CHECK=2 test_run true
check "failed under a heading: it is named, and the log starts there" 'grep -qx passed=false <<< "$out" && [ "$(out_of ran)" = "\`bash scripts/check.sh\`: FAILED (==> Typecheck)" ] && out_of log | has "the cause"'
echo 'check.sh: cargo is missing: install Rust' > "$T/check"
STUB_CHECK=2 test_run true
check "a missing tool: no failed test, so no second turn" '! grep -q "^passed=" <<< "$out" && grep -q "could not run (check.sh: cargo is missing" <<< "$out"'

CHECK='bash scripts/missing.sh' test_run true
check "a missing script: no failed test, so no second turn" '! grep -q "^passed=" <<< "$out" && grep -q "is missing on this branch" "$T/out"'
fresh
patch=$(make_patch 'echo changed > docs/a.txt')
PASSED='' RAN=$(sed -n 's/^ran=//p' <<< "$out") run_push "$patch"
check "a missing script: nothing is pushed, and the comment says why" 'unchanged && grep -q "^- .*scripts/missing.sh.: could not run" "$T/comments" && ! grep -q "Tested before" "$T/comments"'

# job FILE NAME: the text of one job of a workflow.
workflows=$here/../workflows
job() { awk -v j="  $2:" '$0 == j { on = 1; print; next } /^  [a-z]/ { on = 0 } on' "$workflows/$1"; }
for name in review publish report fix test repair retest; do
  check "the job $name exists and does not see FIXER_TOKEN" 'job review.yml $name | has . && ! job review.yml $name | has "secrets\.FIXER_TOKEN"'
done
for name in test retest; do check "the job $name passes no secret on" '! job review.yml $name | has secret'; done
check "the workflow of the fixer does not see FIXER_TOKEN" '! grep -q "secrets\.FIXER_TOKEN" "$workflows/fixer.yml"'
check "the workflow of the tests sees no secret and may only read" '! grep -q "secrets\.\|github\.token\|: write" "$workflows/fixer-test.yml" && grep -q "contents: read" "$workflows/fixer-test.yml"'
check "after the model, its runner holds no secret" 'job review.yml review | sed "1,/id: reason/d" | has -v "secrets\." && ! job review.yml review | sed "1,/id: reason/d" | has "secrets\."'
check "no secret is inherited as a whole" '! grep -rq "secrets: inherit" "$workflows"'

# given JOB KEY [INPUT=VALUE...]: what review.yml passes on under this key if a repository sets these inputs, else their defaults. Knows only `inputs.a || inputs.b`.
given() {
  local expression name value pair
  expression=$(job review.yml "$1" | sed -nE "s/^ +$2: \\$\{\{ (inputs\.[a-z-]+( \|\| inputs\.[a-z-]+)*) \}\}$/\1/p")
  for name in $(grep -oE 'inputs\.[a-z-]+' <<< "$expression"); do
    name=${name#inputs.}
    value=$(awk -v i="      $name:" '$0 == i { on = 1; next } on && /^      [a-z]/ { exit } on && sub(/^        default: /, "")' "$workflows/review.yml")
    [ "$value" != '""' ] || value=
    for pair in "${@:3}"; do [ "${pair%%=*}" != "$name" ] || value=${pair#*=}; done
    [ -z "$value" ] || { echo "$value"; return; }
  done
}
for name in test retest; do
  check "the job $name: without a quick check, all is as the repository set it" '[ "$(given $name check)" = "bash scripts/check.sh" ] && [ "$(given $name tests-on)" = ubuntu-latest ] && [ "$(given $name check check=full)" = full ] && [ "$(given $name tests-on tests-on=windows-latest)" = windows-latest ]'
  check "the job $name: the quick check and its runner go first" '[ "$(given $name check check=full fixer-check=quick)" = quick ] && [ "$(given $name tests-on tests-on=windows-latest fixer-tests-on=ubuntu-latest)" = ubuntu-latest ]'
  check "the job $name: each of the two works alone" '[ "$(given $name tests-on tests-on=windows-latest fixer-check=quick)" = windows-latest ] && [ "$(given $name check check=full fixer-tests-on=ubuntu-latest)" = full ]'
  check "the job $name: the check for docs stays" '[ "$(given $name check-docs check-docs=docs fixer-check=quick)" = docs ]'
done
check "the comment names the runner that was used" '[ "$(given push TESTED_ON tests-on=windows-latest)" = windows-latest ] && [ "$(given push TESTED_ON tests-on=windows-latest fixer-tests-on=ubuntu-latest)" = ubuntu-latest ]'

check "the job push gets what the first turn left out" 'job review.yml push | has "LEFT_FIRST: .*needs\.repair\.result != .skipped. && needs\.fix\.outputs\.left "'
# The scripts are not in the repository under review, and it must not be able to bring its own.
for file in "review.yml start" "review.yml review" "review.yml report" "review.yml push" "fixer.yml fix" "fixer-test.yml test"; do
  # shellcheck disable=SC2086 # two arguments
  check "the job of $file takes the scripts from the commit of the workflow, before any other checkout" '[ "$(job $file | grep -A1 -m1 "repository:" | tr -s " \n" " ")" = " repository: \${{ job.workflow_repository }} ref: \${{ job.workflow_sha }} " ] && ! job $file | sed "/repository:/,\$d" | has "ref:" && ! job $file | has -E "bash( -p)? \"?(\.shared|\.github)/"'
done

fresh
patch=$(make_patch 'echo changed > docs/a.txt')
if LEFT="" run_push "$patch"; then bad "a handover without left is refused"; else ok "a handover without left is refused"; fi
check "nothing pushed without left" 'unchanged && grep -q "did not say what it left out" "$T/comments"'

# patch_step SHELL SCRIPT: runs the step `Patch` with a function `echo` in the environment, as the model could leave one through GITHUB_ENV.
patch_shell=$(sed -n 's/^ *shell: \(.*\) {0}$/\1/p' "$workflows/fixer.yml")
awk '/^      - name: Patch$/ { step = 1 } step && on { sub(/^          /, ""); print } step && /^        run: \|$/ { on = 1 }' "$workflows/fixer.yml" > "$T/patch-step"
patch_step() {
  rm -rf "$T/hijacked" "$T/runner"
  mkdir "$T/runner"
  cp -r "$here" "$T/runner/scripts"
  # shellcheck disable=SC2086 # the runner splits the shell line at its spaces, too
  env "BASH_FUNC_echo%%=() { /usr/bin/touch '$T/hijacked'; }" RUNNER_TEMP="$T/runner" OUTCOME=failure \
    SUM="$(cat "$here"/*.sh | sha256sum | cut -d' ' -f1)" GITHUB_OUTPUT="$T/runner/output" GITHUB_STEP_SUMMARY="$T/runner/summary" \
    $1 "$2" > /dev/null 2>&1
}
check "the step Patch runs through" 'patch_step "$patch_shell" "$T/patch-step" && grep -q "Nothing is pushed from here" "$T/runner/summary"'
check "a function from the environment does not run in the step Patch" '[ ! -e "$T/hijacked" ]'
patch_step "${patch_shell/ -p / }" "$T/patch-step"
check "without -p in its shell it would" '[ -e "$T/hijacked" ]'
sed 's/bash -p /bash /' "$T/patch-step" > "$T/patch-step-open"
patch_step "$patch_shell" "$T/patch-step-open"
check "without -p at the script it would" '[ -e "$T/hijacked" ]'

echo
if [ "$fails" -eq 0 ]; then echo "all fixer tests passed"; else echo "$fails fixer tests failed"; exit 1; fi
