#!/usr/bin/env bash
# Prints what the fixer reported, cleaned like every text of the model, checked against what was pushed.
# With the argument `verdict` it prints one word instead: `open` (findings are left), `look` (none, but the user should look at something first) or `settled`.
# Env: RESULT_FILE (what the fixer returned) OUTCOME, LEFT (the output `left` of fixer-patch.sh), PUSHED (a file with the pushed names, NUL-separated; none if nothing was pushed).
set -uo pipefail
. "$(dirname "$0")/lib.sh"
all_open() { if [ "$mode" = verdict ]; then echo open; else echo "$1"; fi; exit 0; }
mode=${1:-report}
RESULT=$(cat "${RESULT_FILE:-/dev/null}")

if [ "${OUTCOME:-}" != success ] || [ -z "${RESULT:-}" ]; then
  all_open "The fixer did not finish; treat every finding as open."
fi
if ! jq -e '(.changed | type == "array" and all(.[]; (.text | type == "string") and (.files | type == "array" and all(.[]; type == "string"))))
  and ([.open, .good_to_know, .look_first] | all(.[]; type == "array" and all(.[]; type == "string")))' <<< "$RESULT" > /dev/null 2>&1; then
  all_open "The fixer's result is not valid; treat every finding as open."
fi
if unsafe <<< "$RESULT${LEFT:-}"; then
  all_open "The fixer's result is not shown, as it may contain a token; treat every finding as open."
fi

# A change counts as pushed only if every file it names is in the commit.
jq -r --arg mode "$mode" --arg root "${GITHUB_WORKSPACE:-}/" --argjson left "${LEFT:-null}" --rawfile pushed "${PUSHED:-/dev/null}" '
  def flat: gsub("\\s+"; " ");
  def section($title; $lines): if ($lines | length) > 0 then $title, ($lines[] | "- " + flat), "" else empty end;
  ($left.paths // []) as $blocked
  | ($pushed | split("\u0000")) as $names
  | [.changed[] | (.files | map(ltrimstr($root) | ltrimstr("./"))) as $files | {text, files: $files, missing: ($files - $names)}] as $all
  | [$all[] | select(.files != [] and .missing == [])] as $done
  | ($all - $done) as $lost
  | (.open + (if $lost != [] or $blocked != [] then ["the findings behind every change that was not pushed"] else [] end)) as $open
  | ($names - [""] - [$all[].files[]]) as $unnamed
  | (if $names == [] then [] else .look_first + (if $unnamed != [] then ["it also changed " + ($unnamed | join(", ") | .[0:300])] else [] end) end) as $look
  | (if $names == [] then [] else .good_to_know end) as $know
  | if $mode == "verdict" then (if $open != [] or $done == [] then "open" elif $look != [] then "look" else "settled" end) else
    section("Changed:"; [$done[].text]),
    section("Look at this before the merge:"; $look),
    section("Good to know:"; $know),
    section("Not pushed or only in part, the findings are open:"; [$lost[] | .text[0:300] + " ("
      + (if .files == [] then "names no file"
         else "not pushed: " + ([.missing[] | . as $f | $f + (if $blocked | index([$f]) then ", protected path" else "" end)] | join("; ") | .[0:180]) end) + ")"]),
    section("Left out, as the fixer may not change these paths:"; [$blocked[]] + (if ($left.more // 0) > 0 then ["\($left.more) more"] else [] end)),
    section("Still open:"; if $open == [] then ["nothing"] else $open end)
  end
' <<< "$RESULT" | clean
