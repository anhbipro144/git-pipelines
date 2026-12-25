# CI Finished Notification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Send one macOS banner with a sound when all of a PR's workflows have finished.

**Architecture:** A new module, `ci_notify.lua`, remembers which PR commits had running workflows, uses marker files so
only one Neovim sends each banner, and calls `osascript`. `refresh.lua` passes it every PR after its workflow fetch.

**Tech Stack:** Lua on Neovim 0.12 (`vim.system`, `vim.uv`), macOS `osascript`, headless `nvim -l` tests.

**Spec:** `docs/superpowers/specs/2026-12-25-ci-finished-notification-design.md`

## Global Constraints

- No new dependencies or config options. `opts.notify = false` turns the banners off.
- The sound is `Submarine`. The title is `Git Pipelines`.
- "Running" means `pending_count > 0`, never `summary_state == 'pending'`.
- PR text goes to `osascript` as arguments, never inside the script.
- Tests must never send a real banner or write to the real state directory.
- Run tests from the repo root: `nvim --headless -u NONE -l tests/<name>_test.lua`. Each prints `<name>_test: ok`.
- Work on branch `feat/ci-finished-notification`, not `main`.

## Review Focus

1. A PR title with quotes, backslashes or a newline: the banner shows it and nothing in it runs. (Task 1)
2. GitHub briefly returns no workflows while CI is running: no banner, and the real finish still sends one. (Task 1)
3. The marker directory cannot be written: the banner is still sent. (Task 1)
4. A new push while CI is running: no banner for the old commit, one for the new commit. (Task 1)
5. `osascript` is missing (not a Mac): no error, and refresh carries on. (Task 1)

---

### Task 1: Detect finished CI and send one banner

**Files:**
- Create: `lua/git-pipelines/ci_notify.lua`
- Modify: `lua/git-pipelines/github.lua` (workflow table in `fetch_workflows_for_pr`: add `run_attempt = run.run_attempt`)
- Modify: `lua/git-pipelines/types.lua` (`GitPipelinesWorkflow`: add `---@field run_attempt integer|nil`)
- Test: `tests/ci_notify_test.lua`

**Interfaces:**
- Consumes: `GitPipelinesItem` fields `repo`, `number`, `title`, `head_sha`, `workflows`, `summary_state`,
  `pending_count`, `fetch_error`.
- Produces:
  - `M.dir(): string`: `stdpath('state')/git-pipelines-notified`
  - `M.command(item): string[]`: the `osascript` command
  - `M.send(item)`: runs that command without blocking
  - `M.new(dir: string, send: fun(item)): fun(item)`: returns the function to call after each fetch

- [ ] **Step 1: Create the branch and commit the docs**

```bash
git switch -c feat/ci-finished-notification
git add docs/superpowers/specs/2026-12-25-ci-finished-notification-design.md docs/superpowers/plans/2026-12-25-ci-finished-notification.md
git commit -m "docs: design and plan for CI finished notification"
```

- [ ] **Step 2: Write the failing test** in `tests/ci_notify_test.lua`

Start with the same `package.path` line as the other tests. Helpers:

```lua
local function pr(pending, summary, over)
  return vim.tbl_extend('force', {
    repo = 'o/fe', number = 7, title = 'Fix login', head_sha = 'h1',
    pending_count = pending, summary_state = summary,
    workflows = { { id = 1, run_attempt = 1 }, { id = 2, run_attempt = 1 } },
  }, over or {})
end

-- Feeds the items in order and returns how many banners were sent.
local function sent(items, dir)
  local count = 0
  local observe = ci_notify.new(dir or vim.fn.tempname(), function() count = count + 1 end)
  for _, item in ipairs(items) do observe(item) end
  return count
end
```

Assertions, grouped into named test functions:

