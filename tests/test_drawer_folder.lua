-- The drawer's folder keys (ui/drawer_folder.lua): `K` names a row's folder, `A` picks a folder
-- and starts a new session there. Pure parts first, then child Neovims.
local eq = MiniTest.expect.equality
local folder = require('agent-ide.ui.drawer_folder')
local model = require('agent-ide.ui.drawer_model')
local child = MiniTest.new_child_neovim()

local tmp

local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    tmp = vim.fn.resolve(vim.fn.tempname())
    vim.fn.mkdir(tmp, 'p')
  end,
  post_case = function()
    child.stop()
    vim.fn.delete(tmp, 'rf')
  end,
  post_once = function() child.stop() end,
} })

-- Pure ---------------------------------------------------------------------------------------

T['describe: git root, folder without git, unknown folder, session and work tree folders'] = function()
  local git = { key = '/w/repo', name = 'repo', root = '/w/repo', is_git = true, sessions = {} }
  eq(folder.describe({ type = 'project', project = git }), { { 'repo', '/w/repo', 'git root' } })
  eq(folder.describe({ type = 'session', project = git, session = { cwd = '/w/repo/sub' } }),
    { { 'repo', '/w/repo', 'git root' }, { 'session', '/w/repo/sub' } })
  eq(folder.describe({ type = 'session', project = git, session = { cwd = '/w/repo' } }), { { 'repo', '/w/repo', 'git root' } })
  eq(folder.describe({ type = 'git_file', project = git, root = '/w/repo-wt' }),
    { { 'repo', '/w/repo', 'git root' }, { 'worktree', '/w/repo-wt' } })
  local plain = { key = '/w/notes', name = 'notes', is_git = false, missing = true, sessions = {} }
  eq(folder.describe({ type = 'project', project = plain }), { { 'notes', '/w/notes', 'no git, folder missing' } })
  eq(folder.describe({ type = 'project', project = { key = 'old', name = 'old', sessions = {} } }),
    { { 'old', '?', 'no session records its folder' } })
  eq(folder.describe({ type = 'hint' }), nil)
  eq(folder.describe(nil), nil)
end

