package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
local deploy = require 'git-pipelines.deploy'

local MERGED = '2026-11-28T09:00:00Z'

local function run(sha, created_at, status, conclusion)
  return { head_sha = sha, created_at = created_at, status = status, conclusion = conclusion }
end

local function test_merged_search_query()
  local now = os.time { year = 2026, month = 11, day = 29, hour = 12 }
  assert(deploy.merged_search_query(3, now) == 'is:pr is:merged author:@me archived:false merged:>=2026-11-26',
    deploy.merged_search_query(3, now))
end

local function test_latest_success()
  local runs = {
    run('c', '2026-11-28T10:00:00Z', 'in_progress', nil),
    run('b', '2026-11-28T09:30:00Z', 'completed', 'failure'),
    run('a', '2026-11-28T09:10:00Z', 'completed', 'success'),
    run('z', '2026-11-27T09:10:00Z', 'completed', 'success'),
  }
  assert(deploy.latest_success(runs).head_sha == 'a')
  assert(deploy.latest_success({ runs[1] }) == nil)
end

local function test_decide_deployed()
  assert(deploy.decide(MERGED, { run('a', '2026-11-28T09:01:00Z', 'completed', 'success') }, true) == 'deployed')
end

local function test_decide_superseded()
  local runs = {
    run('later', '2026-11-28T09:05:00Z', 'completed', 'success'),
    run('mine', '2026-11-28T09:01:00Z', 'completed', 'cancelled'),
  }
  assert(deploy.decide(MERGED, runs, true) == 'deployed')
end

local function test_decide_deploying()
  local runs = {
    run('mine', '2026-11-28T09:01:00Z', 'in_progress', nil),
    run('old', '2026-11-27T09:00:00Z', 'completed', 'success'),
  }
  assert(deploy.decide(MERGED, runs, false) == 'deploying')
end

local function test_decide_failed()
  local runs = {
    run('mine', '2026-11-28T09:01:00Z', 'completed', 'failure'),
    run('old', '2026-11-27T09:00:00Z', 'completed', 'success'),
  }
  assert(deploy.decide(MERGED, runs, false) == 'failed')
end

local function test_decide_waiting()
  assert(deploy.decide(MERGED, { run('old', '2026-11-27T09:00:00Z', 'completed', 'success') }, false) == 'waiting')
end

local function test_decide_no_runs()
  assert(deploy.decide(MERGED, {}, nil) == nil)
end

local function test_decide_compare_error()
  assert(deploy.decide(MERGED, { run('old', '2026-11-27T09:00:00Z', 'completed', 'success') }, nil) == 'waiting')
end

test_merged_search_query()
test_latest_success()
test_decide_deployed()
test_decide_superseded()
test_decide_deploying()
test_decide_failed()
test_decide_waiting()
test_decide_no_runs()
test_decide_compare_error()
print 'deploy_test: ok'