```lua
local fetch_error = { repo = 'o/fe', number = 7, head_sha = 'h1', summary_state = 'unknown', fetch_error = 'HTTP 502' }
local rerun = { workflows = { { id = 1, run_attempt = 2 }, { id = 2, run_attempt = 1 } } }

assert(sent { pr(1, 'pending'), pr(0, 'pass'), pr(0, 'pass') } == 1, 'pass fires once')
assert(sent { pr(1, 'pending'), pr(0, 'fail') } == 1, 'fail fires')
assert(sent { pr(2, 'pending'), pr(1, 'fail') } == 0, 'failed but still running')
assert(sent { pr(2, 'pending'), pr(1, 'fail'), pr(0, 'fail') } == 1, 'fires when the last one ends')
assert(sent { pr(0, 'pass') } == 0, 'already finished on first sight')
assert(sent { pr(1, 'pending'), fetch_error, pr(0, 'pass') } == 1, 'survives a fetch error')
assert(sent { pr(1, 'pending'), pr(0, 'missing', { workflows = {} }) } == 0, 'no workflows is not finished')
assert(sent { pr(1, 'pending'), pr(0, 'missing', { workflows = {} }), pr(0, 'pass') } == 1, 'real finish still fires')
assert(sent { pr(1, 'pending'), pr(0, 'pass', { head_sha = 'h2' }) } == 0, 'old commit never fires')
assert(sent { pr(1, 'pending'), pr(1, 'pending', { head_sha = 'h2' }), pr(0, 'pass', { head_sha = 'h2' }) } == 1)
assert(sent { pr(1, 'pending'), pr(0, 'fail'), pr(1, 'pending', rerun), pr(0, 'pass', rerun) } == 2, 'rerun fires again')

local shared = vim.fn.tempname()
assert(sent({ pr(1, 'pending'), pr(0, 'pass') }, shared) == 1)
assert(sent({ pr(1, 'pending'), pr(0, 'pass') }, shared) == 0, 'second Neovim stays quiet')
local reversed = { workflows = { { id = 2, run_attempt = 1 }, { id = 1, run_attempt = 1 } } }
assert(sent({ pr(1, 'pending'), pr(0, 'pass', reversed) }, shared) == 0, 'workflow order does not matter')

local file = vim.fn.tempname()
vim.fn.writefile({}, file)
assert(sent({ pr(1, 'pending'), pr(0, 'pass') }, file .. '/sub') == 1, 'unwritable directory still fires')

local title = 'Say "hi" \\ \n& more'
local cmd = ci_notify.command(pr(0, 'pass', { title = title }))
assert(cmd[1] == '/usr/bin/osascript')
assert(cmd[#cmd - 1] == 'o/fe #7')
assert(cmd[#cmd] == '✓ CI passed: ' .. title)
local script = table.concat(cmd, '\n', 1, #cmd - 2)
assert(script:find('sound name "Submarine"', 1, true) and script:find('with title "Git Pipelines"', 1, true))
assert(not script:find('Say', 1, true), 'title stays out of the script')
local function text(state)
  local c = ci_notify.command(pr(0, state))
  return c[#c]
end
assert(text 'fail' == '✗ CI failed: Fix login')
assert(text 'missing' == 'CI finished: Fix login', 'result GitHub did not classify')

local executable, system = vim.fn.executable, vim.system
vim.fn.executable = function() return 0 end
vim.system = function() error 'must not run' end
ci_notify.send(pr(0, 'pass'))
vim.fn.executable, vim.system = executable, system
```

- [ ] **Step 3: Run it.** Expected: FAIL, `module 'git-pipelines.ci_notify' not found`.

- [ ] **Step 4: Implement `lua/git-pipelines/ci_notify.lua`**, and add `run_attempt` to `github.lua` and `types.lua`

- **Tracking:** a table keyed by `repo#number@head_sha`. Ignore items that have `fetch_error` or no workflows, leaving
  the table as it is. If `pending_count > 0`, set the key. Otherwise, if the key is set, clear it and claim the marker.
- **Marker name:** `vim.fn.sha256` of the key plus the sorted `id:run_attempt` pairs.
- **Claiming:** `pcall(vim.fn.mkdir, dir, 'p')`, then `vim.uv.fs_open(path, 'wx', 420)` (0644). Close the handle on
  success. Stay quiet only when the error name (third return value) is `EEXIST`; otherwise send.
- **Script**, one `-e` per line, followed by the two arguments:

```applescript
on run argv
display notification (item 2 of argv) with title "Git Pipelines" subtitle (item 1 of argv) sound name "Submarine"
end run
```

