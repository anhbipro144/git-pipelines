package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
local github = require 'git-pipelines.github'
local deploy = require 'git-pipelines.deploy'
local util = require 'git-pipelines.util'
local refresh_mod = require 'git-pipelines.refresh'

local calls
local compare_result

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
    item.summary_state = 'pass'
    item.workflows = {}
    cb(item)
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

local function new_refresh()
  local state = { enabled = true, generation = 0, items = {}, counts = { pending = 0 } }
  local refresh = refresh_mod.new {
    opts = {
      concurrent_requests = 4,
      worktree_root = '/nonexistent',
      dev_deploy = { workflow = 'Dev deploy', branch = 'develop', merged_days = 3 },
    },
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

test_compare_error_no_badge()
test_final_merged_pr_is_cached()
test_waiting_merged_pr_is_refetched()
print 'refresh_test: ok'
