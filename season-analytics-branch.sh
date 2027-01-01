#!/bin/bash
# Usage: season-analytics-branch.sh open DIR | save DIR FILE
# Keeps verified season analytics on their own branch, so these commits can
# never collide with the hourly workflow's pushes to persistent-data.
set -euo pipefail
branch=analytics-data
action=$1
dir=$2
case "$action" in
  open)
    # Exit code 2 means "no such branch"; any other failure must stop here
    # rather than be mistaken for a first run.
    code=0
    git ls-remote --exit-code origin "refs/heads/$branch" > /dev/null || code=$?
    if [ "$code" -eq 0 ]; then
      git fetch --depth=1 origin "$branch"
      git worktree add --detach "$dir" FETCH_HEAD
      echo 'SAVED SEASON ANALYTICS RESTORED'
    elif [ "$code" -eq 2 ]; then
      git worktree add --detach "$dir" HEAD
      git -C "$dir" checkout --orphan "$branch"
      git -C "$dir" rm -rfq .
      echo 'FIRST RUN: no saved season analytics'
    else
      exit "$code"
    fi
    ;;
  save)
    file=$3
    test -s "$dir/$file"
    git -C "$dir" add -f -- "$file"
    if git -C "$dir" diff --cached --quiet 2> /dev/null; then
      echo "UNCHANGED: $file"
      exit 0
    fi
    git -C "$dir" -c user.name='github-actions[bot]' \
      -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
      commit -qm "Update verified $file"
    git -C "$dir" push -q origin "HEAD:refs/heads/$branch"
    echo "SAVED: $file"
    ;;
  *) exit 64 ;;
esac
