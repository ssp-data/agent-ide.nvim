-- Small preferences the plugin remembers across restarts, in stdpath('state')/agent-ide/prefs.json:
-- { "version": 1, "agent": <agent last chosen>, "model": <Claude's model last used>,
--   "models": { "<agent>": "<model>" }, "thought_levels": { "<agent>": "<level>" },
--   "legend": <true|false>, "timeline": <true|false> }.
-- Read once at setup; written atomically (util/jsonfile.lua) when a value changes.
local jsonfile = require('agent-ide.util.jsonfile')

local M = {}

local KEYS = { agent = 'string', model = 'string', legend = 'boolean', timeline = 'boolean' }
local MAPS = { models = true, thought_levels = true }

local values = {} ---@type table<string, any>
local loaded = false

local function file() return vim.fn.stdpath('state') .. '/agent-ide/prefs.json' end

local function take_map(raw)
  if type(raw) ~= 'table' then return nil end
  local out = {}
  for k, v in pairs(raw) do
    if type(k) == 'string' and k ~= '' and type(v) == 'string' and v ~= '' then out[k] = v end
  end
  return next(out) and out or nil
end

local function take(data)
  local out = {}
  if type(data) == 'table' then
    for k, t in pairs(KEYS) do
      if type(data[k]) == t and (t ~= 'string' or data[k] ~= '') then out[k] = data[k] end
    end
    for k in pairs(MAPS) do
      local m = take_map(data[k])
      if m then out[k] = m end
    end
  end
  return out
end

local function save()
  local data = { version = 1 }
  for k, v in pairs(values) do data[k] = v end
  local ok, err = jsonfile.write(file(), data)
  if not ok then vim.notify('Agent-IDE: cannot save prefs.json: ' .. tostring(err), vim.log.levels.WARN) end
end

---Read prefs.json (setup); a missing or corrupt file leaves every value unset.
function M.load()
  values = take((jsonfile.read(file())))
  loaded = true
end

---@param name 'agent'|'model'|'legend'|'timeline'
---@return any
function M.get(name)
  if not loaded then M.load() end
  return values[name]
end

---Remember `value` for `name` (nil forgets it); written only when it changed.
---@param name 'agent'|'model'|'legend'|'timeline'
---@param value any
function M.set(name, value)
  if not loaded then M.load() end
  if value ~= nil and (type(value) ~= KEYS[name] or value == '') then return end
  if values[name] == value then return end
  values[name] = value
  save()
end

---Last model used for `agent` (Claude uses top-level `model`; other agents use `models[agent]`).
---@param agent string|nil
---@return string|nil
function M.get_agent_model(agent)
  if not loaded then M.load() end
  agent = agent or 'claude'
  if agent == 'claude' then return values.model end
  return values.models and values.models[agent] or nil
end

---Remember the last model used for `agent`.
---@param agent string|nil
---@param model string|nil
function M.set_agent_model(agent, model)
  if not loaded then M.load() end
  agent = agent or 'claude'
  if model ~= nil and (type(model) ~= 'string' or model == '') then return end
  if agent == 'claude' then return M.set('model', model) end
  local cur = values.models and values.models[agent]
  if cur == model then return end
  if model then
    values.models = values.models or {}
    values.models[agent] = model
  elseif values.models then
    values.models[agent] = nil
    if next(values.models) == nil then values.models = nil end
  end
  save()
end

---Last thinking level used for `agent`.
---@param agent string|nil
---@return string|nil
function M.get_thought_level(agent)
  if not loaded then M.load() end
  agent = agent or 'claude'
  return values.thought_levels and values.thought_levels[agent] or nil
end

---Remember the last thinking level used for `agent`.
---@param agent string|nil
---@param level string|nil
function M.set_thought_level(agent, level)
  if not loaded then M.load() end
  agent = agent or 'claude'
  if level ~= nil and (type(level) ~= 'string' or level == '') then return end
  local cur = values.thought_levels and values.thought_levels[agent]
  if cur == level then return end
  if level then
    values.thought_levels = values.thought_levels or {}
    values.thought_levels[agent] = level
  elseif values.thought_levels then
    values.thought_levels[agent] = nil
    if next(values.thought_levels) == nil then values.thought_levels = nil end
  end
  save()
end

---The model session `s` starts with, nil for the agent's own default: the one asked for or picked
---for it, else the agent's configured fixed model, else the model of its own last answer (its
---transcript), else, for a session without one, the model last used here for that same agent.
---@param s table Session
---@return string|nil
function M.start_model(s)
  local agent = s.agent or 'claude'
  local fixed
  if agent == 'claude' then
    local cfg = require('agent-ide.config').get().claude
    fixed = type(cfg) == 'table' and type(cfg.model) == 'string' and cfg.model ~= '' and cfg.model or nil
  else
    local all = require('agent-ide.config').get().agents
    local cfg = type(all) == 'table' and all[agent]
    fixed = type(cfg) == 'table' and type(cfg.model) == 'string' and cfg.model ~= '' and cfg.model or nil
  end
  return s.model_requested or s.model_chosen or fixed or s.transcript_model or M.get_agent_model(agent)
end

---Test only: forget the values (the file stays).
function M._reset()
  values, loaded = {}, false
end

M._file = file

return M