- **`send`:** return if `vim.fn.executable '/usr/bin/osascript'` is 0; otherwise `vim.system(M.command(item))`.
- Add `-- shortcut: markers are never pruned; one empty file per finished CI run, prune if it ever matters.`

- [ ] **Step 5: Run it.** Expected: `ci_notify_test: ok`.

- [ ] **Step 6: Commit**

```bash
git add lua/git-pipelines/ci_notify.lua lua/git-pipelines/github.lua lua/git-pipelines/types.lua tests/ci_notify_test.lua
git commit -m "feat: detect finished CI and build the macOS banner"
```

---

### Task 2: Connect it to refresh

**Files:**
- Modify: `lua/git-pipelines/refresh.lua` (`is_settled`, `finish`, the `fetch_workflows_for_pr` callback)
- Test: `tests/refresh_test.lua`

**Interfaces:**
- Consumes: `ci_notify.dir()`, `ci_notify.send`, `ci_notify.new(dir, send)` from Task 1.
- Produces: nothing new.

- [ ] **Step 1: Write the failing tests** in `tests/refresh_test.lua`

Add a file-level `local workflow_result`, set in `reset()` to `{ summary_state = 'pass', pending_count = 0, workflows = {} }`.
The `fetch_workflows_for_pr` stub copies those fields onto the item. `new_refresh(over)` merges `over` into its `opts`,
adding `refresh_ms = 30000` and `refresh_pending_ms = 10000` to the defaults. Leave `notify` unset by default, so the
existing tests send nothing.

```lua
local still_running = { summary_state = 'fail', pending_count = 1, workflows = { { id = 1, run_attempt = 1 } } }
local finished = { summary_state = 'fail', pending_count = 0, workflows = { { id = 1, run_attempt = 1 } } }
```

- `test_merged_pr_with_running_workflows_is_refetched`: `compare_result = { true, nil }`,
  `workflow_result = still_running`, run twice, `assert(calls.workflows == 2)`.
- `test_running_workflow_keeps_fast_timer`: set `state.timer` to a stub with `is_closing` (returns false), `stop`, and
  `start` (records its interval). With `still_running`, `assert(interval == 10000)`; then with `finished`, run again and
  `assert(interval == 30000)`.
- `test_finished_ci_sends_banner`: replace `ci_notify.dir` with one returning a `tempname()` and `ci_notify.send` with a
  counter, before calling `new_refresh { notify = true }`. Run with `still_running`, then `finished`;
  `assert(count == 1)`. Repeat with `notify = false` and a new directory; `assert(count == 0)`. Restore both functions.

- [ ] **Step 2: Run it.** Expected: FAIL in `test_merged_pr_with_running_workflows_is_refetched` (1 call, not 2).

- [ ] **Step 3: Implement in `refresh.lua`**

- `is_settled`: also require `(item.pending_count or 0) == 0`.
- `finish`: use `refresh_pending_ms` when any of `state.items` has `(pending_count or 0) > 0`, in place of the
  `state.counts.pending > 0` check.
- `M.new`: when `opts.notify` is true, create the observer once with `ci_notify.new(ci_notify.dir(), ci_notify.send)`.
  Call it with `pr_item` in the `fetch_workflows_for_pr` callback, right after the generation check and before the
  approval fetch.

- [ ] **Step 4: Run every test**

```bash
for t in tests/*_test.lua; do nvim --headless -u NONE -l "$t" || echo "FAILED $t"; done
```

Expected: eight `ok` lines and no `FAILED`.

- [ ] **Step 5: Send a real banner**

```bash
nvim --headless -u NONE -l - <<'LUA'
package.path = './lua/?.lua;' .. package.path
local cmd = require('git-pipelines.ci_notify').command {
  repo = 'owner/repo', number = 2391, title = 'Fix "login" redirect', summary_state = 'pass',
}
local result = vim.system(cmd):wait()
assert(result.code == 0, result.stderr)
LUA
```

Expected: exit code 0. Ask the user to confirm that the banner appeared, the text (including `✓` and the quotes) is
right, and the sound differs from Claude's. An exit code of 0 does not prove macOS displayed it.

- [ ] **Step 6: Commit**

```bash
git add lua/git-pipelines/refresh.lua tests/refresh_test.lua
git commit -m "feat: notify when a PR's CI finishes"
```
