package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
local hidden = require 'git-pipelines.hidden'

local function test_hide_merged_pr()
  local path = vim.fn.tempname()
  local merged = { repo = 'o/fe', number = 1, state = 'MERGED', summary_state = 'pass' }
  local open = { repo = 'o/fe', number = 2, state = 'OPEN', summary_state = 'pass' }
  local state = { items = { merged, open }, counts = {} }
  local opts = { blacklist = { prs = { 2296 } } }

  assert(hidden.hide(state, opts, open, path) == false, 'open PRs are not hidden')
  assert(#state.items == 2)

  assert(hidden.hide(state, opts, merged, path) == true)
  assert(#state.items == 1 and state.items[1] == open, 'merged PR removed from the list')
  assert(state.counts.total == 1, 'counts recomputed')
  assert(vim.tbl_contains(opts.blacklist.prs, 'o/fe#1'), 'filtered on the next refresh')
  assert(vim.deep_equal(hidden.load(path), { 'o/fe#1' }), 'persisted across restarts')

  assert(vim.deep_equal(hidden.load(vim.fn.tempname()), {}), 'missing file loads empty')
end

test_hide_merged_pr()
print 'hidden_test: ok'
