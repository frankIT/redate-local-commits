#!/bin/bash

# Change dates of local (unpushed) commits to random times within a range,
# optionally restricted to a daily time window (e.g. 10:00-18:30 on each day).

set -euo pipefail

# Defaults
MIN_GAP_MINUTES=10
REPO_PATH="."
DAILY_WINDOW=""
SKIP_WEEKENDS=0

usage() {
    cat <<EOF
Usage: $0 [options] <start_datetime> <end_datetime>

Arguments:
  start_datetime          Start of the range (e.g. "2026-04-10 09:00:00")
  end_datetime            End of the range   (e.g. "2026-04-14 18:00:00")

  With --daily-window, only the DATE part of these is used (both days inclusive),
  so plain dates like "2026-08-14" are fine.

Options:
  -r, --repo-path PATH    Path to the git repository (default: current directory)
  -g, --min-gap MINUTES   Minimum minutes between consecutive commits (default: 10)
  -t, --daily-window W    Restrict commits to a time window on each day,
                          as "HH:MM-HH:MM" (e.g. "10:00-18:30").
                          A window whose end is <= its start wraps past midnight.
  -w, --skip-weekends     Skip Saturdays and Sundays
  -h, --help              Show this help and exit

Examples:
  $0 "2026-04-10 09:00:00" "2026-04-14 18:00:00"
  $0 -t 10:00-18:30 "2026-08-14" "2026-08-21"
  $0 --daily-window 09:30-17:00 --skip-weekends --min-gap 20 "2026-08-14" "2026-08-21"
  $0 -r /path/to/repo -g 30 "2026-04-10 09:00:00" "2026-04-14 18:00:00"

Note: dates are parsed by GNU date. Use ISO "YYYY-MM-DD"; ambiguous forms like
"14-08-26" are read as YYYY-MM-DD (year 14), not DD-MM-YY.
EOF
}

# Parse options with GNU getopt (supports both short -F and long --flag forms)
PARSED=$(getopt -o r:g:t:wh --long repo-path:,min-gap:,daily-window:,skip-weekends,help -n "$0" -- "$@") || { usage; exit 1; }
eval set -- "$PARSED"

while true; do
    case "$1" in
        -r|--repo-path)     REPO_PATH="$2"; shift 2 ;;
        -g|--min-gap)       MIN_GAP_MINUTES="$2"; shift 2 ;;
        -t|--daily-window)  DAILY_WINDOW="$2"; shift 2 ;;
        -w|--skip-weekends) SKIP_WEEKENDS=1; shift ;;
        -h|--help)          usage; exit 0 ;;
        --)                 shift; break ;;
        *)                  echo "Unexpected option: $1"; exit 1 ;;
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

if [ "$SKIP_WEEKENDS" -eq 1 ] && [ -z "$DAILY_WINDOW" ]; then
    echo "Error: --skip-weekends only makes sense together with --daily-window."
    exit 1
fi

MIN_GAP_SECONDS=$(( MIN_GAP_MINUTES * 60 ))

cd "$REPO_PATH" || { echo "Cannot cd into: $REPO_PATH"; exit 1; }

# 30-bit random number in [0, n). $RANDOM alone is only 15 bits, which would
# squash every commit into the first ~9 hours of a multi-day range.
rand_below() {
    local n=$1
    (( n <= 0 )) && { echo 0; return; }
    echo $(( ( (RANDOM << 15) | RANDOM ) % n ))
}

# Allowed intervals, as parallel arrays of start timestamp and length in seconds.
WIN_STARTS=()
WIN_LENS=()
TOTAL_SECONDS=0

