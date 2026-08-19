# redate-local-commits

Rewrite the author and committer dates of **local, unpushed** commits to random times within a given range. Commits keep their original order — the generated timestamps are sorted chronologically before being applied, and consecutive commits are spaced at least `--min-gap` minutes apart (default 10 minutes) whenever the range is large enough to accommodate it.

With `--daily-window` the range is split into one allowed slot per day, so commits spread across several days *and* stay inside working hours — no 4am timestamps.

Useful when you've made a burst of commits and want them to look like they were spread across a window of time (e.g. a working week).

## Requirements

- Bash
- Git
- GNU `date` and GNU `getopt` (the util-linux one, which supports long options)

## Usage

```bash
./redate-commits.sh [options] <start_datetime> <end_datetime>
```

**Arguments**

- `start_datetime`, `end_datetime` — any format GNU `date -d` understands (ISO `"YYYY-MM-DD HH:MM:SS"` is the safe choice). With `--daily-window` only the **date** part is used and both days are inclusive, so plain `"2026-08-14"` is enough.

**Options** (both short `-F` and long `--flag` forms are supported)

- `-r, --repo-path PATH` — path to the git repository. Defaults to the current directory.
- `-g, --min-gap MINUTES` — minimum minutes between consecutive commits. Defaults to `10`. Set to `0` to disable.
- `-t, --daily-window W` — restrict commits to a time window on each day, as `"HH:MM-HH:MM"` (e.g. `"10:00-18:30"`). Without it, the whole range is fair game, night hours included. A window whose end is at or before its start wraps past midnight (`22:00-02:00` runs into the next morning).
- `-w, --skip-weekends` — skip Saturdays and Sundays. Requires `--daily-window`.
- `-h, --help` — show help and exit.

> Dates are parsed by GNU `date`, so stick to ISO. Something like `14-08-26` is read as *year 14*, not 14 August 2026.

### Examples

Rewrite commits in the current repo with default settings:

```bash
./redate-commits.sh "2026-04-10 09:00:00" "2026-04-14 18:00:00"
```

Spread commits over 14–21 August 2026, only between 10:00 and 18:30 each day:

```bash
./redate-commits.sh --daily-window 10:00-18:30 "2026-08-14" "2026-08-21"
```

Same, but working days only and at least 20 minutes between commits:

```bash
./redate-commits.sh -t 10:00-18:30 -w -g 20 "2026-08-14" "2026-08-21"
```

Rewrite commits in another repo, 30-minute minimum gap:

```bash
./redate-commits.sh -r /path/to/other/repo -g 30 "2026-04-10 09:00:00" "2026-04-14 18:00:00"
```

Long-flag equivalent:

```bash
./redate-commits.sh --repo-path /path/to/other/repo --min-gap 30 "2026-04-10 09:00:00" "2026-04-14 18:00:00"
```

## What it does

1. Finds the upstream ref (`@{upstream}`, falling back to `origin/main`).
2. Lists every local commit ahead of upstream, in chronological order.
3. Builds the list of allowed intervals: a single interval spanning the whole range by default, or one interval per day when `--daily-window` is given (minus weekends with `--skip-weekends`).
4. Concatenates those intervals into one continuous "usable time" line, generates one random offset per commit on it, sorts them, and enforces a minimum gap between consecutive commits — then maps each offset back to a real timestamp. Because the gap is measured in usable time, it is never wasted on the overnight break: the last commit of a day and the first of the next are always far enough apart.
5. If the usable time is too small to fit all commits with the requested gap, the script **warns** and falls back to a smaller effective gap (`usable / (N-1)`). It only **aborts** when the usable time is smaller than the minimum gap itself.
6. Shows the before/after and asks for confirmation (`y` to proceed).
7. Runs `git filter-branch --env-filter` to rewrite both `GIT_AUTHOR_DATE` and `GIT_COMMITTER_DATE` on each matching commit.

## Notes and caveats

- **Daily windows follow local time.** Each day's window is resolved with GNU `date` in your local timezone, so DST transitions are handled per day rather than by adding fixed 24-hour steps.
- **Only unpushed commits are touched.** If there's nothing ahead of upstream, the script exits with no changes.
- **Commit hashes change.** `filter-branch` rewrites history — any branch, tag, or ref pointing at the old commits will need updating. Do not run this on commits that have already been pushed and shared.
- **Both dates are rewritten.** GitHub displays `AuthorDate` in most places and `CommitDate` in a few (e.g. "pushed X ago"). The script keeps them in sync so the commit page doesn't show a mismatch.
- **Reflog is local.** `git reflog` on your machine will still show the pre-rewrite entries under their real timestamps. The reflog is never pushed, so GitHub can't see it. Clear it with `git reflog expire --expire=now --all && git gc --prune=now` if you want it gone locally too.
- **Verification:** use `git log --pretty=fuller` to see both `AuthorDate` and `CommitDate` after the rewrite. `git reflog --date=iso` shows when refs moved, not commit metadata.
