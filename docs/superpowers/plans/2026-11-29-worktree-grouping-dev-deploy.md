# Worktree Grouping, Dev Deploy Status, Single Notify Key — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Group dashboard PRs under the `mix-nprd-repo` worktree they came from, show a dev-deploy badge on recently
merged PRs, and merge the `n`/`N` notify keys into one.

**Architecture:** There are two new pure-ish modules, `worktree.lua` and `deploy.lua`.
- `worktree.lua` reads local git metadata synchronously, using file reads plus one `git worktree list`.
- `deploy.lua` uses `gh api` asynchronously.
- `refresh.lua` stamps `item.worktree` and `item.dev_state` onto each PR.
- `ui/model.lua` renders the groups and the badge.

The skill change is a separate edit in the Nix source repo.

**Tech Stack:** Lua on Neovim 0.12 (`vim.system`, `vim.fs`, `vim.json`), the `gh` CLI, and headless `nvim -l`
assert scripts for tests.

**Spec:** `docs/superpowers/specs/2026-11-29-worktree-grouping-dev-deploy-design.md`

## Global Constraints

- **Worktree root default:** `worktree_root = '~/persona/mix-nprd-repo'`. Expand it with `vim.fn.expand`.
- **Excluded submodules:** `worktree_exclude_submodules = { 'magenta' }`. PRs from excluded submodules go to the
  **other** group. They are not hidden.
- **Dev deploy config:** `dev_deploy = { workflow = 'Dev deploy', branch = 'develop', merged_days = 3 }`.
- **Merged search query:**
  `is:pr is:merged author:@me archived:false merged:>=YYYY-MM-DD`, where the date is UTC today minus
  `merged_days`.
- **Dev badge text on the PR header line**, after `[approved]`:
  - `[dev ✓]` deployed
  - `[dev …]` deploying
  - `[dev ✗]` failed
  - `[dev –]` waiting
  - Use `icon_for 'pass'`, `icon_for 'pending'` and `icon_for 'fail'` for the first three, and the literal `–`.
- **"Deployed" means** `gh api repos/{repo}/compare/{merge_sha}...{latest_success_sha}` returns `.status` of
  `identical` or `ahead`.
- **The fallback group is named** `other`, and it is always rendered last.
- **No new dependencies.** Follow the existing callback style (`cb(result, err)`) and the `---@` annotations in
  `types.lua`.
- **Tests:** `nvim --headless -l tests/<name>_test.lua`, run from the repo root. Each file starts with
  `package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path` and uses plain `assert`. A failure exits
  non-zero.

## Review Focus

1. **Root path missing or not a git repo** (another machine, or the dir was moved). Expected: no error is shown,
   and every PR goes under `other`. Test: `test_build_index_missing_root` in Task 1.
2. **A worktree whose submodules were never initialised** (today: `29432-fix-product-compass-dd`, `sprint74`).
   Expected: that worktree is skipped silently and the other worktrees still index. Test:
   `test_read_head_missing` in Task 1.
3. **The submodule `.git` is a file with a relative `gitdir:`** (linked worktrees), or a directory (the main
   checkout). Expected: both resolve to the right `HEAD`. Tests: `test_resolve_gitdir_relative` and
   `test_resolve_gitdir_dir` in Task 1.
4. **Merged PR into a non-`develop` base, or into a repo without a `Dev deploy` workflow.** Expected: no badge,
   no compare call. Tests: `test_decide_no_runs`, plus the `base_ref_name` guard tested in Task 4.
5. **`gh` error while fetching runs or compare** (network, rate limit). Expected: the PR still renders with
   workflows and approval, there is no badge, and the refresh is not marked failed. Test:
   `test_decide_compare_error` in Task 3. Task 4 step 6 covers the wiring.

---

### Task 1: `worktree.lua` — build the (repo, branch/sha) → worktree index

**Files:**
- Create: `lua/git-pipelines/worktree.lua`
- Create: `tests/worktree_test.lua`
- Modify: `lua/git-pipelines/defaults.lua`, to add the `worktree_root` and `worktree_exclude_submodules` values
  from Global Constraints
- Modify: `lua/git-pipelines/types.lua`:
  - Add `worktree_root` and `worktree_exclude_submodules` to `GitPipelinesUserConfig` and `GitPipelinesConfig`.
  - Add `worktree string|nil` to `GitPipelinesItem`.
  - Add the `GitPipelinesWorktreeIndex` class below.

