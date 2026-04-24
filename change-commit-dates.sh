#!/bin/bash

# Change dates of local (unpushed) commits to random times within a range.
# Usage: ./change-commit-dates.sh "2026-04-10 09:00:00" "2026-04-14 18:00:00" [repo_path]

set -euo pipefail

if [ $# -lt 2 ] || [ $# -gt 3 ]; then
    echo "Usage: $0 <start_datetime> <end_datetime> [repo_path]"
    echo "Example: $0 \"2026-04-10 09:00:00\" \"2026-04-14 18:00:00\""
    echo "Example: $0 \"2026-04-10 09:00:00\" \"2026-04-14 18:00:00\" /path/to/repo"
    exit 1
fi

START_DATE="$1"
END_DATE="$2"
REPO_PATH="${3:-.}"

cd "$REPO_PATH" || { echo "Cannot cd into: $REPO_PATH"; exit 1; }

START_TS=$(date -d "$START_DATE" +%s 2>/dev/null) || { echo "Invalid start date: $START_DATE"; exit 1; }
END_TS=$(date -d "$END_DATE" +%s 2>/dev/null) || { echo "Invalid end date: $END_DATE"; exit 1; }

if [ "$START_TS" -ge "$END_TS" ]; then
    echo "Error: start date must be before end date"
    exit 1
fi

# Get the remote tracking branch, fall back to origin/main
UPSTREAM=$(git rev-parse --abbrev-ref '@{upstream}' 2>/dev/null || echo "origin/main")

# Get local unpushed commit hashes (oldest first)
COMMITS=$(git rev-list --reverse "$UPSTREAM"..HEAD 2>/dev/null)

if [ -z "$COMMITS" ]; then
    echo "No local unpushed commits found (compared to $UPSTREAM)."
    exit 0
fi

COMMIT_COUNT=$(echo "$COMMITS" | wc -l)

echo "Found $COMMIT_COUNT unpushed commit(s) relative to $UPSTREAM:"
echo ""

# Display commits
while IFS= read -r hash; do
    subject=$(git log -1 --format='%h %s' "$hash")
    current_date=$(git log -1 --format='%ai' "$hash")
    echo "  $subject  ($current_date)"
done <<< "$COMMITS"

echo ""

# Generate sorted random timestamps (one per commit, in chronological order)
RANGE=$((END_TS - START_TS))
RANDOM_TIMESTAMPS=()
for ((i = 0; i < COMMIT_COUNT; i++)); do
    RANDOM_TIMESTAMPS+=( $(( START_TS + RANDOM * 32768 / 32768 + (RANDOM % RANGE) )) )
done

# Sort timestamps so commits stay in chronological order
IFS=$'\n' SORTED_TIMESTAMPS=($(printf '%s\n' "${RANDOM_TIMESTAMPS[@]}" | sort -n)); unset IFS

echo "New dates will be assigned:"
echo ""
i=0
while IFS= read -r hash; do
    ts=${SORTED_TIMESTAMPS[$i]}
    new_date=$(date -d "@$ts" '+%Y-%m-%d %H:%M:%S %z')
    subject=$(git log -1 --format='%h %s' "$hash")
    echo "  $subject  -> $new_date"
    i=$((i + 1))
done <<< "$COMMITS"

echo ""
read -p "Proceed? [y/N] " confirm
if [[ ! "$confirm" =~ ^[yY]$ ]]; then
    echo "Aborted."
    exit 0
fi

echo ""

# Rewrite commits using filter-branch replacement: rebase with exec
# We use git filter-repo style env filter via rebase

# Build a sed script mapping old hashes to new timestamps
declare -A DATE_MAP
i=0
while IFS= read -r hash; do
    DATE_MAP["$hash"]=${SORTED_TIMESTAMPS[$i]}
    i=$((i + 1))
done <<< "$COMMITS"

# Use git rebase with a commit-by-commit date override
# We rebase onto the parent of the oldest local commit
BASE=$(git rev-parse "$UPSTREAM")

export FILTER_BRANCH_SQUELCH_WARNING=1
git filter-branch -f --env-filter '
'"$(
    i=0
    while IFS= read -r hash; do
        ts=${SORTED_TIMESTAMPS[$i]}
        formatted=$(date -d "@$ts" '+%Y-%m-%dT%H:%M:%S %z')
        echo "if [ \"\$GIT_COMMIT\" = \"$hash\" ]; then"
        echo "    export GIT_AUTHOR_DATE=\"$formatted\""
        echo "    export GIT_COMMITTER_DATE=\"$formatted\""
        echo "fi"
        i=$((i + 1))
    done <<< "$COMMITS"
)"'
' "$BASE"..HEAD

echo ""
echo "Done. Updated dates:"
git log --oneline --format='  %h %s  (%ai)' "$UPSTREAM"..HEAD
