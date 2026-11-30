#!/usr/bin/env bash
# Commits any uncommitted work every INTERVAL seconds so that an interrupted
# session loses at most that much. Local commits only; nothing is pushed.
# Usage: Scripts/checkpoint-loop.sh [interval-seconds] [iterations]
set -u
cd "$(dirname "$0")/.."
INTERVAL="${1:-600}"
ITERATIONS="${2:-72}"
for _ in $(seq "$ITERATIONS"); do
  sleep "$INTERVAL"
  if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
    git add -A >/dev/null 2>&1 &&
      git commit -q -m "Checkpoint $(date '+%Y-%m-%d %H:%M')

Automatic checkpoint of work in progress.

Co-Authored-By: Claude Fable 5.2 <noreply@anthropic.com>" >/dev/null 2>&1 &&
      echo "checkpoint $(date '+%H:%M') $(git rev-parse --short HEAD)"
  fi
done
