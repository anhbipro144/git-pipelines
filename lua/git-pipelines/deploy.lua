-- Dev deploy status for merged PRs: is the merge commit contained in the latest successful deploy run?
local github = require 'git-pipelines.github'

local M = {}

---@param days integer
---@param now integer
---@return string
function M.merged_search_query(days, now)
  return 'is:pr is:merged author:@me archived:false merged:>=' .. os.date('!%Y-%m-%d', now - days * 86400)
end

---@param runs GitPipelinesDeployRun[] newest first
---@return GitPipelinesDeployRun|nil
function M.latest_success(runs)
  for _, run in ipairs(runs or {}) do
    if run.status == 'completed' and run.conclusion == 'success' then
      return run
    end
  end
  return nil
end

---@param merged_at string
---@param runs GitPipelinesDeployRun[] newest first
---@param contains boolean|nil whether the latest successful run includes the merge commit (nil = unknown)
---@return GitPipelinesDevState|nil
function M.decide(merged_at, runs, contains)
  if not runs or #runs == 0 then
    return nil
  end
  if contains == true then
    return 'deployed'
  end

  local newest_completed
  for _, run in ipairs(runs) do
    if (run.created_at or '') >= (merged_at or '') then
      if run.status ~= 'completed' then
        return 'deploying'
      end
      newest_completed = newest_completed or run
    end
  end

  if newest_completed and newest_completed.conclusion == 'failure' then
    return 'failed'
  end
  return 'waiting'
end

---@param repo string
---@param cfg {workflow: string, branch: string}
---@param cb fun(runs: GitPipelinesDeployRun[]|nil, err: string|nil)
function M.fetch_runs(repo, cfg, cb)
  github.json_command({
    'gh', 'api', '-X', 'GET', string.format('repos/%s/actions/runs', repo),
    '-f', 'branch=' .. cfg.branch, '-f', 'event=push', '-f', 'per_page=50',
    '--jq', '[.workflow_runs[] | {name, head_sha, status, conclusion, created_at}]',
  }, function(payload, err)
    if err then
      cb(nil, err)
      return
    end
    cb(vim.tbl_filter(function(run)
      return run.name == cfg.workflow
    end, payload or {}), nil)
  end)
end

---@param repo string
---@param merge_sha string
---@param deploy_sha string
---@param cb fun(contains: boolean|nil, err: string|nil)
function M.fetch_contains(repo, merge_sha, deploy_sha, cb)
  github.json_command({
    'gh', 'api', string.format('repos/%s/compare/%s...%s', repo, merge_sha, deploy_sha), '--jq', '{status}',
  }, function(payload, err)
    if err then
      cb(nil, err)
      return
    end
    local status = payload and payload.status
    cb(status == 'identical' or status == 'ahead', nil)
  end)
end

return M
