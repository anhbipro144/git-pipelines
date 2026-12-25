local github = require 'git-pipelines.github'
local util = require 'git-pipelines.util'
local worktree = require 'git-pipelines.worktree'
local deploy = require 'git-pipelines.deploy'
local ci_notify = require 'git-pipelines.ci_notify'

local M = {}

---@param opts GitPipelinesConfig
---@return string[]
local function configured_reviewer_logins(opts)
  local config = opts.nprd_internal or {}
  local logins = {}
  local seen = {}

  local function add(login)
    login = util.trim(login)
    local key = string.lower(login)
    if login ~= '' and not seen[key] then
      seen[key] = true
      table.insert(logins, login)
    end
  end

  add(config.github_login)
  for _, reviewer in ipairs(config.reviewers or {}) do
    add(reviewer.github_login)
  end

  return logins
end

---@param item GitPipelinesItem
---@param cfg GitPipelinesDevDeployConfig|nil
---@return boolean
function M.dev_eligible(item, cfg)
  return cfg ~= nil and item.state == 'MERGED' and item.base_ref_name == cfg.branch and item.merge_commit_sha ~= nil
end

-- A merged PR whose checks finished and whose dev state can no longer change needs no more API calls.
---@param item GitPipelinesItem
---@param cfg GitPipelinesDevDeployConfig|nil
---@return boolean
local function is_settled(item, cfg)
  local checks_done = item.summary_state == 'pass' or item.summary_state == 'fail' or item.summary_state == 'missing'
  checks_done = checks_done and (item.pending_count or 0) == 0 -- 'fail' can still have workflows running
  return item.state == 'MERGED' and checks_done and not item.review_error and not item.fetch_error
    and (not M.dev_eligible(item, cfg) or item.dev_state == 'deployed')
end

---@param item GitPipelinesItem
---@return string
local function settled_key(item)
  return string.format('%s#%s#%s', item.repo, item.number, item.merge_commit_sha or '')
end

---@class GitPipelinesRefreshParams
---@field opts GitPipelinesConfig
---@field state GitPipelinesState
---@field redraw fun()
---@field recompute_counts fun()

