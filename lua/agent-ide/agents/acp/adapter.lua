-- The ACP adapter: one per configured agent (`config.agents.<name> = { kind = 'acp', cmd, ... }`).
-- Starts the agent (directly or under a keeper), runs the handshake (`initialize`, then
-- `session/resume`, `session/load`, or `session/new`), translates updates into shared Actions
-- (agents/acp/translate.lua), handles permissions, `ask_question`, `fs/*`, and two-step
-- `model` + `thought_level` config options.
local client_mod = require('agent-ide.agents.acp.client')
local cache = require('agent-ide.agents.acp.cache')
local fs = require('agent-ide.agents.acp.fs')
local translate = require('agent-ide.agents.acp.translate')

local M = {}

M.PROTOCOL_VERSION = 1
M.HANDSHAKE_MS = 60000
M.CLIENT_INFO = { name = 'agent-ide.nvim', version = '0' }
M.STALL_MS = 30000

local function list(v) return type(v) == 'table' and vim.islist(v) and v or {} end
local function str(v) return type(v) == 'string' and v or nil end

local function live_meta(label, text)
  return { type = 'event', event = { kind = 'meta', label = label, text = text, live_only = true } }
end

local function option_list(options, id_key, name_key)
  local out = {}
  for _, o in ipairs(list(options)) do
    if type(o) == 'table' and o[id_key] ~= nil then
      out[#out + 1] = { id = tostring(o[id_key]), name = str(o[name_key]) or tostring(o[id_key]), description = str(o.description) }
    end
  end
  return out
end

---Extract `{ models, modes, thought_levels, model, mode, thought_level, config_ids }` from
---an ACP `session/new` / `session/load` / `session/resume` / `set_config_option` payload.
---@param r table
---@param plugin_mode fun(m: string): string
function M._parse_settings(r, plugin_mode)
  local res = { config_ids = {} }
  if type(r.modes) == 'table' then
    res.mode = str(r.modes.currentModeId)
    res.modes = option_list(r.modes.availableModes, 'id', 'name')
  end
  if type(r.models) == 'table' then
    res.model = str(r.models.currentModelId)
    res.models = vim.tbl_map(function(m) return { value = m.id, name = m.name, description = m.description } end,
      option_list(r.models.availableModels, 'modelId', 'name'))
  end
  local saw_thought = false
  local opts = list(r.configOptions)
  if #opts > 0 then res.config_options = opts end
  for _, o in ipairs(opts) do
    if type(o) == 'table' and (o.category == 'mode' or o.id == 'mode') then
      res.config_ids.mode = o.id
      res.mode = str(o.currentValue)
      res.modes = option_list(o.options, 'value', 'name')
    elseif type(o) == 'table' and (o.category == 'model' or o.id == 'model') then
      res.config_ids.model = o.id
      res.model = str(o.currentValue)
      res.models = vim.tbl_map(function(m) return { value = m.id, name = m.name, description = m.description } end,
        option_list(o.options, 'value', 'name'))
    elseif type(o) == 'table' and (o.category == 'thought_level' or o.id == 'thought_level') then
      saw_thought = true
      res.config_ids.thought_level = o.id
      res.thought_level = str(o.currentValue)
      res.thought_levels = vim.tbl_map(function(m) return { value = m.id, name = m.name, description = m.description } end,
        option_list(o.options, 'value', 'name'))
    end
  end
  if #opts > 0 and not saw_thought then res.thought_levels = false end
  if res.mode then res.mode = plugin_mode(res.mode) end
  return res
end

local Handle = {}
Handle.__index = Handle

function Handle:alive() return self.client ~= nil and self.client:alive() end
function Handle:stop(cb, now) return self.client:stop(cb, now) end
function Handle:detach(items) return self.client:detach(items) end

-- Turns -------------------------------------------------------------------------------------

function M.context_text(events, current)
  local n = #events
  for i = n, 1, -1 do
    if events[i].kind == 'prompt' then
      if events[i].text == current then n = i - 1 end
      break
    end
  end
  local parts = {}
  for i = 1, n do
    local ev = events[i]
    if ev.kind == 'prompt' then parts[#parts + 1] = 'User: ' .. tostring(ev.text)
    elseif ev.kind == 'text' and ev.text ~= '' then parts[#parts + 1] = 'Assistant: ' .. tostring(ev.text)
    elseif ev.kind == 'tool_call' then parts[#parts + 1] = '[tool: ' .. tostring(ev.name) .. ']' end
  end
  if #parts == 0 then return nil end
  return 'Earlier conversation, for context (this agent session is new):\n\n' .. table.concat(parts, '\n\n') .. '\n\n---\n\n'
end

function Handle:_watch(stop)
  if self.stall then self.stall:stop() end
  if stop or self.stalled then return end
  self.stall = self.stall or vim.uv.new_timer()
  self.stall:start(M.STALL_MS, 0, vim.schedule_wrap(function()
    if not self.turn or self.stalled or not self:alive() then return end
    self.stalled = true
    local label = ('no answer from %s for %d s; it is still waiting (interrupt to stop)'):format(self.label, math.floor(M.STALL_MS / 1000))
    local notes = vim.trim(self.client.stderr_tail and self.client.stderr_tail() or '')
    self.sink.action(live_meta(label, notes ~= '' and ("the agent's own messages:\n" .. notes) or 'the agent wrote no message'))
  end))
end

function Handle:_prompt(text)
  if self.in_flight_prompts == 0 then self.turn_mode = self.s.mode end
  self.turn, self.stalled = true, false
  self.in_flight_prompts = self.in_flight_prompts + 1
  self:_watch()
  local wire = text
  if self.preamble then
    local ctx = M.context_text(self.s.events, text)
    self.preamble = false
    if ctx then wire = ctx .. text end
  end
  return self.client:request('session/prompt', { sessionId = self.sid, prompt = { { type = 'text', text = wire } } },
    function(err, result)
      self.in_flight_prompts = math.max(0, self.in_flight_prompts - 1)
      if self.in_flight_prompts > 0 then return end -- earlier prompt of an `ask_question` pair resolved first
      self.turn, self.turn_mode = false, nil
      self:_watch(true)
      if err and err.code == 'exit' then return end
      self:_actions(self.translator:result(err, result))
    end, false)
end

function Handle:prompt(text)
  if not self:alive() then return false end
  if not self.ready then
    self.waiting[#self.waiting + 1] = text
    return true
  end
  return self:_prompt(text)
end

function Handle:interrupt()
  if not self:alive() or not self.ready then return false end
  for id, respond in pairs(self.asks) do
    respond({ outcome = { outcome = 'cancelled' } })
    self.asks[id] = nil
    self.ask_tcs[id] = nil
  end
  return self.client:notify('session/cancel', { sessionId = self.sid })
end

function Handle:answer(p, allow, opts)
  opts = opts or {}
  -- Antigravity `ask_question`: answered by sending a follow-up `session/prompt`
  if p.kind == 'ask_question' then
    local text = str(opts.text)
    if not text or text == '' then
      if not allow then
        return self:interrupt()
      end
      return false
    end
    return self:_prompt(text)
  end
  local respond = self.asks[p.request_id]
  if not respond then return false end
  self.asks[p.request_id] = nil
  self.ask_tcs[p.request_id] = nil
  local option = opts.option_id or translate.pick_option(p.options, allow)
  if option == nil then
    respond({ outcome = { outcome = 'cancelled' } })
  else
    respond({ outcome = { outcome = 'selected', optionId = option } })
  end
  return true
end

-- Settings ----------------------------------------------------------------------------------

function Handle:_refuse(what, field, value, err)
  local s = self.s
  local msg = tostring(type(err) == 'table' and (err.message or err.code) or err)
  if type(err) == 'table' and type(err.data) == 'table' and str(err.data.details) then msg = msg .. ': ' .. err.data.details end
  self.sink.action(live_meta('error', 'set_' .. what .. ': ' .. msg))
  if s[field] == value then
    s[field] = nil
    s:_emit('meta')
  end
  s.control_error = { what = what, value = value, error = msg }
  s:_emit('control_error')
end

function Handle:_apply_settings(r, plugin_mode)
  local s = self.s
  local parsed = M._parse_settings(r, plugin_mode)
  for k, v in pairs(parsed.config_ids) do self.config_ids[k] = v end
  if parsed.modes then
    s.modes = parsed.modes
    s.capabilities.modes = true
    local has_plan = false
    for _, m in ipairs(parsed.modes) do
      if m.id == 'plan' then has_plan = true; break end
    end
    s.capabilities.plan = has_plan
  end
  if parsed.models then
    s.models = parsed.models
    s.capabilities.models = true
  end
  if parsed.config_options then s.config_options = parsed.config_options end
  if parsed.thought_levels ~= nil then
    if parsed.thought_levels == false then
      s.thought_levels = nil
      s.thought_level = nil
      s.capabilities.thought_level = false
      self.config_ids.thought_level = nil
    else
      s.thought_levels = parsed.thought_levels
      s.thought_level = parsed.thought_level
      s.capabilities.thought_level = #parsed.thought_levels > 1
    end
  end
  cache.record(s.agent, {
    models = parsed.models, modes = parsed.modes,
    model = parsed.model or s.model, thought_levels = parsed.thought_levels,
  })
  return parsed
end

-- Commands that still ask for confirmation even in `auto` mode.
local RISKY_CMD = {
  '%f[%a]sudo%f[%A]',
  '%f[%a]rm%s+%-[%a]*[rf]',
  '%f[%a]git%s+push%f[%A]',
  '%f[%a]git%s+reset%s+%-%-hard%f[%A]',
  '%f[%a]git%s+clean%s+%-[%a]*f',
  '%f[%a]mkfs%f[%A]',
  '%f[%a]dd%s+if=',
  '%f[%a]chmod%s+%-R%f[%A]',
  '%f[%a]chown%s+%-R%f[%A]',
}

local SAFE_DEV = { null = true, zero = true, stdout = true, stderr = true, stdin = true, tty = true }
local SAFE_KINDS = { edit = true, read = true, search = true, think = true, fetch = true }
local NAME_KIND = {
  edit_file = 'edit', write_file = 'edit', multi_edit = 'edit', write_to_file = 'edit',
  replace_file_content = 'edit', multi_replace_file_content = 'edit',
  read_file = 'read', view_file = 'read', list_dir = 'read',
  find_by_name = 'search', grep_search = 'search', search_web = 'search',
  run_command = 'execute',
}

local function risky_command(tc)
  local raw = type(tc.rawInput) == 'table' and tc.rawInput or (type(tc.args) == 'table' and tc.args or {})
  local cmd = str(raw.CommandLine) or str(raw.command) or str(tc.title) or ''
  for _, pat in ipairs(RISKY_CMD) do
    if cmd:find(pat) then return true end
  end
  for dev in cmd:gmatch('>%s*/dev/([%w_%-%./]+)') do
    if not SAFE_DEV[dev] and not dev:find('^fd/') then return true end
  end
  return false
end

local function tool_kind(tc)
  local kind = str(tc.kind)
  if kind and kind ~= '' and kind ~= 'other' then return kind end
  local name = str(tc.name)
  if name then
    name = name:gsub('^.*:', '')
    if NAME_KIND[name] then return NAME_KIND[name] end
  end
  return kind
end

-- Auto-approve permission asks that match the session's active `accept-edits` or `auto` mode:
-- ACP agents like `agy` snapshot mode at turn start (so mid-turn switches still prompt) and also
-- prompt whenever a command retries outside the sandbox (`BypassSandbox`), even for safe commands.
function Handle:_auto_approve(tc)
  local cur = self.s.mode
  if cur ~= 'accept-edits' and cur ~= 'auto' then return false end
  tc = type(tc) == 'table' and tc or {}
  local kind = tool_kind(tc)
  if cur == 'accept-edits' then
    return kind == 'edit' or kind == 'read' or kind == 'search'
  end
  if SAFE_KINDS[kind] then return true end
  if kind == 'execute' then return not risky_command(tc) end
  return false
end

function Handle:_auto_approve_pending()
  local s = self.s
  if #s.pending_permissions == 0 then return end
  local ids = {}
  for _, p in ipairs(s.pending_permissions) do
    if self.asks[p.request_id] and self:_auto_approve(self.ask_tcs[p.request_id]) then
      ids[#ids + 1] = p.request_id
    end
  end
  for _, id in ipairs(ids) do s:answer(id, true) end
end

function Handle:set_mode(mode, cb)
  if not self:alive() then return false end
  if not self.ready then
    self.deferred[#self.deferred + 1] = { op = 'set_mode', value = mode, extra = cb }
    return true
  end
  local wire = self.wire_mode(mode)
  local function done(err, r)
    if err then
      self:_refuse('mode', 'mode_requested', self.plugin_mode(wire), err)
      if cb then cb(err) end
      return
    end
    if type(r) == 'table' and r.configOptions then self:_apply_settings(r, self.plugin_mode) end
    self.sink.action({ type = 'status', mode = wire })
    self:_auto_approve_pending()
    if cb then cb(nil) end
  end
  if self.config_ids.mode then
    return self.client:request('session/set_config_option', { sessionId = self.sid, configId = self.config_ids.mode, value = wire }, done)
  end
  return self.client:request('session/set_mode', { sessionId = self.sid, modeId = wire }, done)
end

function Handle:set_model(model, cb)
  if not self:alive() then return false end
  if not self.ready then
    self.deferred[#self.deferred + 1] = { op = 'set_model', value = model, extra = cb }
    return true
  end
  local s = self.s
  local function done(err, r)
    if err then
      self:_refuse('model', 'model_requested', model, err)
      if cb then cb(err, nil) end
      return
    end
    local parsed = type(r) == 'table' and self:_apply_settings(r, self.plugin_mode) or nil
    s.model, s.model_chosen = model, model
    require('agent-ide.prefs').set_agent_model(s.agent, model)
    if s.model_requested == model then s.model_requested = nil end
    s:_emit('meta')
    if cb then cb(nil, parsed and parsed.config_options or s.config_options) end
  end
  if self.config_ids.model then
    return self.client:request('session/set_config_option', { sessionId = self.sid, configId = self.config_ids.model, value = model }, done)
  end
  return self.client:request('session/set_model', { sessionId = self.sid, modelId = model }, done)
end

function Handle:set_thought_level(level, cb)
  if not self:alive() then return false end
  if not self.ready then
    self.deferred[#self.deferred + 1] = { op = 'set_thought_level', value = level, extra = cb }
    return true
  end
  local cid = self.config_ids.thought_level or 'thought_level'
  local s = self.s
  return self.client:request('session/set_config_option', { sessionId = self.sid, configId = cid, value = level }, function(err, r)
    if err then
      self:_refuse('thought_level', 'thought_level_requested', level, err)
      if cb then cb(err, nil) end
      return
    end
    if type(r) == 'table' then self:_apply_settings(r, self.plugin_mode) end
    s.thought_level = level
    require('agent-ide.prefs').set_thought_level(s.agent, level)
    if s.thought_level_requested == level then s.thought_level_requested = nil end
    s:_emit('meta')
    if cb then cb(nil, s.config_options) end
  end)
end

function Handle:send_setting(req)
  if self[req.op] then return self[req.op](self, req.value, req.extra) end
  return false
end

-- Handshake ---------------------------------------------------------------------------------

function Handle:_actions(actions)
  for _, a in ipairs(actions) do self.sink.action(a) end
end

function Handle:_fail(what, err)
  local msg = tostring(type(err) == 'table' and (err.message or err.code) or err)
  if type(err) == 'table' and type(err.data) == 'table' and str(err.data.details) then msg = msg .. ': ' .. err.data.details end
  local names = {}
  for _, a in ipairs(list(self.auth)) do names[#names + 1] = str(a.name) or str(a.id) end
  if what ~= 'initialize' and #names > 0 then msg = msg .. ' (the agent offers: ' .. table.concat(names, ', ') .. ')' end
  self.sink.action(live_meta('error', ('%s: %s'):format(what, msg)))
  self.client:stop(nil, true)
end

local SETTING_ORDER = { set_model = 1, set_thought_level = 2, set_mode = 3 }

-- Deduplicate repeated pre-start settings (keeping the last value per op) and order them so
-- model switches happen before thought_level and mode, and all finish before the first prompt.
local function order_deferred(list_in)
  local last_idx = {}
  for i, d in ipairs(list_in) do
    if SETTING_ORDER[d.op] then last_idx[d.op] = i end
  end
  local out = {}
  for i, d in ipairs(list_in) do
    if not SETTING_ORDER[d.op] or last_idx[d.op] == i then out[#out + 1] = { d = d, i = i } end
  end
  table.sort(out, function(a, b)
    local oa, ob = SETTING_ORDER[a.d.op] or 9, SETTING_ORDER[b.d.op] or 9
    if oa ~= ob then return oa < ob end
    return a.i < b.i
  end)
  return vim.tbl_map(function(x) return x.d end, out)
end

local function has_thought_level(s, level)
  if not (s.capabilities and s.capabilities.thought_level) or type(s.thought_levels) ~= 'table' then return false end
  for _, o in ipairs(s.thought_levels) do
    if o.value == level then return true end
  end
  return false
end

function Handle:_ready(r, loaded)
  local s = self.s
  r = type(r) == 'table' and r or {}
  if not loaded and str(r.sessionId) then
    s.agent_session_id = r.sessionId
    if s.log then s.log:meta({ agent_session_id = r.sessionId }) end
  end
  self.sid = s.agent_session_id
  if self.on_sid and self.sid then self.on_sid(self.sid) end
  local prev_mode = s.mode
  local parsed = self:_apply_settings(r, self.plugin_mode)
  if self.cfg.compact == false then s.capabilities.compact = false end
  self.sink.action({
    type = 'init', session_id = self.sid, model = parsed.model, mode = parsed.mode,
    thought_level = parsed.thought_level, config_options = parsed.config_options,
    slash_commands = self.commands or {}, version = self.agent_info and str(self.agent_info.version) or nil,
  })
  self.ready = true
  if self.on_ready then self.on_ready(loaded) end
  -- Apply remembered model/thought_level for brand-new sessions, and restore the session's prior
  -- mode on resume (ACP agents like `agy` reset `session/resume` back to `default`).
  local deferred, waiting = self.deferred, self.waiting
  self.deferred, self.waiting = {}, {}
  local has_model_req, has_thought_req, has_mode_req = false, false, false
  for _, d in ipairs(deferred) do
    if d.op == 'set_model' then has_model_req = true
    elseif d.op == 'set_thought_level' then has_thought_req = true
    elseif d.op == 'set_mode' then has_mode_req = true end
  end
  if not has_mode_req and prev_mode and prev_mode ~= parsed.mode and s.capabilities.modes then
    s.mode_requested = prev_mode
    deferred[#deferred + 1] = { op = 'set_mode', value = self.wire_mode(prev_mode) }
  end
  if not loaded then
    if not has_model_req then
      local want_m = require('agent-ide.prefs').start_model(s)
      if want_m and want_m ~= parsed.model and s.capabilities.models then
        table.insert(deferred, 1, { op = 'set_model', value = want_m })
      end
    end
    if not has_thought_req then
      local want_t = require('agent-ide.prefs').get_thought_level(s.agent)
      if want_t and want_t ~= parsed.thought_level then
        deferred[#deferred + 1] = { op = 'set_thought_level', value = want_t, auto = true }
      end
    end
  end
  local queue = order_deferred(deferred)
  local function run_next(i)
    if not self:alive() then return end
    local d = queue[i]
    if not d then
      for _, text in ipairs(waiting) do self:_prompt(text) end
      return
    end
    if d.op == 'set_thought_level' and not has_thought_level(s, d.value) then
      if s.thought_level_requested == d.value then
        s.thought_level_requested = nil
        s:_emit('meta')
      end
      return run_next(i + 1)
    end
    local user_cb = type(d.extra) == 'function' and d.extra or nil
    local sent = self:send_setting({
      op = d.op,
      value = d.value,
      extra = function(err, res)
        if user_cb then pcall(user_cb, err, res) end
        run_next(i + 1)
      end,
    })
    if not sent then run_next(i + 1) end
  end
  run_next(1)
end

function Handle:_fresh_session(why)
  local s = self.s
  s.agent_session_id = nil
  local text = ('New %s session: the agent cannot reload the earlier conversation'):format(self.label)
  if why then text = text .. ' (' .. why .. ')' end
  self.sink.action({ type = 'event', event = { kind = 'meta', label = 'new session', text = text } })
  if self.cfg.replay_context == true then self.preamble = true end
end

function Handle:_open_session(force_load)
  local s = self.s
  local has_sid = s.agent_session_id ~= nil
  local can_load = has_sid and s.capabilities.resume
  if has_sid and not can_load then self:_fresh_session() end
  local method = 'session/new'
  local use_resume = false
  if can_load then
    if not force_load and self.can_resume and not s.external then
      method = 'session/resume'
      use_resume = true
    else
      method = 'session/load'
    end
  end
  local params = { cwd = s.cwd, mcpServers = {} }
  if can_load then params.sessionId = s.agent_session_id end
  -- When loading an already-logged session, skip replaying events (the log has them)
  self.replaying = (method == 'session/load') and not s.external
  self.client:request(method, params, function(err, r)
    self.replaying = false
    if err and use_resume then
      -- Fallback to session/load if session/resume failed
      return self:_open_session(true)
    end
    if err and can_load then
      self:_fresh_session(tostring(err.message or err.code))
      return self:_open_session()
    end
    if err then return self:_fail(method, err) end
    self:_ready(r, can_load)
  end, M.HANDSHAKE_MS)
end

function Handle:_handshake(fs_on)
  self.client:request('initialize', {
    protocolVersion = M.PROTOCOL_VERSION,
    clientCapabilities = { fs = { readTextFile = fs_on, writeTextFile = fs_on }, terminal = false },
    clientInfo = M.CLIENT_INFO,
  }, function(err, result)
    if err then return self:_fail('initialize', err) end
    result = type(result) == 'table' and result or {}
    local caps = type(result.agentCapabilities) == 'table' and result.agentCapabilities or {}
    local sc = type(caps.sessionCapabilities) == 'table' and caps.sessionCapabilities or {}
    self.s.capabilities.resume = caps.loadSession == true or sc.load ~= nil or sc.resume ~= nil
    self.can_resume = sc.resume ~= nil
    self.auth, self.agent_info = result.authMethods, result.agentInfo
    self:_open_session()
  end, M.HANDSHAKE_MS)
end

-- Incoming ----------------------------------------------------------------------------------

function Handle:_update(params)
  local u = type(params) == 'table' and params.update or nil
  if type(u) == 'table' and u.sessionUpdate == 'available_commands_update' then
    local names = {}
    for _, c in ipairs(list(u.availableCommands)) do names[#names + 1] = str(c.name) end
    self.commands = names
  end
  if self.replaying then return end
  self:_actions(self.translator:update(u, self.last_raw or vim.json.encode(params)))
end

function Handle:_permission(params, respond)
  if type(params) ~= 'table' then return respond(nil, { code = -32602, message = 'invalid params' }) end
  if self:_auto_approve(params.toolCall) then
    local opt = translate.pick_option(params.options, true)
    if opt ~= nil then
      return respond({ outcome = { outcome = 'selected', optionId = opt } })
    end
  end
  self.ask_n = self.ask_n + 1
  local a = self.translator:permission('p' .. self.ask_n, params)
  self.asks[a.request_id] = respond
  self.ask_tcs[a.request_id] = params.toolCall
  self.sink.action(a)
end

-- Adapter -----------------------------------------------------------------------------------

local function child_env(extra)
  if type(extra) ~= 'table' or next(extra) == nil then return nil end
  local env = vim.fn.environ()
  for k, v in pairs(extra) do env[k] = v end
  return env
end

---Wire an ACP `Handle` onto an existing JSON-RPC `client` (used by both `start` and keeper `attach`).
function M._wire_client(handle, c, s, sink, fs_scope)
  local function mine() return s.proc == handle end
  handle.client, handle.pid = c, c.pid
  c:on_notification('session/update', function(params) if mine() then handle:_update(params) end end)
  c:on_request('session/request_permission', function(params, respond)
    if mine() then handle:_permission(params, respond) else respond(nil, { code = -32000, message = 'session gone' }) end
  end)
  if fs_scope ~= false then
    c:on_request('fs/read_text_file', fs.read_handler(fs_scope, s.cwd))
    c:on_request('fs/write_text_file', fs.write_handler(fs_scope, s.cwd))
  end
  c:on_unhandled(function(msg)
    if not mine() then return end
    local ok, raw = pcall(vim.json.encode, msg)
    sink.action({ type = 'unknown', label = str(msg.method) or 'response', raw = ok and raw or tostring(msg) })
  end)
end

---The adapter of ACP agent `name` configured as `cfg`.
---@param name string
---@param cfg table
---@return table adapter
function M.new(name, cfg)
  local A = {}
  A.name = name
  A.label = str(cfg.label) or name
  A.cfg = cfg
  local has_native = type(cfg.native_cmd) == 'table' and #cfg.native_cmd > 0
  local has_quota = type(cfg.quota_cmd) == 'table' and #cfg.quota_cmd > 0
  A.capabilities = {
    resume = false, modes = false, plan = false, models = false, thought_level = false,
    commands = false, compact = cfg.compact ~= false, context = false, interrupt = true,
    quota = has_quota, native = has_native, live = false, transcript = false,
    keeper = cfg.keeper ~= false, images = false,
  }
  A.confirm_stop_text = A.label .. ' is still working in this session. Stop it?'

  -- Map `default` <-> `manual` when the agent uses `default` as its manual mode (matches Claude)
  local map_default = cfg.default_mode == 'default' or name == 'agy'
  function A.plugin_mode(m) return (map_default and m == 'default') and 'manual' or m end
  function A.wire_mode(m) return (map_default and m == 'manual') and 'default' or m end

  function A.setting(op, value, extra) return { op = op, value = value, extra = extra } end

  ---Command to continue `s` in native CLI (tmux hand-off), e.g. `agy --resume <sid>`.
  function A.native_cmd(s)
    if not has_native then return nil end
    local sid = s.agent_session_id
    if not sid or sid == '' then return nil, 'send a prompt first so the session has an id to resume' end
    local argv = vim.deepcopy(cfg.native_cmd)
    argv[#argv + 1] = sid
    return argv, false
  end

  ---Start the agent for Session `s` (under a keeper when `config.keeper.enabled`, else direct).
  function A.start(s, sink)
    local fs_scope = cfg.fs == nil and 'cwd' or cfg.fs
    local handle = setmetatable({
      s = s, sink = sink, translator = translate.new(), ready = false, waiting = {},
      deferred = {}, asks = {}, ask_tcs = {}, ask_n = 0, config_ids = {}, label = A.label, cfg = cfg,
      plugin_mode = A.plugin_mode, wire_mode = A.wire_mode, in_flight_prompts = 0,
    }, Handle)
    local function mine() return s.proc == handle end
    if not s.log then
      local l, lerr = require('agent-ide.agents.log').open(s)
      if l then s.log = l else vim.notify('Agent-IDE: ' .. tostring(lerr), vim.log.levels.WARN) end
    end

    local client_opts = {
      cwd = s.cwd,
      env = child_env(cfg.env),
      on_raw = function(dir, line)
        if dir == 'in' then
          handle.last_raw = line
          if handle.turn then handle:_watch() end
        end
        sink.raw(dir, line)
      end,
      on_garbage = function(line) if mine() then sink.garbage(line) end end,
      on_exit = function(code, _, tail)
        if mine() then sink.exit(code, tail) end
      end,
    }

    local keeper_cfg = require('agent-ide.config').get().keeper
    local use_keeper = A.capabilities.keeper and require('agent-ide.keeper').enabled()
      and type(keeper_cfg) == 'table' and keeper_cfg.enabled ~= false
    local c, err
    if use_keeper and type(cfg.cmd) == 'table' and vim.fn.executable(cfg.cmd[1]) == 1 then
      local k = require('agent-ide.keeper')
      local kclient
      kclient, err = k.start({
        session_id = s.id, cwd = s.cwd, path = s.path, argv = cfg.cmd, env = child_env(cfg.env),
        protocol = 'acp', agent = name, agent_session_id = s.agent_session_id,
      }, {
        on_hello = function(h)
          if mine() and h.claude_pid then
            handle.pid = h.claude_pid
            sink.pid(h.claude_pid)
          end
        end,
        on_line = function(dir, line)
          if dir == 'out' and c then c:feed_line(line) end
        end,
        on_exit = function(code, sig, tail)
          require('agent-ide.claude.process').untrack(kclient)
          k.forget(s.id)
          if c then c:mark_exited(code, sig, tail) end
        end,
        on_lost = function()
          require('agent-ide.claude.process').untrack(kclient)
          k.forget(s.id)
          if c then c:mark_exited(nil, nil, 'keeper lost') end
        end,
      })
      if kclient then
        kclient.queue_source = function() return s.queue end
        handle.keeper = true
        handle.on_sid = function(sid) kclient:set_meta({ agent_session_id = sid }) end
        c = client_mod.from_transport(kclient, client_opts)
        require('agent-ide.claude.process').track(kclient)
      end
    end
    if not c then
      c, err = client_mod.start(cfg.cmd, client_opts)
    end
    if not c then return nil, ('cannot start %s: %s'):format(A.label, tostring(err)) end
    M._wire_client(handle, c, s, sink, fs_scope)
    vim.schedule(function() if mine() then handle:_handshake(fs_scope ~= false) end end)
    return handle
  end

  ---Reattach to a running ACP keeper for `s` (Milestone 6).
  function A.attach(s, cb)
    local info = require('agent-ide.keeper').info(s.id)
    if not info or info.protocol ~= 'acp' or s:_alive() or s.parking then return false end
    return require('agent-ide.agents.acp.attach').attach(s, info, A, cb)
  end

  ---History of a past session: local `agents/log.lua`, or one-shot `session/load` for external
  ---sessions discovered via `session/list`.
  function A.history(s, cb)
    local log_mod = require('agent-ide.agents.log')
    local path = s.path or log_mod.path(s.agent, s.id)
    if vim.uv.fs_stat(path) then
      s.external = false
      return log_mod.history(s, cb)
    end
    if s.external and s.agent_session_id then
      return require('agent-ide.agents.acp.discover').load_external(s, A, cb)
    end
    return log_mod.history(s, cb)
  end

  function A.context(s, cb)
    require('agent-ide.agents.log').context(s, cb)
  end

  return A
end

M._Handle = Handle
return M
