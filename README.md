# redate-local-commits

Rewrite the author and committer dates of **local, unpushed** commits to random times within a given range. Commits keep their original order — the generated timestamps are sorted chronologically before being applied, and consecutive commits are spaced at least `--min-gap` minutes apart (default 10 minutes) whenever the range is large enough to accommodate it.

Useful when you've made a burst of commits and want them to look like they were spread across a window of time (e.g. a working week).

## Requirements

- Bash
- Git
- GNU `date` and GNU `getopt` (the util-linux one, which supports long options)

## Usage

```bash
./change-commit-dates.sh [options] <start_datetime> <end_datetime>
```

**Arguments**

- `start_datetime`, `end_datetime` — any format GNU `date -d` understands (ISO `"YYYY-MM-DD HH:MM:SS"` is the safe choice).

**Options** (both short `-F` and long `--flag` forms are supported)

- `-r, --repo-path PATH` — path to the git repository. Defaults to the current directory.
- `-g, --min-gap MINUTES` — minimum minutes between consecutive commits. Defaults to `10`. Set to `0` to disable.
- `-h, --help` — show help and exit.

### Examples

Rewrite commits in the current repo with default settings:

```bash
./change-commit-dates.sh "2026-04-10 09:00:00" "2026-04-14 18:00:00"
```

Rewrite commits in another repo, 30-minute minimum gap:

```bash
./change-commit-dates.sh -r /path/to/other/repo -g 30 "2026-04-10 09:00:00" "2026-04-14 18:00:00"
```

Long-flag equivalent:

```bash
./change-commit-dates.sh --repo-path /path/to/other/repo --min-gap 30 "2026-04-10 09:00:00" "2026-04-14 18:00:00"
```

## What it does

1. Finds the upstream ref (`@{upstream}`, falling back to `origin/main`).
2. Lists every local commit ahead of upstream, in chronological order.
3. Generates one random timestamp per commit inside the given range, sorts them, and enforces a minimum gap between consecutive commits. If the range is too small to fit all commits with the requested gap, the script **warns** and falls back to a smaller effective gap (`range / (N-1)`). It only **aborts** when the range is smaller than the minimum gap itself.
4. Shows the before/after and asks for confirmation (`y` to proceed).
5. Runs `git filter-branch --env-filter` to rewrite both `GIT_AUTHOR_DATE` and `GIT_COMMITTER_DATE` on each matching commit.

## Notes and caveats

- **Only unpushed commits are touched.** If there's nothing ahead of upstream, the script exits with no changes.
- **Commit hashes change.** `filter-branch` rewrites history — any branch, tag, or ref pointing at the old commits will need updating. Do not run this on commits that have already been pushed and shared.
- **Both dates are rewritten.** GitHub displays `AuthorDate` in most places and `CommitDate` in a few (e.g. "pushed X ago"). The script keeps them in sync so the commit page doesn't show a mismatch.
- **Reflog is local.** `git reflog` on your machine will still show the pre-rewrite entries under their real timestamps. The reflog is never pushed, so GitHub can't see it. Clear it with `git reflog expire --expire=now --all && git gc --prune=now` if you want it gone locally too.
- **Verification:** use `git log --pretty=fuller` to see both `AuthorDate` and `CommitDate` after the rewrite. `git reflog --date=iso` shows when refs moved, not commit metadata.
