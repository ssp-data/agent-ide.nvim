-- Permission mode, model, and (for ACP agents like Antigravity) thinking level of a chat's
-- session: `<S-Tab>` mode cycle, `<leader>am` plan toggle, `<leader>M` / `<leader>aM` model
-- (and two-step thinking level) picker, and how they read in the winbar.
local config = require('agent-ide.config')

local M = {}

local DEFAULT_MODES = { 'manual', 'acceptEdits', 'auto' }
local DEFAULT_MODELS = { 'fable', 'opus', 'sonnet', 'haiku' }

local function claude_cfg()
  local c = config.get().claude
  return type(c) == 'table' and c or {}
end

local function is_claude(s) return not s or not s.agent or s.agent == 'claude' end
local function label_of(s) return s and s.adapter and s.adapter.label or 'Claude' end
local function notify(msg, level) vim.notify('Agent-IDE: ' .. msg, level or vim.log.levels.INFO) end

local function acp_cache(s)
  return s and s.agent and require('agent-ide.agents.acp.cache').get(s.agent) or nil
end

---Cycleable modes of `s` (plugin names; `plan` is left out of `<S-Tab>` when `<leader>am` toggles it).
---@param s table|nil
---@return string[]
local function modes_of(s)
  if is_claude(s) then
    local m = claude_cfg().modes
    return type(m) == 'table' and #m > 0 and m or DEFAULT_MODES
  end
  local plugin_mode = s.adapter and s.adapter.plugin_mode or function(x) return x end
  local cfg_modes = s.adapter and s.adapter.cfg and s.adapter.cfg.modes
  if type(cfg_modes) == 'table' and #cfg_modes > 0 then
    local out = {}
    for _, m in ipairs(cfg_modes) do out[#out + 1] = plugin_mode(m) end
    return out
  end
  local src = s.modes or (acp_cache(s) and acp_cache(s).modes)
  if type(src) == 'table' and #src > 0 then
    local out, has_plan = {}, false
    for _, m in ipairs(src) do
      if m.id == 'plan' then has_plan = true else out[#out + 1] = plugin_mode(m.id) end
    end
    if #out > 0 then return out end
    if has_plan then return { 'plan' } end
  end
  return {}
end

local function default_mode_of(s, list)
  if is_claude(s) then return claude_cfg().default_mode or list[1] end
  local plugin_mode = s.adapter and s.adapter.plugin_mode or function(x) return x end
  local dm = s.adapter and s.adapter.cfg and s.adapter.cfg.default_mode
  return (dm and plugin_mode(dm)) or list[1]
end

local function wire_mode(s, mode)
  if is_claude(s) then return mode == 'manual' and 'default' or mode end
  if s.adapter and s.adapter.wire_mode then return s.adapter.wire_mode(mode) end
  return mode
end

---Mode after `current` in the session's mode cycle.
---@param current string|nil
---@param s? table Session
---@return string|nil
function M.next_mode(current, s)
  local list = modes_of(s)
  if #list == 0 then return nil end
  current = current or default_mode_of(s, list)
  for i, m in ipairs(list) do
    if m == current then return list[i % #list + 1] end
  end
  return list[1]
end

---The name Claude knows a plugin mode by (`manual` is Claude's `default`).
---@param mode string
---@return string
function M.claude_name(mode) return mode == 'manual' and 'default' or mode end

---Request the next mode for session `s` (sent at the next start when no process runs).
---@param s table Session
function M.cycle(s)
  local list = modes_of(s)
  if #list == 0 then
    return notify(('%s does not offer permission modes through ACP'):format(label_of(s)))
  end
  local mode = M.next_mode(s.mode_requested or s.mode, s)
  if not mode then return end
  s.mode_tried = { [mode] = true }
  s:set_mode(wire_mode(s, mode))
end

local function has_plan_mode(s)
  if is_claude(s) then return true end
  if s.capabilities and s.capabilities.plan then return true end
  local src = s.modes or (acp_cache(s) and acp_cache(s).modes)
  for _, m in ipairs(src or {}) do
    if m.id == 'plan' then return true end
  end
  return s.adapter and s.adapter.name == 'agy'
end

---Plan mode on for session `s`, or off again back to the mode before it.
---@param s table Session
function M.toggle_plan(s)
  if not has_plan_mode(s) then
    return notify(('%s does not offer plan mode through ACP'):format(label_of(s)))
  end
  s.mode_tried = nil
  local current = s.mode_requested or s.mode
  if current ~= 'plan' then
    s.mode_before_plan = current
    s:set_mode('plan')
    return
  end
  local list = modes_of(s)
  local back = s.mode_before_plan
  if not back or back == 'plan' then back = default_mode_of(s, list) or 'manual' end
  s.mode_before_plan = nil
  s:set_mode(wire_mode(s, back))
end

local function skip_to(s, refused)
  local list = modes_of(s)
  local mode = refused
  for _ = 1, #list do
    mode = M.next_mode(mode, s)
    if not mode or mode == s.mode then return nil end
    if not s.mode_tried[mode] then return mode end
  end
end

-- Model & Thinking Level Picker -------------------------------------------------------------

M._wait_ms = 1500
M._acp_wait_ms = 10000
M._recheck_ms = 60 * 60 * 1000 -- the picker asks Claude for new models at most this often
local checked_at -- vim.uv.now() of the last background check, nil before the first

local function claude_models() return require('agent-ide.claude.models') end
-- The list for `s`: its own process's while that runs; without a process the latest list when
-- that is newer (the next process is a new Claude Code).
local function known_claude(s)
  local list, info = claude_models().latest()
  if not (s and s.models) then return list end
  if list and s.models_at and info.at > s.models_at and not s:_alive() then return list end
  return s.models
end
local function one_line(t) return (tostring(t or ''):gsub('%s*\n%s*', ' ')) end

---What the picker offers `s`.
---@param s table|nil Session
---@return table[] items, table[]|nil list
function M.items(s)
  if not is_claude(s) then
    local list = (s and s.models) or (acp_cache(s) and acp_cache(s).models) or {}
    return list, list
  end
  local list = known_claude(s)
  local cfg = claude_cfg().models
  local out = {}
  if type(cfg) == 'table' and #cfg > 0 then
    for _, v in ipairs(cfg) do
      if type(v) == 'string' and v ~= '' then
        local e = claude_models().match(list, v)
        if e and e.value == 'default' and v ~= 'default' then e = claude_models().same_as(list, e) or e end
        out[#out + 1] = e and vim.tbl_extend('force', e, { value = v }) or { value = v }
      end
    end
    if #out > 0 then return out, list end
  end
  if list then return list, list end
  for i, v in ipairs(DEFAULT_MODELS) do out[i] = { value = v } end
  return out, nil
end

function M.row_text(item, list)
  if not item.name then return item.value end
  local t = one_line(item.name)
  if item.value == 'default' then
    local same = list and claude_models().same_as(list, item)
    local what = same and same.name or item.resolved
    return what and (t .. ' — ' .. one_line(what)) or t
  end
  if item.description then t = t .. ' — ' .. one_line(item.description) end
  if item.resolved then t = t .. ' (' .. item.resolved .. ')' end
  return t
end

function M.start_model(s) return require('agent-ide.prefs').start_model(s) end

local function current_item(s, items)
  local chosen = M.start_model(s)
  if not is_claude(s) then
    local want = s.model or chosen
    for _, it in ipairs(items) do
      if it.value == want then return it end
    end
    return nil
  end
  return claude_models().match(items, s.model or chosen or 'default', s.model_chosen or chosen)
end

function M.rows(s)
  local items, list = M.items(s)
  local cur = current_item(s, items)
  local out = {}
  for i, it in ipairs(items) do out[i] = (it == cur and '● ' or '  ') .. M.row_text(it, list) end
  return out
end

-- Extract `{ value, name }[]` and `currentValue` for `thought_level` from ACP `configOptions`.
local function thought_options_from(config_options)
  for _, o in ipairs(type(config_options) == 'table' and config_options or {}) do
    if type(o) == 'table' and (o.category == 'thought_level' or o.id == 'thought_level')
      and type(o.options) == 'table' and #o.options > 1 then
      local out = {}
      for _, opt in ipairs(o.options) do
        if type(opt) == 'table' and opt.value ~= nil then
          out[#out + 1] = { value = tostring(opt.value), name = tostring(opt.name or opt.value) }
        end
      end
      if #out > 1 then return out, o.currentValue end
    end
  end
end

-- Step 2 of `<leader>M` for ACP agents whose chosen model offers thinking levels.
local function pick_thought_level(s, model_name, levels, cur_level, origin_win, origin_buf, origin_tick, on_pick, model_val)
  if type(levels) ~= 'table' or #levels < 2 then return end
  -- Never interrupt typing: if the user moved windows, entered insert mode, or typed meanwhile, skip step 2
  local m = vim.api.nvim_get_mode()
  if m.mode ~= 'n' or m.blocking then return end
  if origin_win and vim.api.nvim_get_current_win() ~= origin_win then return end
  if origin_buf and vim.api.nvim_buf_is_valid(origin_buf) and vim.b[origin_buf].changedtick ~= origin_tick then return end
  cur_level = cur_level or s.thought_level or require('agent-ide.prefs').get_thought_level(s.agent)
  vim.ui.select(levels, {
    prompt = ('Thinking level (%s)'):format(model_name or model_val),
    format_item = function(it) return (it.value == cur_level and '● ' or '  ') .. one_line(it.name) end,
  }, function(choice)
    if not choice then return end
    if s:set_thought_level(choice.value) then
      if not s:_alive() then require('agent-ide.prefs').set_thought_level(s.agent, choice.value) end
      if on_pick then on_pick(model_val .. ' (' .. choice.value .. ')') end
    end
  end)
end

local function open_picker(s, on_pick)
  local items, list = M.items(s)
  if #items == 0 then
    return notify(('%s models are known after starting the session'):format(label_of(s)))
  end
  local cur = current_item(s, items)
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  vim.ui.select(items, {
    prompt = 'Model',
    format_item = function(it) return (it == cur and '● ' or '  ') .. M.row_text(it, list) end,
  }, function(choice)
    if not choice then return end
    local tick = vim.api.nvim_buf_is_valid(buf) and vim.b[buf].changedtick or nil
    if is_claude(s) then
      if s:set_model(choice.value) and on_pick then on_pick(choice.value) end
      return
    end
    local alive = s:_alive()
    if alive then
      local ok = s:set_model(choice.value, function(err, config_options)
        if err then return end
        local levels, cur_lv = thought_options_from(config_options)
        if levels then
          pick_thought_level(s, choice.name, levels, cur_lv, win, buf, tick, on_pick, choice.value)
        elseif on_pick then
          on_pick(choice.value)
        end
      end)
      if not ok and on_pick then on_pick(choice.value) end
    else
      if not s:set_model(choice.value) then return end
      require('agent-ide.prefs').set_agent_model(s.agent, choice.value)
      local cached = require('agent-ide.agents.acp.cache').thought_levels(s.agent, choice.value)
      if type(cached) == 'table' and #cached > 1 then
        pick_thought_level(s, choice.name, cached, s.thought_level, win, buf, tick, on_pick, choice.value)
      elseif on_pick then
        on_pick(choice.value)
      end
    end
  end)
end

---Pick a model (and thinking level when supported) for session `s`.
---@param s table Session
---@param on_pick? fun(model: string)
function M.pick_model(s, on_pick)
  if not is_claude(s) then
    if s:_alive() and s.capabilities and not s.capabilities.models then
      return notify(('%s does not offer model switching through ACP'):format(label_of(s)))
    end
    local items = M.items(s)
    if #items > 0 then return open_picker(s, on_pick) end
    -- Cache empty on a new/parked ACP session: fetch once in the background without blocking typing
    local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
    local tick, opened = vim.b[buf].changedtick, false
    local function open()
      if opened then return end
      opened = true
      local m = vim.api.nvim_get_mode()
      if m.mode ~= 'n' or m.blocking then return end
      if vim.api.nvim_get_current_win() ~= win or not vim.api.nvim_buf_is_valid(buf) or vim.b[buf].changedtick ~= tick then return end
      open_picker(s, on_pick)
    end
    notify(('loading %s models…'):format(label_of(s)))
    require('agent-ide.agents.acp.models_fetch').fetch(s.agent, function() open() end)
    vim.defer_fn(open, M._acp_wait_ms)
    return
  end
  local fetch = require('agent-ide.claude.models_fetch')
  local cfg = claude_cfg().models
  if known_claude(s) or (type(cfg) == 'table' and #cfg > 0) then
    -- open at once with the known list; look for new models behind it, for the next time
    open_picker(s, on_pick)
    local now = vim.uv.now()
    if claude_models().latest() and not fetch.busy() and (not checked_at or now - checked_at >= M._recheck_ms) then
      checked_at = now
      fetch.fetch()
    end
    return
  end
  local buf, win = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
  local tick, opened = vim.b[buf].changedtick, false
  local function open()
    if opened then return end
    opened = true
    if vim.api.nvim_get_current_win() ~= win or not vim.api.nvim_buf_is_valid(buf) or vim.b[buf].changedtick ~= tick then return end
    open_picker(s, on_pick)
  end
  fetch.fetch(function() open() end)
  vim.defer_fn(open, M._wait_ms)
end

function M._reset() checked_at = nil end

function M.control_error(s)
  local e = s.control_error
  if not e then return end
  local next_mode = e.what == 'mode' and s.mode_tried and s.mode_tried[e.value] and skip_to(s, e.value)
  if next_mode then
    s.mode_tried[next_mode] = true
    s:set_mode(wire_mode(s, next_mode))
  else
    s.mode_tried = nil
  end
  if not s.visible then return end
  local msg = ('Agent-IDE: cannot switch %s to %s: %s'):format(e.what, tostring(e.value), tostring(e.error))
  vim.notify(next_mode and msg .. '; trying ' .. next_mode or msg, vim.log.levels.WARN)
end

local function short_model(model)
  if not model then return 'model ?' end
  return (model:gsub('^claude%-', ''):gsub('%-%d%d%d%d%d%d%d%d$', ''))
end

function M.model_name(s, model)
  if not is_claude(s) then
    local items = M.items(s)
    for _, it in ipairs(items) do
      if it.value == model and it.name then return it.name:lower() end
    end
    return nil
  end
  return claude_models().label(known_claude(s), model, s.model_chosen)
end

---Winbar parts for the model (with thinking level when present) and mode of `s`.
---@param s table Session
---@return string model, string mode
function M.labels(s)
  local shown = s.model or M.start_model(s) or 'default'
  local model = M.model_name(s, shown) or short_model(shown)
  if s.model_requested and s.model_requested ~= shown then
    model = model .. '→' .. (M.model_name(s, s.model_requested) or s.model_requested)
  end
  local tl = s.thought_level_requested or s.thought_level
  if not tl and not is_claude(s) and not s:_alive() then
    local cached_tl = require('agent-ide.agents.acp.cache').thought_levels(s.agent, shown)
    if cached_tl ~= false then tl = require('agent-ide.prefs').get_thought_level(s.agent) end
  end
  if not is_claude(s) and tl and tl ~= '' then
    if s.thought_level_requested and s.thought_level and s.thought_level_requested ~= s.thought_level then
      model = model .. ' (' .. s.thought_level .. '→' .. s.thought_level_requested .. ')'
    else
      model = model .. ' (' .. tl .. ')'
    end
  end
  local mode = 'mode:' .. (s.mode or '?')
  if s.mode_requested and s.mode_requested ~= s.mode then mode = mode .. '→' .. s.mode_requested end
  return model, mode
end

return M
