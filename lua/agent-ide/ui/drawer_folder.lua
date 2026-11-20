-- The drawer's folder keys: `K` says which folder a row stands for, `A` picks a folder (from
-- zoxide by default) and starts a new session there, so a folder Claude never ran in shows up.
local config = require('agent-ide.config')

local M = {}

local function notify(msg, level) vim.notify('Agent-IDE: ' .. msg, level or vim.log.levels.INFO) end

---The folder lines `K` shows for a drawer row, nil when the row has no folder.
---@param node table|nil
---@return string[]|nil
function M.describe(node)
  local p = node and node.project
  if not p then return nil end
  local lines = {}
  if p.root then
    lines[1] = 'project ' .. p.name .. ': ' .. p.root .. ' (git root)'
  elseif p.key:sub(1, 1) == '/' then
    lines[1] = 'project ' .. p.name .. ': ' .. p.key .. ' (no git)'
  else
    lines[1] = 'project ' .. p.name .. ': folder unknown (no session records one)'
  end
  if p.missing then lines[1] = lines[1] .. ', folder missing' end
  local cwd = node.session and node.session.cwd
  if cwd and cwd ~= (p.root or p.key) then lines[#lines + 1] = 'session folder: ' .. cwd end
  if node.root and node.root ~= p.root then lines[#lines + 1] = 'work tree: ' .. node.root end
  return lines
end

---`K`: the row's folder in a message (also kept in :messages).
---@param node table|nil
function M.show(node)
  local lines = M.describe(node)
  if not lines then return notify('no folder for this row') end
  notify(table.concat(lines, '\n'))
end

---A project for folder `dir`, keyed as the drawer groups sessions: the git root, else the folder.
---@param dir string absolute folder
---@return table
function M.project_of(dir)
  dir = vim.fs.normalize(dir):gsub('(.)/$', '%1')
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
