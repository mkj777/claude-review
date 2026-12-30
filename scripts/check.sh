#!/usr/bin/env bash
# Checks everything here that runs without GitHub: the workflows, the scripts and what connect.mjs writes. Needs docker, node and jq.
set -uo pipefail
shopt -s extglob
cd "$(dirname "$0")/.." || exit 2

# Holds actionlint and shellcheck.
ACTIONLINT=rhysd/actionlint:1.7.12@sha256:b1934ee5f1c509618f2508e6eb47ee0d3520686341fec936f3b79331f9315667
box() { MSYS_NO_PATHCONV=1 docker run --rm -i -v "$PWD:/repo:ro" -w /repo "$@"; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
names=() pids=()
part() {
  local name=$1
  shift
  "$@" > "$tmp/${#names[@]}.log" 2>&1 &
  names+=("$name")
  pids+=($!)
}

callers() {
  node connect.mjs print | box "$ACTIONLINT" -color - \
    && node connect.mjs print --by-label --check $'pnpm lint\npnpm test' --tests-on windows-latest --size deep | box "$ACTIONLINT" -color -
}
# On Windows the tests run in a container: the fixer's create file names that it does not allow, and all of them start many processes, which is slow there.
# Not started in the repository: in a worktree, its .git names a folder that the container does not have.
case "$(uname -s)" in
  MINGW* | MSYS*)
    docker build -q -t claude-review-check - <<< $'FROM ubuntu:26.04\nRUN apt-get update && apt-get install -y --no-install-recommends git jq' > /dev/null || exit 1
    linux() { box -w / claude-review-check bash "/repo/$1"; } ;;
  *) linux() { bash "$1"; } ;;
esac
part "actionlint" box "$ACTIONLINT" -color
part "shellcheck" box --entrypoint shellcheck "$ACTIONLINT" -S warning -x -P .github/scripts scripts/check.sh .github/scripts/!(*.test).sh
part "files of connect.mjs" callers
part "review scripts" linux .github/scripts/review.test.sh
part "merge script" linux .github/scripts/merge.test.sh
part "merge after a fix" linux .github/scripts/merge-follow.test.sh
part "merge gate" linux .github/scripts/merge-gate.test.sh
part "lock of the merge" linux .github/scripts/gate.test.sh
part "connect.mjs" node --test scripts/connect.test.mjs
part "fixer scripts" linux .github/scripts/fixer.test.sh

failed=()
for i in "${!names[@]}"; do
  if wait "${pids[$i]}"; then result=ok; else result=FAILED; failed+=("${names[$i]}"); fi
  echo "== ${names[$i]}: $result"
  [ "$result" = ok ] || cat "$tmp/$i.log"
done
echo
if [ ${#failed[@]} -eq 0 ]; then echo "check.sh: all ${#names[@]} checks passed"; exit 0; fi
printf 'check.sh: failed: %s\n' "${failed[@]}"
exit 1
