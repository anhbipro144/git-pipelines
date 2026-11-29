# Worktree grouping + dev deploy status — design

Date: 2026-11-29 · Size: small change

## Why

Several worktrees run in parallel (each with a coding agent), and PRs get lost: it's hard to see which PR came
from which worktree, and whether a merged PR has reached dev. Trivial failures (CI, lint, build, Sonar, coverage)
are tedious to fix by hand.

## Decisions

- **Fixing failures is the builder's job, not a bot's.** The builder agent is idle after it finishes, so it runs
  the checks locally, fixes, and publishes. No bot, queue, daemon, or OpenBot. This lives in the
  `publish-jira-branch` skill (outside this repo), not in the plugin.
- **The plugin gets two updates:** group PRs by worktree, and show dev deploy status. Only dev for now; test and
  stage are out of scope.
- **Update the existing plugin, don't write a new one.** Both features plug into the current refresh chain and
  row model. New logic goes in its own modules.

## Approaches considered (for the dev check)

- A. Look for a successful `Dev deploy` run on the PR's exact merge commit. Simple, but it is wrong when that run
  was cancelled because a later merge superseded it (3 of the last 100 runs were cancelled).
- **B. Picked:** check whether the latest successful `Dev deploy` run's commit contains the merge commit, using
  GitHub's compare API. Correct in the superseded case, and costs one extra call per merged PR.

## Design

### 1. Group by worktree — `lua/git-pipelines/worktree.lua`

- **Root (hardcoded default):** `worktree_root = '~/persona/mix-nprd-repo'` in `defaults.lua`. It is a
  superproject. Its worktrees live in `~/persona/mix-nprd-repo-worktrees/*` and `~/persona/sprint74`, and the PRs
  live in its **submodules**, not in the superproject itself. The submodules are `om-nprd-frontend`,
  `om-nprd-backend`, and `om-nprd-bff`, all under `ocean-network-express/`.
- **`magenta` is excluded:** `worktree_exclude_submodules = { 'magenta' }`. Its PRs fall under **other**.
- **Building the index:**
  - Run `git -C <root> worktree list --porcelain` to get the worktree paths.
  - Read `.gitmodules` once to get each submodule's path and its `owner/repo` (from the URL).
  - For each worktree and each submodule that is checked out there, read `branch --show-current` and
    `rev-parse HEAD`.
  - Also index every **local branch** of each submodule checkout (loose `refs/heads` and `packed-refs`). Worktrees get
    reused for the next ticket, so a PR's branch can exist there without being checked out. A checked-out branch
    wins over a branch that is only present.
  - That gives an index of `(repo, branch) → worktree` and `(repo, sha) → worktree`.
- **Matching a PR:** first by `(item.repo, head_ref_name)`. If that fails, by `(item.repo, head_sha)`, because
  submodules are often in detached HEAD (seen in several worktrees today).
- **Grouping:** one worktree can hold PRs from several repos (for example the frontend and backend PRs of one
  ticket), and those PRs group together. `ui/model.lua` renders one header per worktree (directory name), with its
  PRs under it in today's sort order. PRs with no match go under a final **other** group.
- **Fallback:** if the root is missing or not a git repo, everything goes under **other**.
- **When it runs:** the index is rebuilt once per refresh. The git commands are local and cheap.

### 2. Dev deploy status — `lua/git-pipelines/deploy.lua`

- **Merged PRs stay visible:** `fetch_pull_requests` adds a search for
  `is:pr is:merged author:@me archived:false merged:>=<today - merged_days>`. The GraphQL query also selects
  `state`, `mergedAt`, `mergeCommit { oid }`, and `baseRefName`.
- **Config:** `dev_deploy = { workflow = 'Dev deploy', branch = 'develop', merged_days = 3 }`. Repos without that
  workflow show no badge.
- **Per refresh, per repo:** one call to list recent `push` runs on `branch` for that workflow. This is cached
  for the refresh cycle.
- **Per merged PR whose `baseRefName == branch`:**
  - `dev ✓`: compare `merge_sha...latest_success_sha` returns `identical` or `ahead`.
  - `dev …`: otherwise, if a run created at or after `mergedAt` is queued or in progress.
  - `dev ✗`: otherwise, if the newest completed run after `mergedAt` failed.
  - `dev –`: otherwise (waiting).
- The badge sits on the PR header line next to `[approved]`. The check runs as one more step in `refresh.lua`'s
  per-PR chain, after `fetch_reviewer_approval`.

### 3. One notify key — `ui/keymaps.lua`

- `n` sends the selected PRs (bulk) if any PR is selected with `x`. Otherwise it sends the PR under the cursor.
  The selection wins even when the cursor is on an unselected PR.
- `N` is removed. The keys help line in `ui/model.lua` drops `N notify bullk`.
- `nprd.send` already accepts a single PR or a list, so nothing changes there.

### 4. Preparation in `publish-jira-branch` (separate edit, outside this repo)

- Approve the title, body, label, and reviewer first, as today.
- Then the builder runs the repo's checks: format, lint, build, unit tests with coverage ≥ 80%, and Sonar CLI. It
  fixes and repeats.
- Then it pushes and opens the PR **without a second approval**.
- If a check still fails after 2 fix attempts, it stops and reports. Nothing gets published.
- After publish, CI failures are handed back to the idle builder by you. It can read the logs with
  `gh run view --log-failed`.

## Non-goals

- Auto-fixing CI after the PR is open, background bots, and an agent-facing CLI.
- Test and stage deploy status.
- Moving the NPRD-specific code out of the plugin.

## Left to the builder

- Exact header and badge styling, and the highlight groups.
- How to parse the `.gitmodules` URLs (`git@github.com:owner/repo.git`) into `owner/repo`.
- Tests: there is no test harness in the repo today. Keep the porcelain parser and the deploy-state decision as
  pure functions, and cover them with a small `nvim --headless -l` assert script.
