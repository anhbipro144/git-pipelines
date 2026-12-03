package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
local github = require 'git-pipelines.github'

local function test_sort_by_latest_update()
  local fail_old = { number = 1, summary_state = 'fail', updated_at = '2026-12-01T10:00:00Z', workflows = {} }
  local pass_new = { number = 2, summary_state = 'pass', updated_at = '2026-12-03T10:00:00Z', workflows = {} }
  local pending_mid = { number = 3, summary_state = 'pending', updated_at = '2026-12-02T10:00:00Z', workflows = {} }
  local items = { fail_old, pass_new, pending_mid }
  github.sort_items(items)
  local order = vim.tbl_map(function(i) return i.number end, items)
  assert(vim.deep_equal(order, { 2, 3, 1 }), 'newest first regardless of CI state, got ' .. vim.inspect(order))
end

test_sort_by_latest_update()
print 'sort_test: ok'
