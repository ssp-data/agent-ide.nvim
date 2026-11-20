-- The drawer's folder keys: `K` says which folder a row stands for, `A` picks a folder (from
-- zoxide by default) and starts a new session there, so a folder Claude never ran in shows up.
local config = require('agent-ide.config')

local M = {}

local function notify(msg, level) vim.notify('Agent-IDE: ' .. msg, level or vim.log.levels.INFO) end

---The folder rows `K` shows for a drawer row ({ label, path, note? }), nil when it has none.
---@param node table|nil
---@return { [1]: string, [2]: string, [3]: string|nil }[]|nil
function M.describe(node)
  local p = node and node.project
  if not p then return nil end
  local rows
  if p.root then
    rows = { { p.name, p.root, 'git root' } }
  elseif p.key:sub(1, 1) == '/' then
    rows = { { p.name, p.key, 'no git' } }
  else
    rows = { { p.name, '?', 'no session records its folder' } }
  end
  if p.missing then rows[1][3] = (rows[1][3] and rows[1][3] .. ', ' or '') .. 'folder missing' end
  local cwd = node.session and node.session.cwd
  if cwd and cwd ~= (p.root or p.key) then rows[#rows + 1] = { 'session', cwd } end
  if node.root and node.root ~= p.root then rows[#rows + 1] = { 'worktree', node.root } end
  return rows
end

---`K`: the row's folders, one per line with a short label, in a float at the cursor that stays
---until the cursor moves (as a hover does); `K` again goes into it, to yank a path.
---@param node table|nil
function M.show(node)
  local rows = M.describe(node)
  if not rows then return notify('no folder for this row') end
  local width = 0
  for _, r in ipairs(rows) do width = math.max(width, vim.fn.strdisplaywidth(r[1])) end
  local lines, marks = {}, {}
  for i, r in ipairs(rows) do
    local label = r[1] .. string.rep(' ', width - vim.fn.strdisplaywidth(r[1]) + 2)
    lines[i] = label .. r[2] .. (r[3] and ('  ' .. r[3]) or '')
    marks[#marks + 1] = { i - 1, 0, #r[1], 'AgentIdeSection' }
    if r[3] then marks[#marks + 1] = { i - 1, #label + #r[2] + 2, #lines[i], 'AgentIdeAge' } end
  end
  local buf = vim.lsp.util.open_floating_preview(lines, '', { focus_id = 'agent-ide-folder', border = 'rounded',
    close_events = { 'CursorMoved', 'BufLeave', 'WinLeave' } })
  if not buf or not vim.api.nvim_buf_is_valid(buf) then return end
  local ns = vim.api.nvim_create_namespace('agent-ide-folder')
  for _, m in ipairs(marks) do
    vim.api.nvim_buf_set_extmark(buf, ns, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
end

---A project for folder `dir`, keyed as the drawer groups sessions: the git root, else the folder
---(symlinks resolved, as Claude does).
---@param dir string absolute folder
---@return table
function M.project_of(dir)
  dir = vim.fs.normalize(dir):gsub('(.)/$', '%1')
  -- Claude records the resolved folder: a symlinked one (~/.config/x -> dotfiles/x) groups there
  dir = vim.uv.fs_realpath(dir) or dir
  local root = require('agent-ide.project').git_root(dir, vim.uv.os_homedir() or '')
  local key = root or dir
  return { key = key, name = key:match('([^/]*)$'), root = root, is_git = root ~= nil, missing = false,
    activity = os.time(), sessions = {}, cwd = dir }
end

-- Folders typed by hand: an input with folder completion.
local function ask_path(on_pick)
  vim.ui.input({ prompt = 'Folder: ', completion = 'dir', default = vim.fn.getcwd() .. '/' }, function(dir)
    if dir and dir ~= '' then on_pick(vim.fn.fnamemodify(vim.fn.expand(dir), ':p')) end
  end)
end

---Pick a folder: the lines of `drawer.folders` (a command, `zoxide query --list` by default) in
---`vim.ui.select`; without that command (or `false`), or when it lists nothing, a typed path.
---@param on_pick fun(dir: string)
function M.pick(on_pick)
  local cmd = (config.get().drawer or {}).folders
  if cmd == nil then cmd = config.defaults().drawer.folders end
  if not cmd or vim.fn.executable(cmd[1]) ~= 1 then return ask_path(on_pick) end
  local ok = pcall(vim.system, cmd, { text = true }, function(out)
    local dirs = {}
    for line in (out.stdout or ''):gmatch('[^\n]+') do
      if line:sub(1, 1) == '/' then dirs[#dirs + 1] = line end
    end
    vim.schedule(function()
      if out.code ~= 0 or #dirs == 0 then return ask_path(on_pick) end
      local home = vim.env.HOME
      vim.ui.select(dirs, {
        prompt = 'New session in folder',
        format_item = function(d) return home and vim.startswith(d, home .. '/') and ('~' .. d:sub(#home + 1)) or d end,
      }, function(dir)
        if dir then on_pick(dir) end
      end)
    end)
  end)
  if not ok then ask_path(on_pick) end
end

return M