T['project_of: keyed by the git root of a sub-folder, else by the folder itself'] = function()
  vim.fn.mkdir(tmp .. '/repo/.git', 'p')
  vim.fn.mkdir(tmp .. '/repo/sub', 'p')
  vim.fn.mkdir(tmp .. '/plain', 'p')
  local p = folder.project_of(tmp .. '/repo/sub/')
  eq({ p.key, p.name, p.root, p.is_git, p.cwd, #p.sessions }, { tmp .. '/repo', 'repo', tmp .. '/repo', true, tmp .. '/repo/sub', 0 })
  p = folder.project_of(tmp .. '/plain')
  eq({ p.key, p.name, p.root, p.is_git, p.cwd }, { tmp .. '/plain', 'plain', nil, false, tmp .. '/plain' })
  -- a symlink to a sub-folder of the repository: the folder it points to, in the repository's project
  vim.fn.mkdir(tmp .. '/links', 'p')
  vim.uv.fs_symlink(tmp .. '/repo/sub', tmp .. '/links/sub')
  p = folder.project_of(tmp .. '/links/sub')
  eq({ p.key, p.cwd }, { tmp .. '/repo', tmp .. '/repo/sub' })
end

T['with_added: added folders in front until a scan lists their key'] = function()
  local listed = { { key = '/a', sessions = { {} } } }
  eq(model.with_added(listed), listed)
  model.add_folder({ key = '/new', activity = 1, sessions = {} })
  model.add_folder({ key = '/newer', activity = 2, sessions = {} })
  local keys = vim.tbl_map(function(p) return p.key end, model.with_added(listed))
  eq(keys, { '/newer', '/new', '/a' })
  -- a scan lists /new: it is no longer added
  keys = vim.tbl_map(function(p) return p.key end, model.with_added({ { key = '/new', sessions = { {} } } }))
  eq(keys, { '/newer', '/new' })
  keys = vim.tbl_map(function(p) return p.key end, model.with_added({ { key = '/a', sessions = { {} } } }))
  eq(keys, { '/newer', '/a' })
  model.with_added({ { key = '/newer', sessions = {} } })
end

-- In the drawer -----------------------------------------------------------------------------

local function start(folders)
  local projects = tmp .. '/projects'
  vim.fn.mkdir(projects .. '/-x-one', 'p')
  local rec = vim.json.encode({ type = 'user', uuid = 'u1', cwd = '/x/one', message = { role = 'user', content = 'Hello' } })
  vim.fn.writefile({ rec }, projects .. '/-x-one/00000001-0000-4000-8000-000000000000.jsonl')
  child.restart({ '-u', 'tests/minimal_init.lua' })
  child.lua([[
    vim.env.TMUX = nil
    _G.notes = {}
    vim.notify = function(msg) table.insert(_G.notes, msg) end
    _G.offered = nil
    vim.ui.select = function(items, opts, cb)
      _G.offered = vim.tbl_map(opts.format_item, items)
      cb(items[#items])
    end
    require('agent-ide').setup(...)
  ]], { {
    projects_dir = projects,
    helper = { enabled = false },
    live = { interval_ms = 50, cmd = { 'echo', '[]' } },
    icons_style = 'plain',
    drawer = { folders = folders },
  } })
  child.lua('require("agent-ide").toggle()')
  child.lua('vim.api.nvim_set_current_win(require("agent-ide.ui.drawer").state().win)')
end

local function wait_for(cond, what)
  if not vim.wait(3000, cond, 20) then error('timed out waiting for ' .. what, 2) end
end

local function drawer_lines()
  return child.lua_get('vim.api.nvim_buf_get_lines(require("agent-ide.ui.drawer").state().buf, 0, -1, false)')
end

T['A: the listed folders offered, the picked one gets a project and a new session'] = function()
  vim.fn.mkdir(tmp .. '/fresh/.git', 'p')
  vim.fn.mkdir(tmp .. '/fresh/app', 'p')
  start({ 'printf', '%s\\n', '/gone/folder', 'relative/skipped', tmp .. '/fresh/app' })
  wait_for(function() return vim.tbl_contains(drawer_lines(), '> one') or #drawer_lines() > 1 end, 'scan')
  child.type_keys('A')
  wait_for(function() return child.lua_get('require("agent-ide.ui.chat").current() ~= nil') end, 'chat')
  eq(child.lua_get('_G.offered'), { '/gone/folder', tmp .. '/fresh/app' })
  eq(child.lua_get('require("agent-ide.ui.chat").current().cwd'), tmp .. '/fresh/app')
  local found = false
  for _, l in ipairs(drawer_lines()) do
    if l:find('fresh', 1, true) then found = true end
  end
  eq(found, true)
  -- K on that project's row names its folder
  child.lua([[
    local st = require('agent-ide.ui.drawer').state()
    vim.api.nvim_set_current_win(st.win)
    for i, n in ipairs(st.nodes) do
      if n.type == 'project' and n.project.name == 'fresh' then vim.api.nvim_win_set_cursor(st.win, { i, 0 }) end
    end
  ]])
  child.type_keys('K')
  local float = [[(function()
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)
      if vim.api.nvim_win_get_config(w).relative ~= '' and lines[1]:find('git root', 1, true) then return lines end
    end
    return vim.NIL
  end)()]]
  eq(child.lua_get(float), { 'fresh  ' .. tmp .. '/fresh  git root' })
  -- the cursor moves: it closes
  child.type_keys('G')
  wait_for(function() return child.lua_get(float) == vim.NIL end, 'float closed')
end

T['A without a folder command: a typed path'] = function()
  vim.fn.mkdir(tmp .. '/typed', 'p')
  start(false)
  child.lua('local d = ...; vim.ui.input = function(opts, cb) _G.input_opts = opts; cb(d) end', { tmp .. '/typed' })
  child.type_keys('A')
  wait_for(function() return child.lua_get('require("agent-ide.ui.chat").current() ~= nil') end, 'chat')
  eq(child.lua_get('_G.input_opts.completion'), 'dir')
  eq(child.lua_get('require("agent-ide.ui.chat").current().cwd'), tmp .. '/typed')
end

return T
