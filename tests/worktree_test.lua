package.path = './lua/?.lua;./lua/?/init.lua;' .. package.path
local wt = require 'git-pipelines.worktree'

local function test_parse_porcelain()
  local text = table.concat({
    'worktree /r/main',
    'HEAD 02395da3887352a69a084c44291779ec2be21dd7',
    'branch refs/heads/master',
    '',
    'worktree /r/wt/a',
    'HEAD abb4e4dec7406f62d58305b22822dc70a535a80f',
    'detached',
    '',
    'worktree /r/wt/b',
    'HEAD 85bae0d49cab3f0f6fd2eb9fbabeb85dd5f1101e',
    'branch refs/heads/b',
    '',
  }, '\n')
  assert(vim.deep_equal(wt.parse_porcelain(text), { '/r/main', '/r/wt/a', '/r/wt/b' }))
end

local function test_parse_gitmodules()
  local text = [[
[submodule "om-nprd-backend"]
	path = om-nprd-backend
	url = git@github.com:ocean-network-express/om-nprd-backend.git
[submodule "om-nprd-frontend"]
	path = om-nprd-frontend
	url = git@github.com:ocean-network-express/om-nprd-frontend.git
[submodule "om-nprd-bff"]
	path = om-nprd-bff
	url = git@github.com:ocean-network-express/om-nprd-bff.git
[submodule "magenta"]
	path = magenta
	url = git@github.com:ocean-network-express/magenta.git
[submodule "web"]
	path = libs/web
	url = https://github.com/acme/web
]]
  local subs = wt.parse_gitmodules(text)
  assert(#subs == 5, 'expected 5 submodules, got ' .. #subs)
  assert(vim.deep_equal(subs[2], { path = 'om-nprd-frontend', repo = 'ocean-network-express/om-nprd-frontend' }))
  assert(vim.deep_equal(subs[5], { path = 'libs/web', repo = 'acme/web' }))
end

local function test_parse_head()
  assert(vim.deep_equal(wt.parse_head 'ref: refs/heads/feature/CNPRD-1-x\n', { branch = 'feature/CNPRD-1-x' }))
  local sha = 'abb4e4dec7406f62d58305b22822dc70a535a80f'
  assert(vim.deep_equal(wt.parse_head(sha .. '\n'), { sha = sha }))
end

local function tmpdir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  return vim.fs.normalize(vim.uv.fs_realpath(dir))
end

local function test_resolve_gitdir_relative()
  local dir = tmpdir()
  vim.fn.mkdir(dir .. '/sub', 'p')
  vim.fn.writefile({ 'gitdir: ../real/modules/sub' }, dir .. '/sub/.git')
  assert(wt.resolve_gitdir(dir .. '/sub') == dir .. '/real/modules/sub', wt.resolve_gitdir(dir .. '/sub'))
end

local function test_resolve_gitdir_dir()
  local dir = tmpdir()
  vim.fn.mkdir(dir .. '/sub/.git', 'p')
  assert(wt.resolve_gitdir(dir .. '/sub') == dir .. '/sub/.git')
end

local function test_read_head_missing()
  local dir = tmpdir()
  vim.fn.mkdir(dir .. '/sub', 'p')
  assert(wt.resolve_gitdir(dir .. '/sub') == nil)
end

local function test_build_index_missing_root()
  assert(vim.deep_equal(wt.build_index('/nonexistent', {}), { by_branch = {}, by_sha = {} }))
end

local function test_match()
  local index = {
    by_branch = { ['o/fe\0feat/x'] = '/w/one' },
    by_sha = { ['o/be\0abc'] = '/w/two' },
  }
  assert(wt.match(index, { repo = 'o/fe', head_ref_name = 'feat/x', head_sha = 'zzz' }) == '/w/one')
  assert(wt.match(index, { repo = 'o/be', head_ref_name = 'other', head_sha = 'abc' }) == '/w/two')
  assert(wt.match(index, { repo = 'o/bff', head_ref_name = 'feat/x', head_sha = 'abc' }) == nil)
end

local function test_list_branches()
  local dir = tmpdir()
  vim.fn.mkdir(dir .. '/refs/heads/feature', 'p')
  vim.fn.writefile({ 'abc' }, dir .. '/refs/heads/develop')
  vim.fn.writefile({ 'abc' }, dir .. '/refs/heads/feature/CNPRD-35813-route-type-filter')
  vim.fn.writefile({
    '# pack-refs with: peeled fully-peeled sorted',
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa refs/heads/bugfix/CNPRD-1-old',
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb refs/remotes/origin/develop',
    'cccccccccccccccccccccccccccccccccccccccc refs/heads/develop',
  }, dir .. '/packed-refs')
  local branches = wt.list_branches(dir)
  table.sort(branches)
  assert(vim.deep_equal(branches, { 'bugfix/CNPRD-1-old', 'develop', 'feature/CNPRD-35813-route-type-filter' }),
    vim.inspect(branches))
  assert(vim.deep_equal(wt.list_branches(dir .. '/missing'), {}))
end

test_list_branches()
test_parse_porcelain()
test_parse_gitmodules()
test_parse_head()
test_resolve_gitdir_relative()
test_resolve_gitdir_dir()
test_read_head_missing()
test_build_index_missing_root()
test_match()
print 'worktree_test: ok'
