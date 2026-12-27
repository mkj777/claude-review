#!/usr/bin/env bash
# A hook that runs before Claude starts an agent: lets MAX of them start in one review and refuses the rest.
# Claude Code itself only limits how many run at the same time.
# Usage: agent-slot.sh MAX DIR. Every start takes a file in DIR, and of several starts at once only one can create it:
# with noclobber, bash itself creates it exclusively. The mkdir of Ubuntu 26.04 lets several succeed for one directory.
set -u -o noclobber

mkdir -p "$2"
for ((i = 1; i <= $1; i++)); do
  if { : > "$2/$i"; } 2> /dev/null; then exit 0; fi
done
echo "This review may start $1 agents, and there is none left. Do the rest yourself." >&2
exit 2
