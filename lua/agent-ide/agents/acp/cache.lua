-- Cached ACP agent metadata (models, modes, per-model thinking levels) in
-- stdpath('state')/agent-ide/acp_cache.json, so `<leader>M` and `<S-Tab>` work smoothly on
-- parked or new ACP sessions before the process starts.
local jsonfile = require('agent-ide.util.jsonfile')

local M = {}

local cache = {} -- agent -> { models?, modes?, thought_levels_by_model?: { [model]: options[]|false } }
local loaded = false

local function file() return vim.fn.stdpath('state') .. '/agent-ide/acp_cache.json' end

local function ensure()
  if loaded then return end
  loaded = true
  local data = jsonfile.read(file())
  if type(data) == 'table' and type(data.agents) == 'table' then cache = data.agents end
end

local function save()
  jsonfile.write(file(), { version = 1, agents = next(cache) and cache or vim.empty_dict() })
end

---Get cached entry for `agent`.
---@param agent string
---@return table|nil
function M.get(agent)
  ensure()
  return cache[agent]
end

---Record models, modes, and the current model's thought_level options (false when absent).
---@param agent string
---@param info { models?: table[], modes?: table[], model?: string, thought_levels?: table[]|false }
function M.record(agent, info)
  if type(agent) ~= 'string' or agent == '' or type(info) ~= 'table' then return end
  ensure()
  local e = cache[agent] or {}
  local changed = false
  if type(info.models) == 'table' and #info.models > 0 and not vim.deep_equal(e.models, info.models) then
    e.models = vim.deepcopy(info.models)
    changed = true
  end
  if type(info.modes) == 'table' and #info.modes > 0 and not vim.deep_equal(e.modes, info.modes) then
    e.modes = vim.deepcopy(info.modes)
    changed = true
  end
  if type(info.model) == 'string' and info.model ~= '' and info.thought_levels ~= nil then
    e.thought_levels_by_model = e.thought_levels_by_model or {}
    if not vim.deep_equal(e.thought_levels_by_model[info.model], info.thought_levels) then
      e.thought_levels_by_model[info.model] = info.thought_levels and vim.deepcopy(info.thought_levels) or false
      changed = true
    end
  end
  if type(info.thought_levels) == 'table' and #info.thought_levels > 1
    and not vim.deep_equal(e.default_thought_levels, info.thought_levels) then
    e.default_thought_levels = vim.deepcopy(info.thought_levels)
    changed = true
  end
  if changed then
    cache[agent] = e
    vim.schedule(save)
  end
end

---Known thought_level options for `(agent, model)`: list of `{ value, name }`, false if known
---not to support thinking levels, or the agent's last seen options if `model` wasn't visited yet.
---@param agent string
---@param model string|nil
---@return table[]|false|nil
function M.thought_levels(agent, model)
  ensure()
  local e = cache[agent]
  if type(e) ~= 'table' then return nil end
  local map = e.thought_levels_by_model
  if type(map) == 'table' and model and map[model] ~= nil then return map[model] end
  return type(e.default_thought_levels) == 'table' and e.default_thought_levels or nil
end

---Test only: forget in-memory cache.
function M._reset() cache, loaded = {}, false end

return M
