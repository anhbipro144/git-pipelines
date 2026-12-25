package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
local ci_notify = require 'git-pipelines.ci_notify'
local github = require 'git-pipelines.github'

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
  local observe = ci_notify.new(dir or vim.fn.tempname(), function()
    count = count + 1
  end)
  for _, item in ipairs(items) do
    observe(item)
  end
  return count
end

local function test_fires_when_every_workflow_finished()
  assert(sent { pr(1, 'pending'), pr(0, 'pass'), pr(0, 'pass') } == 1, 'pass fires once')
  assert(sent { pr(1, 'pending'), pr(0, 'fail') } == 1, 'fail fires')
  assert(sent { pr(2, 'pending'), pr(1, 'fail') } == 0, 'failed but still running')
  assert(sent { pr(2, 'pending'), pr(1, 'fail'), pr(0, 'fail') } == 1, 'fires when the last one ends')
  assert(sent { pr(0, 'pass') } == 0, 'already finished on first sight')
end

local function test_incomplete_fetches_do_not_lose_or_fake_a_finish()
  local fetch_error = { repo = 'o/fe', number = 7, head_sha = 'h1', summary_state = 'unknown', fetch_error = 'HTTP 502' }
  local empty = pr(0, 'missing', { workflows = {} })
  assert(sent { pr(1, 'pending'), fetch_error, pr(0, 'pass') } == 1, 'survives a fetch error')
  assert(sent { pr(1, 'pending'), empty } == 0, 'no workflows is not finished')
  assert(sent { pr(1, 'pending'), empty, pr(0, 'pass') } == 1, 'real finish still fires')
end

local function test_new_push_starts_afresh()
  local h2 = { head_sha = 'h2' }
  assert(sent { pr(1, 'pending'), pr(0, 'pass', h2) } == 0, 'old commit never fires')
  assert(sent { pr(1, 'pending'), pr(1, 'pending', h2), pr(0, 'pass', h2) } == 1, 'new commit fires once')
end

local function test_rerun_fires_again()
  local rerun = { workflows = { { id = 1, run_attempt = 2 }, { id = 2, run_attempt = 1 } } }
  assert(sent { pr(1, 'pending'), pr(0, 'fail'), pr(1, 'pending', rerun), pr(0, 'pass', rerun) } == 2)
end

local function test_one_banner_across_neovims()
  local shared = vim.fn.tempname()
  local reversed = { workflows = { { id = 2, run_attempt = 1 }, { id = 1, run_attempt = 1 } } }
  assert(sent({ pr(1, 'pending'), pr(0, 'pass') }, shared) == 1)
  assert(sent({ pr(1, 'pending'), pr(0, 'pass') }, shared) == 0, 'second Neovim stays quiet')
  assert(sent({ pr(1, 'pending'), pr(0, 'pass', reversed) }, shared) == 0, 'workflow order does not matter')
end

local function test_unwritable_directory_still_fires()
  local file = vim.fn.tempname()
  vim.fn.writefile({}, file)
  assert(sent({ pr(1, 'pending'), pr(0, 'pass') }, file .. '/sub') == 1)
end

local function test_command_keeps_pr_text_out_of_the_script()
  local title = 'Say "hi" \\ \n& more'
  local cmd = ci_notify.command(pr(0, 'pass', { title = title }))
  assert(cmd[1] == '/usr/bin/osascript')
  assert(cmd[#cmd - 1] == 'o/fe #7')
  assert(cmd[#cmd] == '✓ CI passed: ' .. title)
  local script = table.concat(cmd, '\n', 1, #cmd - 2)
  assert(script:find('sound name "Submarine"', 1, true) and script:find('with title "Git Pipelines"', 1, true))
  assert(not script:find('Say', 1, true), 'title stays out of the script')

  local function text(summary)
    local c = ci_notify.command(pr(0, summary))
    return c[#c]
  end
  assert(text 'fail' == '✗ CI failed: Fix login')
  assert(text 'missing' == 'CI finished: Fix login', 'result GitHub did not classify')
end

local function test_missing_osascript_is_ignored()
  local executable, system = vim.fn.executable, vim.system
  vim.fn.executable = function()
    return 0
  end
  vim.system = function()
    error 'must not run'
  end
  local ok, err = pcall(ci_notify.send, pr(0, 'pass'))
  vim.fn.executable, vim.system = executable, system
  assert(ok, err)
end

-- Without the attempt number a rerun would reuse the first run's marker and stay silent.
local function test_fetch_keeps_run_attempt()
  local system = vim.system
  vim.system = function(_, _, cb)
    cb { code = 0, stdout = '{"workflow_runs":[{"id":1,"workflow_id":5,"run_attempt":3,"status":"in_progress"}]}' }
  end
  local result
  github.fetch_workflows_for_pr({ repo = 'o/fe', head_sha = 'h1' }, function(item)
    result = item
  end)
  vim.wait(1000, function()
    return result ~= nil
  end)
  vim.system = system
  assert(result and result.workflows[1].run_attempt == 3)
end

test_fires_when_every_workflow_finished()
test_incomplete_fetches_do_not_lose_or_fake_a_finish()
test_new_push_starts_afresh()
test_rerun_fires_again()
test_one_banner_across_neovims()
test_unwritable_directory_still_fires()
test_command_keeps_pr_text_out_of_the_script()
test_missing_osascript_is_ignored()
test_fetch_keeps_run_attempt()
print 'ci_notify_test: ok'