if [ -z "$DAILY_WINDOW" ]; then
    # Single window spanning the whole range (original behaviour).
    START_TS=$(date -d "$START_DATE" +%s 2>/dev/null) || { echo "Invalid start date: $START_DATE"; exit 1; }
    END_TS=$(date -d "$END_DATE" +%s 2>/dev/null) || { echo "Invalid end date: $END_DATE"; exit 1; }

    if [ "$START_TS" -ge "$END_TS" ]; then
        echo "Error: start date must be before end date"
        exit 1
    fi

    WIN_STARTS+=( "$START_TS" )
    WIN_LENS+=( $((END_TS - START_TS)) )
    TOTAL_SECONDS=$((END_TS - START_TS))
    PLAN_DESC="$(date -d "@$START_TS" '+%Y-%m-%d %H:%M') -> $(date -d "@$END_TS" '+%Y-%m-%d %H:%M')"
else
    if ! [[ "$DAILY_WINDOW" =~ ^([0-9]{1,2}:[0-9]{2}(:[0-9]{2})?)-([0-9]{1,2}:[0-9]{2}(:[0-9]{2})?)$ ]]; then
        echo "Error: --daily-window must look like \"HH:MM-HH:MM\" (got: $DAILY_WINDOW)"
        exit 1
    fi
    WIN_FROM="${BASH_REMATCH[1]}"
    WIN_TO="${BASH_REMATCH[3]}"

    FIRST_DAY=$(date -d "$START_DATE" +%Y-%m-%d 2>/dev/null) || { echo "Invalid start date: $START_DATE"; exit 1; }
    LAST_DAY=$(date -d "$END_DATE" +%Y-%m-%d 2>/dev/null) || { echo "Invalid end date: $END_DATE"; exit 1; }

    date -d "$FIRST_DAY $WIN_FROM" +%s >/dev/null 2>&1 || { echo "Invalid time in --daily-window: $WIN_FROM"; exit 1; }
    date -d "$FIRST_DAY $WIN_TO"   +%s >/dev/null 2>&1 || { echo "Invalid time in --daily-window: $WIN_TO"; exit 1; }

    if [ "$(date -d "$FIRST_DAY" +%s)" -gt "$(date -d "$LAST_DAY" +%s)" ]; then
        echo "Error: start date must not be after end date"
        exit 1
    fi

    SKIPPED_WEEKEND_DAYS=0
    day="$FIRST_DAY"
    while [ "$(date -d "$day" +%s)" -le "$(date -d "$LAST_DAY" +%s)" ]; do
        dow=$(date -d "$day" +%u)   # 1=Mon .. 7=Sun
        if [ "$SKIP_WEEKENDS" -eq 1 ] && [ "$dow" -ge 6 ]; then
            SKIPPED_WEEKEND_DAYS=$((SKIPPED_WEEKEND_DAYS + 1))
            day=$(date -d "$day + 1 day" +%Y-%m-%d)
            continue
        fi

        w_start=$(date -d "$day $WIN_FROM" +%s)
        w_end=$(date -d "$day $WIN_TO" +%s)
        if [ "$w_end" -le "$w_start" ]; then
            # Window wraps past midnight, e.g. 22:00-02:00.
            w_end=$(date -d "$day + 1 day $WIN_TO" +%s)
        fi

        WIN_STARTS+=( "$w_start" )
        WIN_LENS+=( $((w_end - w_start)) )
        TOTAL_SECONDS=$(( TOTAL_SECONDS + w_end - w_start ))

        day=$(date -d "$day + 1 day" +%Y-%m-%d)
    done

    if [ "${#WIN_STARTS[@]}" -eq 0 ]; then
        echo "Error: no eligible days between $FIRST_DAY and $LAST_DAY (all skipped)."
        exit 1
    fi
    if [ "$TOTAL_SECONDS" -le 0 ]; then
        echo "Error: the daily window is empty."
        exit 1
    fi

    PLAN_DESC="$FIRST_DAY -> $LAST_DAY, ${WIN_FROM}-${WIN_TO} each day (${#WIN_STARTS[@]} day(s)"
    if [ "$SKIP_WEEKENDS" -eq 1 ]; then
        PLAN_DESC="$PLAN_DESC, $SKIPPED_WEEKEND_DAYS weekend day(s) skipped"
    fi
    PLAN_DESC="$PLAN_DESC, $((TOTAL_SECONDS / 3600))h usable)"
