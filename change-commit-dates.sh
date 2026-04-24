#!/bin/bash

# Change dates of local (unpushed) commits to random times within a range.

set -euo pipefail

# Defaults
MIN_GAP_MINUTES=10
REPO_PATH="."

usage() {
    cat <<EOF
Usage: $0 [options] <start_datetime> <end_datetime>

Arguments:
  start_datetime          Start of the range (e.g. "2026-04-10 09:00:00")
  end_datetime            End of the range   (e.g. "2026-04-14 18:00:00")

Options:
  -r, --repo-path PATH    Path to the git repository (default: current directory)
  -g, --min-gap MINUTES   Minimum minutes between consecutive commits (default: 10)
  -h, --help              Show this help and exit

Examples:
  $0 "2026-04-10 09:00:00" "2026-04-14 18:00:00"
  $0 -r /path/to/repo -g 30 "2026-04-10 09:00:00" "2026-04-14 18:00:00"
  $0 --repo-path /path/to/repo --min-gap 30 "2026-04-10 09:00:00" "2026-04-14 18:00:00"
EOF
}

# Parse options with GNU getopt (supports both short -F and long --flag forms)
PARSED=$(getopt -o r:g:h --long repo-path:,min-gap:,help -n "$0" -- "$@") || { usage; exit 1; }
eval set -- "$PARSED"

while true; do
    case "$1" in
        -r|--repo-path) REPO_PATH="$2"; shift 2 ;;
        -g|--min-gap)   MIN_GAP_MINUTES="$2"; shift 2 ;;
        -h|--help)      usage; exit 0 ;;
        --)             shift; break ;;
        *)              echo "Unexpected option: $1"; exit 1 ;;
    esac
done

if [ $# -ne 2 ]; then
    usage
    exit 1
fi

START_DATE="$1"
END_DATE="$2"

if ! [[ "$MIN_GAP_MINUTES" =~ ^[0-9]+$ ]]; then
    echo "Error: --min-gap must be a non-negative integer (got: $MIN_GAP_MINUTES)"
    exit 1
fi

MIN_GAP_SECONDS=$(( MIN_GAP_MINUTES * 60 ))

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

# Generate sorted random timestamps with a minimum gap between consecutive commits.
# We reserve (N-1) * EFFECTIVE_GAP from the range, pick N random offsets in the
# remaining "effective" range, sort them, then add i * EFFECTIVE_GAP to the i-th
# sorted offset. This guarantees every pair of adjacent timestamps is >= EFFECTIVE_GAP apart.
RANGE=$((END_TS - START_TS))
EFFECTIVE_GAP=$MIN_GAP_SECONDS

if [ "$COMMIT_COUNT" -gt 1 ]; then
    if [ "$RANGE" -lt "$MIN_GAP_SECONDS" ]; then
        RANGE_MIN=$(( RANGE / 60 ))
        echo "Error: date range (~${RANGE_MIN} min) is smaller than the minimum gap (${MIN_GAP_MINUTES} min). Cannot produce meaningful spacing."
        exit 1
    fi

    REQUIRED=$(( (COMMIT_COUNT - 1) * MIN_GAP_SECONDS ))
    if [ "$RANGE" -lt "$REQUIRED" ]; then
        EFFECTIVE_GAP=$(( RANGE / (COMMIT_COUNT - 1) ))
        EFFECTIVE_GAP_MIN=$(( EFFECTIVE_GAP / 60 ))
        RANGE_MIN=$(( RANGE / 60 ))
        echo "Warning: range (~${RANGE_MIN} min) too small to fit $COMMIT_COUNT commits with a ${MIN_GAP_MINUTES}-minute gap."
        echo "         Falling back to an effective gap of ~${EFFECTIVE_GAP_MIN} min (${EFFECTIVE_GAP}s) between consecutive commits."
        echo ""
    fi
fi

RESERVED=$(( (COMMIT_COUNT - 1) * EFFECTIVE_GAP ))
EFFECTIVE_RANGE=$((RANGE - RESERVED))

RANDOM_OFFSETS=()
for ((i = 0; i < COMMIT_COUNT; i++)); do
    if [ "$EFFECTIVE_RANGE" -le 0 ]; then
        RANDOM_OFFSETS+=( 0 )
    else
        RANDOM_OFFSETS+=( $(( RANDOM % EFFECTIVE_RANGE )) )
    fi
done

IFS=$'\n' SORTED_OFFSETS=($(printf '%s\n' "${RANDOM_OFFSETS[@]}" | sort -n)); unset IFS

SORTED_TIMESTAMPS=()
for ((i = 0; i < COMMIT_COUNT; i++)); do
    SORTED_TIMESTAMPS+=( $(( START_TS + SORTED_OFFSETS[i] + i * EFFECTIVE_GAP )) )
done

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