**Interfaces:**
- Produces:
  - `---@class GitPipelinesWorktreeIndex` with fields `by_branch table<string,string>` and
    `by_sha table<string,string>`. Keys are `repo .. '\0' .. branch` and `repo .. '\0' .. sha`. Values are
    absolute worktree paths.
  - `M.parse_porcelain(text: string): string[]`: the worktree paths, in listed order.
  - `M.parse_gitmodules(text: string): {path: string, repo: string}[]`. `repo` is `owner/name`, parsed from
    `git@github.com:owner/name.git` or `https://github.com/owner/name(.git)`.
  - `M.resolve_gitdir(sub_dir: string): string|nil`:
    - If `sub_dir/.git` is a directory, return it.
    - If it's a file `gitdir: X`, return X, resolved against `sub_dir` when relative (normalise with
      `vim.fs.normalize` / `vim.fs.joinpath`).
    - If it's missing, return nil.
  - `M.parse_head(text: string): {branch: string|nil, sha: string|nil}`. For `ref: refs/heads/X` it returns
    `{branch='X'}`. For a 40-hex sha it returns `{sha=...}`.
  - `M.build_index(root: string, exclude: string[]): GitPipelinesWorktreeIndex`. It is synchronous:
    - Run `vim.system({'git','-C',root,'worktree','list','--porcelain'}):wait()`.
    - Read `<root>/.gitmodules` once.
    - For each worktree and each non-excluded submodule, read `<gitdir>/HEAD`.
    - Return empty maps if the root or `.gitmodules` is missing or the git command fails.
    - If two worktrees match the same key, the first one in porcelain order wins.
  - `M.match(index, item): string|nil`. Look up `by_branch[item.repo..'\0'..item.head_ref_name]` first, then
    `by_sha[item.repo..'\0'..item.head_sha]`.

- [ ] **Step 1: Write the failing tests** in `tests/worktree_test.lua`:
  - **`test_parse_porcelain`**: three `worktree <path>` blocks, including one detached block with no `branch`
    line, return three paths in order.
  - **`test_parse_gitmodules`**: the real `.gitmodules` text with 4 submodules returns `om-nprd-frontend` →
    `ocean-network-express/om-nprd-frontend` (and the others), plus an https URL case.
  - **`test_parse_head`**: `'ref: refs/heads/feature/CNPRD-1-x\n'` → `{branch='feature/CNPRD-1-x'}`, and
    `'abb4e4dec7406f62d58305b22822dc70a535a80f\n'` → `{sha='abb4…'}`.
  - **`test_resolve_gitdir_relative`**: in a temp dir (`vim.fn.tempname()`), write
    `sub/.git = 'gitdir: ../real/modules/sub'`. Expect `<tmp>/real/modules/sub`.
  - **`test_resolve_gitdir_dir`**: `sub/.git` is a directory, so expect `<tmp>/sub/.git`.
  - **`test_read_head_missing`**: `resolve_gitdir` on a dir with no `.git` returns nil.
  - **`test_build_index_missing_root`**: `build_index('/nonexistent', {})` returns `{by_branch={}, by_sha={}}`
    without error.
  - **`test_match`**: a hand-built index finds a match by branch, falls back to sha, and returns nil when the
    repo differs.

- [ ] **Step 2: Run** `nvim --headless -l tests/worktree_test.lua`. Expected: it fails with
  `module 'git-pipelines.worktree' not found`.

- [ ] **Step 3: Implement** `lua/git-pipelines/worktree.lua` with the signatures above. It must not require any
  other plugin module, so it stays testable alone. Add the config defaults and types.

- [ ] **Step 4: Run** `nvim --headless -l tests/worktree_test.lua`. Expected: it exits 0.

- [ ] **Step 5: Smoke-test against the real root:**

  ```
  nvim --headless -l - <<<'package.path="./lua/?.lua;"..package.path; print(vim.inspect(require("git-pipelines.worktree").build_index(vim.fn.expand("~/persona/mix-nprd-repo"),{"magenta"})))'
  ```

  Expected:
  - `by_branch` contains
    `ocean-network-express/om-nprd-frontend\0feature/CNPRD-35141-exclude-ocean-routes-create-request-modal`.
  - No key contains `magenta`.

- [ ] **Step 6: Commit:** `feat: index mix-nprd-repo worktrees by submodule branch and sha`

### Task 2: Group PRs by worktree in the dashboard

