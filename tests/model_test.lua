package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
local model = require 'git-pipelines.ui.model'

local function test_group_items()
  local a = { number = 1, worktree = '/x/w1' }
  local b = { number = 2 }
  local c = { number = 3, worktree = '/x/w2' }
  local d = { number = 4, worktree = '/x/w1' }
  local groups = model.group_items { a, b, c, d }
  assert(#groups == 3, 'expected 3 groups, got ' .. #groups)
  assert(groups[1].name == 'w1' and groups[1].items[1] == a and groups[1].items[2] == d and #groups[1].items == 2)
  assert(groups[2].name == 'w2' and groups[2].items[1] == c and #groups[2].items == 1)
  assert(groups[3].name == 'other' and groups[3].items[1] == b and #groups[3].items == 1)
  assert(#model.group_items { a } == 1, 'no empty other group')
end

local function test_pr_header_badges()
  local icon_for = function(k)
    return ({ pass = '✓', pending = '…', fail = '✗' })[k] or k
  end
  local shorten = function(t)
    return t
  end
  local function header(dev_state)
    return model.pr_header({ repo = 'o/fe', number = 1, title = 't', summary_state = 'pass', dev_state = dev_state },
      false, icon_for, shorten)
  end
  assert(vim.endswith(header 'deployed', '[dev ✓]'), header 'deployed')
  assert(vim.endswith(header 'deploying', '[dev …]'))
  assert(vim.endswith(header 'failed', '[dev ✗]'))
  assert(vim.endswith(header 'waiting', '[dev –]'))
  assert(not header(nil):find('[dev', 1, true))
end

local function test_dev_eligible()
  local refresh = require 'git-pipelines.refresh'
  local cfg = { workflow = 'Dev deploy', branch = 'develop', merged_days = 3 }
  assert(refresh.dev_eligible({ state = 'MERGED', base_ref_name = 'develop', merge_commit_sha = 'abc' }, cfg) == true)
  assert(refresh.dev_eligible({ state = 'OPEN', base_ref_name = 'develop', merge_commit_sha = 'abc' }, cfg) == false)
  assert(refresh.dev_eligible({ state = 'MERGED', base_ref_name = 'master', merge_commit_sha = 'abc' }, cfg) == false)
  assert(refresh.dev_eligible({ state = 'MERGED', base_ref_name = 'develop' }, cfg) == false)
end

local function test_item_highlight()
  local hl = model.item_highlight
  assert(hl { summary_state = 'pass' } == 'GitPipelinesPass')
  assert(hl { summary_state = 'pass', review_approved = true } == 'GitPipelinesApproved')
  assert(hl { summary_state = 'pending', review_approved = true } == 'GitPipelinesApproved')
  assert(hl { summary_state = 'pass', review_approved = true, dev_state = 'deployed' } == 'GitPipelinesDevDeployed')
  assert(hl { summary_state = 'pass', dev_state = 'waiting' } == 'GitPipelinesPass')
  assert(hl { summary_state = 'fail', review_approved = true, dev_state = 'deployed' } == 'GitPipelinesFail',
    'a failing PR stays red')
end

test_group_items()
test_item_highlight()
test_pr_header_badges()
test_dev_eligible()
print 'model_test: ok'
