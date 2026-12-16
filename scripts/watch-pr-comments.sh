#!/usr/bin/env bash
#
# watch-pr-comments.sh - wait for the user's next comment or review on open PRs.
#
# Usage: scripts/watch-pr-comments.sh OWNER/REPO SINCE PR [PR...]
#   SINCE  ISO-8601 UTC time (e.g. 2026-12-16T13:28:12Z). Only activity after it counts.
#   PR     PR numbers, oldest first.
#
# Polls every 60s (WATCH_INTERVAL to change). Prints the first new item it finds
# and exits 0; /dev:ship runs it in the background and is re-invoked on exit.
# It reports conversation comments, reviews and inline review comments, with
# the author's login, so the caller can check who wrote it. Comments that start
# with "**Review by Claude**" are skipped: they are Claude's, not the user's.
# Deciding whether a comment is an approval is left to the caller.

set -u

if [ $# -lt 3 ]; then
  echo "usage: $0 OWNER/REPO SINCE PR [PR...]" >&2
  exit 2
fi

repo=$1
since=$2
shift 2
interval=${WATCH_INTERVAL:-60}
skip='startswith("**Review by Claude**") | not'

while :; do
  for n in "$@"; do
    out=$(
      {
        gh api "repos/$repo/issues/$n/comments?since=$since" \
          --jq ".[] | select(.body | $skip) | \"comment \(.user.login) \(.created_at) \(.body)\""
        gh api "repos/$repo/pulls/$n/reviews" \
          --jq ".[] | select(.submitted_at > \"$since\") | select(.body | $skip) | \"review \(.user.login) \(.submitted_at) \(.state) \(.body)\""
        gh api "repos/$repo/pulls/$n/comments?since=$since" \
          --jq ".[] | select(.body | $skip) | \"inline \(.user.login) \(.created_at) \(.path):\(.line) \(.body)\""
      } 2>/dev/null
    )
    if [ -n "$out" ]; then
      echo "PR #$n:"
      echo "$out"
      exit 0
    fi
  done
  sleep "$interval"
done