**Files:**
- Modify: `lua/git-pipelines/refresh.lua`. In the `fetch_pull_requests` callback, before `launch_more()`, build
  the index once and set `item.worktree = worktree.match(index, item)` on every item.
- Modify: `lua/git-pipelines/ui/model.lua`. Add `M.group_items` and use it in `M.build`.
- Modify: `tests/worktree_test.lua`, or create `tests/model_test.lua`.

**Interfaces:**
- Consumes: `worktree.build_index`, `worktree.match` (Task 1).
- Produces: `M.group_items(items: GitPipelinesItem[]): {name: string, items: GitPipelinesItem[]}[]`.
  - Groups are keyed by `item.worktree`, and `name` is `vim.fs.basename(item.worktree)`.
  - Groups appear in order of their first item in `items`, which keeps today's sort.
  - Items with `worktree == nil` go in a group named `other`, placed last and only if it has items.

- [ ] **Step 1: Write the failing test** `test_group_items` in `tests/model_test.lua`. Given items
  `{a(wt=/x/w1), b(nil), c(wt=/x/w2), d(wt=/x/w1)}`, it should return
  `{{name='w1',items={a,d}},{name='w2',items={c}},{name='other',items={b}}}`.

- [ ] **Step 2: Run** `nvim --headless -l tests/model_test.lua`. Expected: FAIL, because `group_items` is nil.

- [ ] **Step 3: Implement** `group_items`. In `M.build`, replace the flat `for _, item in ipairs(state.items)`
  loop:
  - For each group, emit a header row `'▸ ' .. name` with meta `nil` and highlight `GitPipelinesTitle`.
  - Then emit the existing per-PR rows unchanged, by moving the current loop body into a local function.
  - `render_lines`/`pr_lines` keep working because PR rows still carry `kind = 'pr'`.

- [ ] **Step 4: Run** both test files. Expected: both exit 0.

- [ ] **Step 5: Manual check.** In Neovim with the plugin loaded from this checkout, `<leader>gp` shows `▸
  cnprd-35141-route-request-modal` (or the current worktrees) with their PRs, and `▸ other` last. `x`, `n`, `o`,
  `y` still act on the PR under the cursor.

- [ ] **Step 6: Commit:** `feat: group dashboard PRs by worktree`

### Task 3: `deploy.lua` — decide dev deploy state

**Files:**
- Create: `lua/git-pipelines/deploy.lua`
- Create: `tests/deploy_test.lua`
- Modify: `lua/git-pipelines/defaults.lua`, to add the `dev_deploy` table from Global Constraints
- Modify: `lua/git-pipelines/types.lua`:
  - Add `dev_deploy` to both config classes.
  - Add `GitPipelinesDevState` = `'deployed'|'deploying'|'failed'|'waiting'`.
  - Add `GitPipelinesDeployRun` with fields `head_sha`, `status`, `conclusion`, `created_at`.

**Interfaces:**
- Produces:
  - `M.merged_search_query(days: integer, now: integer): string` returns the exact query from Global
    Constraints. The date is `os.date('!%Y-%m-%d', now - days*86400)`.
  - `M.latest_success(runs: GitPipelinesDeployRun[]): GitPipelinesDeployRun|nil`. `runs` are newest first, as
    returned by the API.
  - `M.decide(merged_at: string, runs: GitPipelinesDeployRun[], contains: boolean|nil): GitPipelinesDevState|nil`.
    Evaluate in order:
    1. Return nil if `#runs == 0`.
    2. Return `'deployed'` if `contains == true`.
    3. Among runs with `created_at >= merged_at` (ISO strings compare correctly):
       - Return `'deploying'` if any has `status ~= 'completed'`.
       - Otherwise return `'failed'` if the newest completed one has `conclusion == 'failure'`.
    4. Otherwise return `'waiting'`.
  - `M.fetch_runs(repo: string, cfg: table, cb: fun(runs: GitPipelinesDeployRun[]|nil, err: string|nil))` calls
    `gh api -X GET repos/{repo}/actions/runs -f branch={cfg.branch} -f event=push -f per_page=50`. It keeps only
    the runs whose `name == cfg.workflow`.
  - `M.fetch_contains(repo: string, merge_sha: string, deploy_sha: string, cb: fun(contains: boolean|nil, err: string|nil))`
    calls the compare API. A `.status` of `identical` or `ahead` gives `true`, and anything else gives `false`.
  - Both fetchers use `vim.system` the way `github.lua`'s `json_command` does. Expose `json_command` from
    `github.lua` as `M.json_command` rather than duplicating it.

