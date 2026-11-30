#!/usr/bin/env bash
# Commits uncommitted work in every agent worktree under .worktrees/ every
# INTERVAL seconds, on that worktree's own branch. Companion to
# checkpoint-loop.sh, which covers the main checkout. Local commits only.
# Usage: Scripts/checkpoint-worktrees.sh [interval-seconds] [iterations]
set -u
cd "$(dirname "$0")/.."
INTERVAL="${1:-600}"
ITERATIONS="${2:-72}"
checkpoint_all() {
  for tree in .worktrees/*/; do
    [ -e "$tree/.git" ] || continue
    if [ -n "$(git -C "$tree" status --porcelain 2>/dev/null)" ]; then
      git -C "$tree" add -A >/dev/null 2>&1 &&
        git -C "$tree" commit -q -m "Checkpoint $(date '+%Y-%m-%d %H:%M')

Automatic checkpoint of work in progress; may not build.

Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>" >/dev/null 2>&1 &&
        echo "checkpoint $(date '+%H:%M') $tree $(git -C "$tree" rev-parse --short HEAD)"
    fi
  done
}
checkpoint_all
for _ in $(seq "$ITERATIONS"); do
  sleep "$INTERVAL"
  checkpoint_all
done
