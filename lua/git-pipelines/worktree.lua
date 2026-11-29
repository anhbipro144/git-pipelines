-- Maps PRs to the superproject worktree whose submodule checkout holds their branch (or commit).
local M = {}

---@param path string
---@return string|nil
local function read_file(path)
  local fd = io.open(path, 'r')
  if not fd then
    return nil
  end
  local text = fd:read '*a'
  fd:close()
  return text
end

---@param text string
---@return string[]
function M.parse_porcelain(text)
  local paths = {}
  for line in vim.gsplit(text or '', '\n', { plain = true }) do
    local path = line:match '^worktree (.+)$'
    if path then
      table.insert(paths, path)
    end
  end
  return paths
end

---@param url string
---@return string|nil
local function repo_from_url(url)
  local repo = url:match 'github%.com[:/](.+)$'
  if not repo then
    return nil
  end
  return (repo:gsub('%.git$', ''):gsub('/$', ''))
end

---@param text string
---@return {path: string, repo: string}[]
function M.parse_gitmodules(text)
  local subs = {}
  local current
  for line in vim.gsplit(text or '', '\n', { plain = true }) do
    if line:match '^%s*%[submodule ' then
      current = {}
      table.insert(subs, current)
    elseif current then
      local key, value = line:match '^%s*(%w+)%s*=%s*(.-)%s*$'
      if key == 'path' then
        current.path = value
      elseif key == 'url' then
        current.repo = repo_from_url(value)
      end
    end
  end
  return vim.tbl_filter(function(sub)
    return sub.path ~= nil and sub.repo ~= nil
  end, subs)
end

---@param sub_dir string
---@return string|nil
function M.resolve_gitdir(sub_dir)
  local dot_git = vim.fs.joinpath(sub_dir, '.git')
  local stat = vim.uv.fs_stat(dot_git)
  if not stat then
    return nil
  end
  if stat.type == 'directory' then
    return vim.fs.normalize(dot_git)
  end

  local target = (read_file(dot_git) or ''):match '^gitdir:%s*(.-)%s*$'
  if not target or target == '' then
    return nil
  end
  if not target:match '^/' then
    target = vim.fs.joinpath(sub_dir, target)
  end
  return vim.fs.normalize(target)
end

---@param text string
---@return {branch: string|nil, sha: string|nil}
function M.parse_head(text)
  text = vim.trim(text or '')
  local branch = text:match '^ref:%s*refs/heads/(.+)$'
  if branch then
    return { branch = branch }
  end
  if text:match '^%x+$' and #text == 40 then
    return { sha = text }
  end
  return {}
end

---@param root string
---@param exclude string[]
---@return GitPipelinesWorktreeIndex
function M.build_index(root, exclude)
  ---@type GitPipelinesWorktreeIndex
  local index = { by_branch = {}, by_sha = {} }
  if not root or vim.fn.isdirectory(root) == 0 then
    return index
  end

  local modules = read_file(vim.fs.joinpath(root, '.gitmodules'))
  if not modules then
    return index
  end

  local ok, result = pcall(function()
    return vim.system({ 'git', '-C', root, 'worktree', 'list', '--porcelain' }, { text = true }):wait()
  end)
  if not ok or result.code ~= 0 then
    return index
  end

  local skip = {}
  for _, name in ipairs(exclude or {}) do
    skip[name] = true
  end
  local subs = vim.tbl_filter(function(sub)
    return not skip[sub.path]
  end, M.parse_gitmodules(modules))

  for _, worktree in ipairs(M.parse_porcelain(result.stdout)) do
    for _, sub in ipairs(subs) do
      local gitdir = M.resolve_gitdir(vim.fs.joinpath(worktree, sub.path))
      local head = gitdir and M.parse_head(read_file(vim.fs.joinpath(gitdir, 'HEAD')) or '') or {}
      -- First worktree wins when two check out the same branch/commit.
      if head.branch then
        local key = sub.repo .. '\0' .. head.branch
        index.by_branch[key] = index.by_branch[key] or worktree
      end
      if head.sha then
        local key = sub.repo .. '\0' .. head.sha
        index.by_sha[key] = index.by_sha[key] or worktree
      end
    end
  end

  return index
end

---@param index GitPipelinesWorktreeIndex
---@param item GitPipelinesItem
---@return string|nil
function M.match(index, item)
  return index.by_branch[(item.repo or '') .. '\0' .. (item.head_ref_name or '')]
    or index.by_sha[(item.repo or '') .. '\0' .. (item.head_sha or '')]
end

return M