- [ ] **Step 1: Write the failing tests** in `tests/deploy_test.lua`:
  - **`test_merged_search_query`**: `now = os.time({year=2026,month=11,day=29,hour=12})`, `days = 3`, expects
    `'is:pr is:merged author:@me archived:false merged:>=2026-11-26'`.
  - **`test_latest_success`** skips `in_progress` and `failure` runs and returns the first `success`.
  - **`test_decide_deployed`**: `contains=true` → `'deployed'`.
  - **`test_decide_superseded`**: the PR's own run was `cancelled` and a later `success` contains it, so
    `contains=true` → `'deployed'`.
  - **`test_decide_deploying`**: `contains=false`, and a run after merge is `in_progress` → `'deploying'`.
  - **`test_decide_failed`**: `contains=false`, and the newest completed run after merge is `failure` →
    `'failed'`.
  - **`test_decide_waiting`**: `contains=false`, and there are no runs after merge → `'waiting'`.
  - **`test_decide_no_runs`**: `runs={}` → nil.
  - **`test_decide_compare_error`**: `contains=nil` with only old successful runs → `'waiting'`, which means no
    false ✓.

- [ ] **Step 2: Run** `nvim --headless -l tests/deploy_test.lua`. Expected: FAIL, module not found.

- [ ] **Step 3: Implement** `deploy.lua` and add `dev_deploy` to the defaults and types.

- [ ] **Step 4: Run** `nvim --headless -l tests/deploy_test.lua`. Expected: exits 0.

- [ ] **Step 5: Live check** of `fetch_runs` with
  `ocean-network-express/om-nprd-frontend` and `{workflow='Dev deploy', branch='develop'}` from a headless
  script that waits with `vim.wait`. Expected: a non-empty list whose first item has `head_sha` starting with a
  recent `develop` commit.

- [ ] **Step 6: Commit:** `feat: decide dev deploy state from Dev deploy runs`

### Task 4: Show merged PRs with the dev badge

**Files:**
- Modify: `lua/git-pipelines/github.lua`:
  - In `search_query`, add `state mergedAt baseRefName mergeCommit { oid }`.
  - In `graphql_page`, map them to `item.state`, `item.merged_at`, `item.base_ref_name` and
    `item.merge_commit_sha`.
  - In `fetch_pull_requests`, when `opts.dev_deploy.merged_days > 0`, append
    `deploy.merged_search_query(opts.dev_deploy.merged_days, os.time())` to the copied `queries` list.
- Modify: `lua/git-pipelines/types.lua`. Add `state`, `merged_at`, `base_ref_name`, `merge_commit_sha` and
  `dev_state` (`GitPipelinesDevState|nil`) to `GitPipelinesItem`.
- Modify: `lua/git-pipelines/refresh.lua`:
  - Before `launch_more()`, collect the distinct `item.repo` values of items with `state == 'MERGED'` and
    `base_ref_name == opts.dev_deploy.branch`.
  - Call `deploy.fetch_runs` for each, run them in parallel, and wait for all of them. Store the results in
    `runs_by_repo`. On an error, log it and store `{}`.
  - In the per-PR chain, after `fetch_reviewer_approval`, add this for eligible merged items:
    - Get `latest = deploy.latest_success(runs_by_repo[repo])`.
    - If `latest` exists, call `deploy.fetch_contains(repo, item.merge_commit_sha, latest.head_sha, …)`.
    - Then set `item.dev_state = deploy.decide(item.merged_at, runs, contains)`. An error passes
      `contains=nil`.
    - Non-eligible items skip straight to the existing completion code.
- Modify: `lua/git-pipelines/ui/model.lua`. `M.pr_header` appends the badge from Global Constraints when
  `item.dev_state` is set.
- Test: `tests/model_test.lua`

**Interfaces:**
- Consumes: `deploy.merged_search_query`, `deploy.fetch_runs`, `deploy.latest_success`,
  `deploy.fetch_contains` and `deploy.decide` (Task 3). It also uses the `model.pr_header` signature, which is
  unchanged.

