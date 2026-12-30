#!/usr/bin/env bash
# Runs in the job `review`, before the model, in a checkout of HEAD with all branches, if only what a push changed by hand is reviewed.
# Prints the step output `range`, what `git diff` compares for that. merge-gate.sh found the same in the job `judge`, but its tree is only there.
# Env: STATE (of review-start.sh), HEAD, BASE (the base branch), GH_TOKEN GITHUB_REPOSITORY; REMOTE_URL only in tests.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
found=$(since "$(jq -r .head <<< "$STATE")" "$HEAD" "$BASE") || { echo "::error title=claude-review::$found" >&2; exit 1; }
echo "range=${found% *} $HEAD"
