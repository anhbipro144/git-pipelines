# CI finished notification: design

Date: 2026-12-25 · Size: small change · Approved

## Why

Get a macOS banner with a sound when a PR's CI finishes running, the way Claude Code does when it finishes a task,
instead of checking the dashboard.

## Decided by the user

- Notify when CI has finished running.
- Build it in the plugin, with one banner in total however many Neovims are open.
- Use a different sound from Claude's (`Glass`, set in `nix-files/notify.nix`), so the two can be told apart by ear.
- Stay with the refresh timer; no GitHub webhook (it needs a public URL or forwarder, plus repo admin rights).

## Approaches considered

- **A. Picked:** in the plugin, with a marker file shared by all Neovims. Reuses the existing checks and avoids
  duplicates. Needs at least one Neovim open.
- B. In the plugin, no coordination. Slightly less code, but one banner per open Neovim.
- C. A background job set up in nix. Works with Neovim closed, but duplicates the PR search, hidden list and CI logic.

## Design

Everything below is the builder's call unless listed above.

### Banner

```
Git Pipelines
owner/repo #2391
✓ CI passed: Fix login redirect
```

A failure reads `✗ CI failed: <title>`. Both use the `Submarine` sound.

New module `lua/git-pipelines/ci_notify.lua` calls `/usr/bin/osascript`. PR text is passed as arguments, never
inserted into the script, because titles can contain quotes. If `osascript` is not available, it does nothing.
The existing `notify = false` option turns the banners off too.

### When it fires

- After each workflow fetch in `refresh.lua`, compare with the previous fetch for the same PR and commit. Fire when
  `pending_count` goes from above zero to zero.
- Use `pending_count`, not `summary_state`: the latter becomes `fail` at the first failed workflow, while others may
  still be running.
- A failed fetch keeps the remembered pending state, so the banner is delayed rather than lost.
- A new push starts tracking afresh; the old commit gets no banner.
- `is_settled` caches a merged PR only when its checks passed. A failure can still have workflows running or be rerun,
  and an empty workflow list can be a blip; caching those would lose the banner. Cost: merged PRs that failed or have
  no workflows are checked on every refresh while listed (3 days by default).
- Use the 10s timer (`refresh_pending_ms`) whenever any PR has `pending_count` above zero, not only when
  `counts.pending` is, so an early failure does not slow the checks to 30s.
- Applies to every PR the dashboard fetches. Hidden and blacklisted PRs are already left out.

### One banner across Neovims

- Marker files live in `stdpath('state')/git-pipelines-notified/`. The name is a hash of repo, PR number, commit, and
  each workflow's run id and attempt. `github.lua` must keep `run_attempt` for this.
- Create the marker with the exclusive flag (`wx`). The Neovim that creates it sends the banner; one that finds it
  already there stays quiet. On any other file error, send the banner anyway.
- A rerun has a new attempt number, so it gets its own banner.
- Markers are empty and never pruned; mark this with a `shortcut:` comment.

### Tests

`tests/ci_notify_test.lua`, in the style of the existing tests, with the banner call stubbed:

- pending to finished fires once, for both pass and fail
- a failure with other workflows still running does not fire
- already finished on first sight does not fire
- a fetch error between pending and finished still fires
- two trackers sharing a marker directory fire once
- a rerun fires again

Also extend `tests/refresh_test.lua`: a merged PR with a failure and pending workflows is fetched again,
and a PR with a failure and pending workflows keeps the 10s timer.

## Known limits

- No banner if every Neovim is closed when CI finishes, even after reopening.
- CI that starts and finishes between two checks (up to 30s) is missed.
- The banner can be up to about 10s late, plus fetch time.
- If a workflow starts after the others have finished, its finish sends a second banner.

## Out of scope

Separate pass and fail sounds, clicking the banner to open the PR, dev deploy banners, and settings for the sound.