- [ ] **Step 1: Write the failing tests** in `tests/model_test.lua`:
  - **`test_pr_header_badges`**: with `icon_for = function(k) return ({pass='✓',pending='…',fail='✗'})[k] end`,
    a header for an item with `dev_state='deployed'` ends with `[dev ✓]`. Check the same for `'waiting'` →
    `[dev –]`. An item with `dev_state=nil` has no `[dev` at all.
  - **`test_dev_eligible`**: `refresh.dev_eligible(item, cfg)`, which is pure and exported for testing:
    - true for `{state='MERGED', base_ref_name='develop', merge_commit_sha='abc'}`
    - false for `state='OPEN'`
    - false for `base_ref_name='master'`
    - false for `merge_commit_sha=nil`

- [ ] **Step 2: Run** `nvim --headless -l tests/model_test.lua`. Expected: FAIL.

- [ ] **Step 3: Implement** the `github.lua`, `refresh.lua` and `model.lua` changes described above. Add
  `M.dev_eligible(item: GitPipelinesItem, cfg: table): boolean` to `refresh.lua`.

- [ ] **Step 4: Run** all three test files. Expected: all exit 0.

- [ ] **Step 5: Manual check.** Open the dashboard. PRs you merged into `develop` in the last 3 days appear,
  grouped by worktree or under `other`. A PR whose merge has already been deployed by `Dev deploy` shows
  `[dev ✓]`. Open PRs show no dev badge.

- [ ] **Step 6: Failure check.** Temporarily set `dev_deploy.workflow = 'Nope'` in your opts and refresh.
  Expected:
  - Merged PRs show no badge.
  - No error line appears in the header.
  - Workflows and approvals still render.

  Revert the change afterwards.

- [ ] **Step 7: Commit:** `feat: show dev deploy badge on recently merged PRs`

### Task 5: Single `n` notify key

**Files:**
- Modify: `lua/git-pipelines/ui/keymaps.lua`. Change the `n` mapping and delete the `N` mapping.
- Modify: `lua/git-pipelines/ui/model.lua`, in the keys help row of `M.build`.

**Interfaces:**
- Consumes: the existing `selected_in_state_order()` and `on_send_prs(prs)` params.

- [ ] **Step 1: Implement.**
  - `n`: if `#selected_in_state_order() > 0`, call `on_send_prs(selected)`. Otherwise call
    `on_send_prs(meta and meta.pr)`. Description: `'Send selected PRs (or PR under cursor) to NPRD Internal'`.
  - Help row: replace `n notify, N notify bullk` with `n notify (selected or cursor)`.
  - No automated test, because this is a keymap glue line.

- [ ] **Step 2: Manual check.**
  - With nothing selected, `n` on a PR opens the reviewer picker for that one PR.
  - With two PRs selected via `x`, `n` (with the cursor anywhere) previews a bulk message for both.
  - `N` does nothing.

- [ ] **Step 3: Commit:** `feat: merge n/N notify keys into one`

### Task 6: Preparation step in `publish-jira-branch` (outside this repo)

**Files:**
- Modify: `~/persona/nix-files/agents/skills/publish-jira-branch/SKILL.md`. This is the Nix source; the copy in
  `~/.claude/skills` is a read-only store link.
  - That repo has unrelated uncommitted work. Touch and stage **only this file**, and don't commit there unless
    the user asks.
  - Follow `skill-creator-nix-aware` for activation, and leave `home-manager switch` to the user.

- [ ] **Step 1: Edit the workflow:**
  - Keep steps 1–9 as they are.
  - Change step 10 so that approval also authorises publishing after checks pass, with no second prompt.
  - Insert a new step between approval and publish, called **Prepare**:
    - Discover the repo's check commands from `package.json` scripts / build files and its CI workflow files.
    - Run format, lint, build, and unit tests with coverage (≥ 80%; use the repo's coverage gate script if it
      has one), and the Sonar CLI scan.
    - On a failure, fix it, commit, and re-run.
    - If the same check still fails after 2 fix attempts, stop, report the failing check and its output, and do
      **not** push.
  - Step 11 (push + `gh pr create`) runs only after Prepare passes.
  - Add a final line: after publish, if PR CI fails, the user may ask the builder to fix it using
    `gh run view <run-id> --log-failed`.

- [ ] **Step 2: Verify.** `git -C ~/persona/nix-files diff -- agents/skills/publish-jira-branch/SKILL.md` shows
  only these changes, and the frontmatter `name`/`description` are unchanged.

- [ ] **Step 3: Hand off.** Tell the user to run their home-manager switch, and that the change is staged and
  uncommitted in `nix-files`.
