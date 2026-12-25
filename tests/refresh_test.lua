package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
local github = require 'git-pipelines.github'
local deploy = require 'git-pipelines.deploy'
local util = require 'git-pipelines.util'
local refresh_mod = require 'git-pipelines.refresh'
local ci_notify = require 'git-pipelines.ci_notify'

local calls
local compare_result
local workflow_result

local still_running = { summary_state = 'fail', pending_count = 1, workflows = { { id = 1, run_attempt = 1 } } }
local finished = { summary_state = 'fail', pending_count = 0, workflows = { { id = 1, run_attempt = 1 } } }

-- Async stubs (vim.schedule) so the refresh chain runs the way it does with real gh calls.
local function later(fn)
  vim.schedule(fn)
end

util.has_gh = function()
  return true
end
github.fetch_pull_requests = function(_, cb)
  later(function()
    cb({
      {
        repo = 'o/fe', number = 7, head_sha = 'h', state = 'MERGED', merged_at = '2026-11-28T09:00:00Z',
        base_ref_name = 'develop', merge_commit_sha = 'm',
      },
    }, nil)
  end)
end
github.fetch_workflows_for_pr = function(item, cb)
  calls.workflows = calls.workflows + 1
  later(function()
    cb(vim.tbl_extend('force', item, workflow_result))
  end)
end
github.fetch_reviewer_approval = function(_, _, cb)
  calls.approval = calls.approval + 1
  later(function()
    cb(true, 'x', nil)
  end)
end
deploy.fetch_runs = function(_, _, cb)
  calls.runs = calls.runs + 1
  later(function()
    cb({ { head_sha = 'd', created_at = '2026-11-28T09:01:00Z', status = 'completed', conclusion = 'success' } }, nil)
  end)
end
deploy.fetch_contains = function(_, _, _, cb)
  calls.compare = calls.compare + 1
  later(function()
    cb(compare_result[1], compare_result[2])
  end)
end

---@param over table|nil extra opts
local function new_refresh(over)
  local state = { enabled = true, generation = 0, items = {}, counts = { pending = 0 } }
  local refresh = refresh_mod.new {
    opts = vim.tbl_extend('force', {
      concurrent_requests = 4,
      refresh_ms = 30000,
      refresh_pending_ms = 10000,
      worktree_root = '/nonexistent',
      dev_deploy = { workflow = 'Dev deploy', branch = 'develop', merged_days = 3 },
    }, over or {}),
    state = state,
    redraw = function() end,
    recompute_counts = function() end,
  }
  local function run()
    refresh(true)
    assert(vim.wait(1000, function()
      return not state.inflight
    end), 'refresh never finished')
  end
  return state, run
end

local function reset()
  calls = { workflows = 0, approval = 0, runs = 0, compare = 0 }
  workflow_result = { summary_state = 'pass', pending_count = 0, workflows = {} }
end

local function test_compare_error_no_badge()
  reset()
  compare_result = { nil, 'HTTP 502' }
  local state, run = new_refresh()
  run()
  assert(state.items[1].dev_state == nil, 'compare error should leave no badge, got ' .. tostring(state.items[1].dev_state))
end

local function test_final_merged_pr_is_cached()
  reset()
  compare_result = { true, nil }
  local state, run = new_refresh()
  run()
  assert(state.items[1].dev_state == 'deployed')
  run()
  assert(#state.items == 1 and state.items[1].dev_state == 'deployed', 'cached item still rendered')
  assert(calls.workflows == 1 and calls.approval == 1 and calls.compare == 1 and calls.runs == 1,
    vim.inspect(calls))
end

local function test_waiting_merged_pr_is_refetched()
  reset()
  compare_result = { false, nil }
  local _, run = new_refresh()
  run()
  run()
  assert(calls.compare == 2 and calls.workflows == 2, vim.inspect(calls))
end

local function test_merged_pr_with_running_workflows_is_refetched()
  reset()
  compare_result = { true, nil }
  workflow_result = still_running
  local _, run = new_refresh()
  run()
  run()
  assert(calls.workflows == 2, 'cached while a workflow was still running')
end

local function test_running_workflow_keeps_fast_timer()
  reset()
  compare_result = { true, nil }
  workflow_result = still_running
  local interval
  local state, run = new_refresh()
  state.timer = {
    is_closing = function()
      return false
    end,
    stop = function() end,
    start = function(_, ms)
      interval = ms
    end,
  }
  run()
  assert(interval == 10000, 'one failed, one running: got ' .. tostring(interval))
  workflow_result = finished
  run()
  assert(interval == 30000, 'all finished: got ' .. tostring(interval))
end

local function test_finished_ci_sends_banner()
  local dir, send = ci_notify.dir, ci_notify.send
  local function banners(notify)
    reset()
    compare_result = { true, nil }
    local count = 0
    local marker_dir = vim.fn.tempname()
    ci_notify.dir = function()
      return marker_dir
    end
    ci_notify.send = function()
      count = count + 1
    end
    local _, run = new_refresh { notify = notify }
    workflow_result = still_running
    run()
    workflow_result = finished
    run()
    return count
  end
  local on, off = banners(true), banners(false)
  ci_notify.dir, ci_notify.send = dir, send
  assert(on == 1, 'expected one banner, got ' .. on)
  assert(off == 0, 'notify = false turns banners off')
end

-- Feeds one workflow result per refresh for the same merged PR and returns how many banners were sent.
local function merged_banners(results)
  reset()
  compare_result = { true, nil }
  local dir, send = ci_notify.dir, ci_notify.send
  local count, marker_dir = 0, vim.fn.tempname()
  ci_notify.dir = function()
    return marker_dir
  end
  ci_notify.send = function()
    count = count + 1
  end
  local _, run = new_refresh { notify = true }
  for _, result in ipairs(results) do
    workflow_result = result
    run()
  end
  ci_notify.dir, ci_notify.send = dir, send
  return count
end

local function test_merged_pr_survives_empty_workflow_list()
  local empty = { summary_state = 'missing', pending_count = 0, workflows = {} }
  local count = merged_banners { still_running, empty, finished }
  assert(count == 1, 'empty list was cached as final, banners: ' .. count)
end

local function test_merged_pr_rerun_sends_banner()
  local rerun = { { id = 1, run_attempt = 2 } }
  local count = merged_banners {
    still_running,
    finished,
    { summary_state = 'pending', pending_count = 1, workflows = rerun },
    { summary_state = 'pass', pending_count = 0, workflows = rerun },
  }
  assert(count == 2, 'failed result was cached as final, banners: ' .. count)
end

test_compare_error_no_badge()
test_final_merged_pr_is_cached()
test_waiting_merged_pr_is_refetched()
test_merged_pr_with_running_workflows_is_refetched()
test_running_workflow_keeps_fast_timer()
test_finished_ci_sends_banner()
test_merged_pr_survives_empty_workflow_list()
test_merged_pr_rerun_sends_banner()
print 'refresh_test: ok'
