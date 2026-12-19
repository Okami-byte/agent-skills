#!/usr/bin/env bash
#
# watch-pr-comments.sh - wait for the user's next comment or review on open PRs.
#
# Usage: scripts/watch-pr-comments.sh OWNER/REPO SINCE PR [PR...]
#   SINCE  ISO-8601 UTC time (e.g. 2026-12-16T13:28:12Z). Only activity after it counts.
#   PR     PR numbers, oldest first.
#
# Prints the first new item it finds and exits 0; /dev:ship runs it in the
# background and is re-invoked on exit. It reports conversation comments,
# reviews and inline review comments, with the author's login, so the caller
# can check who wrote it. Comments that start with "**Review by Claude**" are
# skipped: they are Claude's, not the user's. Deciding whether a comment is an
# approval is left to the caller.
#
# How it waits: it checks the PRs through the API, then waits on
# `gh event listen` (one listener per PR), so a new comment or review wakes it
# within seconds. Events can be missed while a listener reconnects, so it also
# re-checks through the API every WATCH_INTERVAL seconds (default 300) when no
# event arrives. If `gh event listen` is missing or fails (an old gh, or a host
# other than github.com), it falls back to plain polling every WATCH_INTERVAL.
#
# It gives up after WATCH_TIMEOUT seconds (default 14400, 4h): it prints
# "timeout" and exits 8, so a forgotten watcher doesn't run forever.
#
# It only watches PRs that are still open. Once every PR it was given has been
# merged or closed, it prints "no open PRs" and exits 3: with nothing left to
# wait on, it shouldn't keep running. A PR whose state can't be read (say, the
# network is down) counts as open, so a hiccup doesn't end the watch.

set -u

if [ $# -lt 3 ]; then
  echo "usage: $0 OWNER/REPO SINCE PR [PR...]" >&2
  exit 2
fi

repo=$1
since=$2
shift 2
interval=${WATCH_INTERVAL:-300}
timeout=${WATCH_TIMEOUT:-14400}
skip='startswith("**Review by Claude**") | not'
events=com.github.pull_request.comment.created.v1,com.github.pull_request.review.submitted.v1,com.github.pull_request.state.changed.v1
start=$SECONDS

listeners=()
stop_listeners() {
  if [ ${#listeners[@]} -gt 0 ]; then
    kill "${listeners[@]}" 2>/dev/null
    wait "${listeners[@]}" 2>/dev/null
  fi
  listeners=()
}
trap stop_listeners EXIT
trap 'exit 130' INT TERM

check() {
  local n out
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
      return 0
    fi
  done
  return 1
}

use_events=1
gh event listen --help >/dev/null 2>&1 || use_events=0

# Wait up to $1 seconds for an event on any of the PRs that follow. Only local
# process checks happen while waiting, no API calls. A listener that exits 0
# saw an event; 8 is its own timeout; anything else means events don't work
# here, so switch to polling for the rest of the run.
wait_for_event() {
  local secs=$1 n p status deadline
  shift
  deadline=$((SECONDS + secs))
  listeners=()
  for n in "$@"; do
    gh event listen --resource "https://github.com/$repo/pull/$n" \
      --event "$events" --timeout "${secs}s" >/dev/null 2>&1 &
    listeners+=($!)
  done
  while [ "$SECONDS" -lt "$deadline" ]; do
    sleep 2
    for p in "${listeners[@]}"; do
      kill -0 "$p" 2>/dev/null && continue
      wait "$p"
      status=$?
      stop_listeners
      case "$status" in
        0) sleep 3 ;; # give the API a moment to show the new comment
        8) ;;
        *)
          use_events=0
          sleep $((deadline > SECONDS ? deadline - SECONDS : 0))
          ;;
      esac
      return
    done
  done
  stop_listeners
}

# Print the PRs that are still open; unreadable ones count as open.
open_prs() {
  local n state
  for n in "$@"; do
    state=$(gh api "repos/$repo/pulls/$n" --jq .state 2>/dev/null) || state=open
    [ "$state" = closed ] || echo "$n"
  done
}

while :; do
  check "$@" && exit 0
  # shellcheck disable=SC2046 # PR numbers, one per line
  set -- $(open_prs "$@")
  if [ $# -eq 0 ]; then
    echo "no open PRs"
    exit 3
  fi
  left=$((timeout - (SECONDS - start)))
  if [ "$left" -le 0 ]; then
    echo "timeout"
    exit 8
  fi
  secs=$interval
  [ "$left" -lt "$secs" ] && secs=$left
  if [ "$use_events" -eq 1 ]; then
    wait_for_event "$secs" "$@"
  else
    sleep "$secs"
  fi
done
