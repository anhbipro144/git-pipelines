-- macOS banner when all of a PR's workflows have finished, sent once however many Neovims are open.
local M = {}

local OSASCRIPT = '/usr/bin/osascript'

---@return string
function M.dir()
  return vim.fs.joinpath(vim.fn.stdpath 'state', 'git-pipelines-notified')
end

---@param item GitPipelinesItem
---@return string[]
function M.command(item)
  local result = ({ pass = '✓ CI passed', fail = '✗ CI failed' })[item.summary_state] or 'CI finished'
  -- PR text goes in as arguments: a title inside the script could break or inject AppleScript.
  return {
    OSASCRIPT,
    '-e', 'on run argv',
    '-e', 'display notification (item 2 of argv) with title "Git Pipelines" subtitle (item 1 of argv) sound name "Submarine"',
    '-e', 'end run',
    string.format('%s #%s', item.repo, item.number),
    string.format('%s: %s', result, item.title),
  }
end

---@param item GitPipelinesItem
function M.send(item)
  if vim.fn.executable(OSASCRIPT) == 1 then
    vim.system(M.command(item))
  end
end

-- shortcut: markers are never pruned; one empty file per finished CI run, prune if it ever matters.
---@param dir string
---@param key string
---@param workflows GitPipelinesWorkflow[]
---@return boolean claimed false when another Neovim already sent this banner
local function claim(dir, key, workflows)
  local runs = vim.tbl_map(function(workflow)
    return string.format('%s:%s', workflow.id, workflow.run_attempt)
  end, workflows)
  table.sort(runs)
  local name = vim.fn.sha256(key .. '|' .. table.concat(runs, ','))

  pcall(vim.fn.mkdir, dir, 'p')
  local fd, _, code = vim.uv.fs_open(vim.fs.joinpath(dir, name), 'wx', 420) -- 0644
  if fd then
    vim.uv.fs_close(fd)
  end
  return code ~= 'EEXIST'
end

---@param dir string marker directory shared by all Neovims
---@param send fun(item: GitPipelinesItem)
---@return fun(item: GitPipelinesItem) observe call after each workflow fetch
function M.new(dir, send)
  local running = {} ---@type table<string, boolean>

  return function(item)
    if item.fetch_error or #item.workflows == 0 then
      return
    end

    local key = string.format('%s#%s@%s', item.repo, item.number, item.head_sha)
    if item.pending_count > 0 then
      running[key] = true
    elseif running[key] then
      running[key] = nil
      if claim(dir, key, item.workflows) then
        send(item)
      end
    end
  end
end

return M
