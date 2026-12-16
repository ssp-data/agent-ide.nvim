-- Agent command lists for the `/` menu of a session that has not had a turn yet: the last list
-- seen for the same (agent, project), else the most recent one of any project for that agent.
-- Kept across restarts in stdpath('state')/agent-ide/commands.json:
-- { "version": 1, "projects": { "<key>": { "at": <epoch>, "commands": [ ... ] } } }.
-- Claude keeps bare `<project hash>` keys for backward compatibility; other agents use
-- `<agent>:<project hash>`. Read once at setup (asynchronously); never reads on a keystroke.
local jsonfile = require('agent-ide.util.jsonfile')

local M = {}

M.MAX_PROJECTS = 50

local projects = {} -- key -> { at, commands }
local stamp -- of the file as last read or written; nil until read
local keys = {} -- cwd -> project hash
local newest = {} -- agent -> key of the most recent entry (false: none)

local function file() return vim.fn.stdpath('state') .. '/agent-ide/commands.json' end

local function take(data)
  local out = {}
  local list = type(data) == 'table' and data.projects
  if type(list) ~= 'table' then return out end
  for k, e in pairs(list) do
    if type(k) == 'string' and type(e) == 'table' and type(e.commands) == 'table' and tonumber(e.at) then
      local cmds = vim.tbl_filter(function(c) return type(c) == 'string' end, e.commands)
      out[k] = { at = tonumber(e.at), commands = cmds }
    end
  end
  return out
end

---Project hash of folder `cwd`: a hash of its git root, else of the folder (cached per folder).
---@param cwd string
---@return string
function M.key_of(cwd)
  local k = keys[cwd]
  if k then return k end
  local root = cwd:sub(1, 1) == '/' and require('agent-ide.project').git_root(cwd, vim.uv.os_homedir() or '') or nil
  k = vim.fn.sha256(root or cwd):sub(1, 16)
  keys[cwd] = k
  return k
end

local function store_key(cwd, agent)
  local base = M.key_of(cwd)
  if not agent or agent == 'claude' then return base end
  return agent .. ':' .. base
end

local function key_agent(k)
  local a = k:match('^([^:]+):')
  return a or 'claude'
end

---Read the file, asynchronously (setup). Lists recorded meanwhile win over the file's.
---@param cb? fun()
function M.load(cb)
  jsonfile.read_async(file(), function(data, st)
    local mine = projects
    projects = take(data)
    for k, e in pairs(mine) do
      if not projects[k] or projects[k].at <= e.at then projects[k] = e end
    end
    stamp, newest = st, {}
    if cb then cb() end
  end)
end

local function cap(list)
  local all = {}
  for k, e in pairs(list) do all[#all + 1] = { k = k, at = e.at } end
  if #all <= M.MAX_PROJECTS then return end
  table.sort(all, function(a, b)
    if a.at ~= b.at then return a.at > b.at end
    return a.k < b.k
  end)
  for i = M.MAX_PROJECTS + 1, #all do list[all[i].k] = nil end
end

local function write(key, entry)
  if stamp == nil or jsonfile.stamp(file()) ~= stamp then
    local fresh = take((jsonfile.read(file())))
    for k, e in pairs(projects) do
      if not fresh[k] or fresh[k].at < e.at then fresh[k] = e end
    end
    projects = fresh
  end
  projects[key] = entry
  cap(projects)
  newest = {}
  local new, err = jsonfile.write(file(), { version = 1, projects = next(projects) and projects or vim.empty_dict() })
  if not new then
    return vim.notify('Agent-IDE: cannot save the command list: ' .. tostring(err), vim.log.levels.WARN)
  end
  stamp = new
end

---Agent reported `list` for a session in `cwd`. Written (soon) only when the list changed.
---@param cwd string
---@param list string[]
---@param agent? string defaults to 'claude'
function M.record(cwd, list, agent)
  if type(list) ~= 'table' or #list == 0 then return end
  local key = store_key(cwd, agent)
  local old = projects[key]
  local entry = { at = os.time(), commands = vim.deepcopy(list) }
  if old and vim.deep_equal(old.commands, entry.commands) then
    old.at = entry.at
    newest[agent or 'claude'] = nil
    return
  end
  projects[key] = entry
  newest[agent or 'claude'] = nil
  vim.schedule(function() write(key, entry) end)
end

---The list to offer a session in `cwd` for `agent` that has none of its own: its project's, else
---the most recently seen of any project for that agent; nil when none is known.
---@param cwd string|nil
---@param agent? string defaults to 'claude'
---@return string[]|nil
function M.fallback(cwd, agent)
  agent = agent or 'claude'
  local e = cwd and projects[store_key(cwd, agent)]
  if e then return e.commands end
  if newest[agent] == nil then
    local best
    for k, x in pairs(projects) do
      if key_agent(k) == agent then
        if not best or x.at > projects[best].at or (x.at == projects[best].at and k < best) then best = k end
      end
    end
    newest[agent] = best or false
  end
  local best = newest[agent]
  return best and projects[best].commands or nil
end

---Test only: forget everything read or recorded (the file stays).
function M._reset() projects, stamp, keys, newest = {}, nil, {}, {} end

return M
