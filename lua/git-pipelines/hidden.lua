-- Merged PRs the user hid by hand, so they don't linger for dev_deploy.merged_days. Persisted across restarts.
local state_module = require 'git-pipelines.state'

local M = {}

---@return string
function M.path()
  return vim.fs.joinpath(vim.fn.stdpath 'state', 'git-pipelines-hidden.json')
end

---@param path string
---@return string[]
function M.load(path)
  local fd = io.open(path, 'r')
  if not fd then
    return {}
  end
  local ok, keys = pcall(vim.json.decode, fd:read '*a')
  fd:close()
  return ok and type(keys) == 'table' and keys or {}
end

-- shortcut: the file is never pruned; it grows by one short key per hidden PR, prune if it ever matters.
---@param state GitPipelinesState
---@param opts GitPipelinesConfig
---@param item GitPipelinesItem
---@param path string
---@return boolean hidden
function M.hide(state, opts, item, path)
  if not item or item.state ~= 'MERGED' then
    return false
  end
  local key = string.format('%s#%s', item.repo, item.number)

  local keys = M.load(path)
  if not vim.tbl_contains(keys, key) then
    table.insert(keys, key)
    vim.fn.mkdir(vim.fs.dirname(path), 'p')
    local fd = assert(io.open(path, 'w'))
    fd:write(vim.json.encode(keys))
    fd:close()
  end

  opts.blacklist = opts.blacklist or {}
  opts.blacklist.prs = opts.blacklist.prs or {}
  table.insert(opts.blacklist.prs, key)
  state.items = vim.tbl_filter(function(other)
    return other ~= item and not (other.repo == item.repo and other.number == item.number)
  end, state.items)
  state_module.recompute_counts(state)
  return true
end

return M
