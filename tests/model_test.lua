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

test_group_items()
print 'model_test: ok'
