package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path

local util = require 'git-pipelines.util'
util.has_gh = function() return true end
local nprd = require 'git-pipelines.nprd'
local defaults = require 'git-pipelines.defaults'
local config = { nprd_internal = { command = 'nvim', space = 'test', mention = 'users/1', github_login = 'reviewer' } }
local first = { url = 'https://github.com/example/repo/pull/1' }
local second = { url = 'https://github.com/example/repo/pull/2' }

local function preview(prs)
  nprd.send(prs, config, function(message) error(message) end)
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  vim.api.nvim_win_close(0, true)
  return table.concat(lines, '\n')
end

local single = preview(first)
assert(single:find('check giúp em ' .. first.url .. ' nha', 1, true), single)
config.nprd_internal.message = defaults.nprd_internal.message
assert(preview(first):find('check giúp em ' .. first.url .. ' nha', 1, true))
local multiple = preview({ first, second })
assert(multiple:find('\n' .. first.url .. '\n' .. second.url .. '\n', 1, true), multiple)
print 'nprd_test: ok'