---@param params GitPipelinesRefreshParams
---@return fun(force?: boolean)
function M.new(params)
  local opts = params.opts
  local state = params.state
  local redraw = params.redraw
  local recompute_counts = params.recompute_counts
  local reviewer_logins = configured_reviewer_logins(opts)
  local settled = {} ---@type table<string, GitPipelinesItem>
  local observe_ci = opts.notify and ci_notify.new(ci_notify.dir(), ci_notify.send)
  local refresh

  ---@param success boolean
  ---@param err string|nil
  local function finish(success, err)
    state.inflight = false
    state.loading = false
    if success then
      state.error = nil
      state.last_sync = os.time()
    elseif err then
      state.error = err
    end

    redraw()

    if state.timer and not state.timer:is_closing() and state.enabled then
      local running = vim.iter(state.items):any(function(item)
        return (item.pending_count or 0) > 0
      end)
      local interval = running and opts.refresh_pending_ms or opts.refresh_ms
      state.timer:stop()
      state.timer:start(interval, 0, vim.schedule_wrap(function()
        refresh(false)
      end))
    end

    if state.pending_refresh then
      state.pending_refresh = false
      vim.schedule(function()
        refresh(true)
      end)
    end
  end

  ---@param force boolean|nil
  refresh = function(force)
    if not state.enabled and not force then
      return
    end

    if not util.has_gh() then
      state.error = 'gh CLI is not installed or not on $PATH'
      redraw()
      return
    end

    if state.inflight then
      state.pending_refresh = true
      return
    end

    state.inflight = true
    state.loading = true
    state.generation = state.generation + 1
    local generation = state.generation
    redraw()

    github.fetch_pull_requests(opts, function(items, err)
      if generation ~= state.generation then
        return
      end

      if err then
        finish(false, err)
        return
      end

      items = items or {}
      if vim.tbl_isempty(items) then
        state.items = {}
        recompute_counts()
        finish(true)
        return
      end

      local index = worktree.build_index(vim.fn.expand(opts.worktree_root or ''), opts.worktree_exclude_submodules)
      for _, item in ipairs(items) do
        item.worktree = worktree.match(index, item)
      end

      local hydrated = {}
      local total = #items
      local to_fetch = {}
      for _, item in ipairs(items) do
        local cached = item.state == 'MERGED' and settled[settled_key(item)]
        if cached then
          cached = vim.deepcopy(cached)
          cached.worktree = item.worktree
          table.insert(hydrated, cached)
        else
          table.insert(to_fetch, item)
        end
      end
      items = to_fetch

      local next_index = 1
      local active = 0
      local runs_by_repo = {}

      ---@param item GitPipelinesItem
      ---@param done fun()
      local function with_dev_state(item, done)
        if not M.dev_eligible(item, opts.dev_deploy) then
          done()
          return
        end
        local runs = runs_by_repo[item.repo] or {}
        local latest = deploy.latest_success(runs)
        if not latest then
          item.dev_state = deploy.decide(item.merged_at, runs, nil)
          done()
          return
        end
        deploy.fetch_contains(item.repo, item.merge_commit_sha, latest.head_sha, function(contains, err)
          if not err then -- on a compare error the state is unknown: no badge
            item.dev_state = deploy.decide(item.merged_at, runs, contains)
          end
          done()
        end)
      end

      local function maybe_finish()
        if next_index > #items and active == 0 then
          github.sort_items(hydrated)
          state.items = hydrated
          recompute_counts()
          finish(true)
        end
      end

      local function launch_more()
        while active < opts.concurrent_requests and next_index <= #items do
          local item = items[next_index]
          next_index = next_index + 1
          active = active + 1

          github.fetch_workflows_for_pr(item, function(pr_item)
            if generation ~= state.generation then
              return
            end

            if observe_ci then
              observe_ci(pr_item)
            end

            github.fetch_reviewer_approval(pr_item, reviewer_logins, function(approved, approved_by, review_err)
              if generation ~= state.generation then
                return
              end

              pr_item.review_approved = approved
              pr_item.approved_by = approved_by
              if review_err then
                pr_item.review_error = review_err
              end

              with_dev_state(pr_item, function()
                if generation ~= state.generation then
                  return
                end

                active = active - 1
                table.insert(hydrated, pr_item)
                if is_settled(pr_item, opts.dev_deploy) then
                  settled[settled_key(pr_item)] = vim.deepcopy(pr_item)
                end
                if active == 0 or #hydrated == total then
                  github.sort_items(hydrated)
                  state.items = vim.deepcopy(hydrated)
                  recompute_counts()
                  redraw()
                end

                launch_more()
                maybe_finish()
              end)
            end)
          end)
        end
      end

      -- Fetch Dev deploy runs once per repo that has eligible merged PRs, then hydrate PRs.
      local repos = {}
      for _, item in ipairs(items) do
        if M.dev_eligible(item, opts.dev_deploy) and not vim.tbl_contains(repos, item.repo) then
          table.insert(repos, item.repo)
        end
      end

      local waiting = #repos
      if waiting == 0 then
        launch_more()
        maybe_finish()
        return
      end
      for _, repo in ipairs(repos) do
        deploy.fetch_runs(repo, opts.dev_deploy, function(runs)
          if generation ~= state.generation then
            return
          end
          runs_by_repo[repo] = runs or {} -- fetch errors are logged by json_command; PR just gets no badge
          waiting = waiting - 1
          if waiting == 0 then
            launch_more()
            maybe_finish()
          end
        end)
      end
    end)
  end

  return refresh
end

---@param state GitPipelinesState
---@param refresh fun(force?: boolean)
function M.start_timer(state, refresh)
  state.timer = vim.uv.new_timer()
  state.timer:start(0, 0, vim.schedule_wrap(function()
    refresh(false)
  end))
end

return M