fi

# Map an offset on the concatenated "virtual" timeline back to a real timestamp.
map_offset() {
    local off=$1 i
    for ((i = 0; i < ${#WIN_STARTS[@]}; i++)); do
        if [ "$off" -lt "${WIN_LENS[i]}" ]; then
            echo $(( WIN_STARTS[i] + off ))
            return
        fi
        off=$(( off - WIN_LENS[i] ))
    done
    # Shouldn't happen; clamp to the end of the last window.
    local last=$(( ${#WIN_STARTS[@]} - 1 ))
    echo $(( WIN_STARTS[last] + WIN_LENS[last] ))
}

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
echo "Target: $PLAN_DESC"
echo ""

# Generate sorted random timestamps with a minimum gap between consecutive commits.
# We reserve (N-1) * EFFECTIVE_GAP from the total usable time, pick N random offsets
# in the remaining "effective" range, sort them, then add i * EFFECTIVE_GAP to the
# i-th sorted offset. This guarantees every pair of adjacent timestamps is
# >= EFFECTIVE_GAP apart. All of this happens on the virtual timeline built above,
# so gaps are measured in usable time only and never across the overnight break.
EFFECTIVE_GAP=$MIN_GAP_SECONDS

if [ "$COMMIT_COUNT" -gt 1 ]; then
    if [ "$TOTAL_SECONDS" -lt "$MIN_GAP_SECONDS" ]; then
        TOTAL_MIN=$(( TOTAL_SECONDS / 60 ))
        echo "Error: usable time (~${TOTAL_MIN} min) is smaller than the minimum gap (${MIN_GAP_MINUTES} min). Cannot produce meaningful spacing."
        exit 1
    fi

    REQUIRED=$(( (COMMIT_COUNT - 1) * MIN_GAP_SECONDS ))
    if [ "$TOTAL_SECONDS" -lt "$REQUIRED" ]; then
        EFFECTIVE_GAP=$(( TOTAL_SECONDS / (COMMIT_COUNT - 1) ))
        EFFECTIVE_GAP_MIN=$(( EFFECTIVE_GAP / 60 ))
        TOTAL_MIN=$(( TOTAL_SECONDS / 60 ))
        echo "Warning: usable time (~${TOTAL_MIN} min) too small to fit $COMMIT_COUNT commits with a ${MIN_GAP_MINUTES}-minute gap."
        echo "         Falling back to an effective gap of ~${EFFECTIVE_GAP_MIN} min (${EFFECTIVE_GAP}s) between consecutive commits."
        echo ""
    fi
fi

RESERVED=$(( (COMMIT_COUNT - 1) * EFFECTIVE_GAP ))
EFFECTIVE_RANGE=$(( TOTAL_SECONDS - RESERVED ))

RANDOM_OFFSETS=()
for ((i = 0; i < COMMIT_COUNT; i++)); do
    RANDOM_OFFSETS+=( "$(rand_below "$EFFECTIVE_RANGE")" )
done

IFS=$'\n' SORTED_OFFSETS=($(printf '%s\n' "${RANDOM_OFFSETS[@]}" | sort -n)); unset IFS

SORTED_TIMESTAMPS=()
for ((i = 0; i < COMMIT_COUNT; i++)); do
    SORTED_TIMESTAMPS+=( "$(map_offset $(( SORTED_OFFSETS[i] + i * EFFECTIVE_GAP )))" )
done

echo "New dates will be assigned:"
echo ""
i=0
while IFS= read -r hash; do
    ts=${SORTED_TIMESTAMPS[$i]}
    new_date=$(date -d "@$ts" '+%a %Y-%m-%d %H:%M:%S %z')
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
