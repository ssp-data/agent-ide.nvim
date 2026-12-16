-- External ACP session discovery (`session/list`) and first-open history import (`session/load`)
-- for ACP agents that advertise `sessionCapabilities.list` (such as Antigravity `agy acp`).
-- Runs asynchronously in the background so it never blocks the drawer or cold-scan budget.
local client_mod = require('agent-ide.agents.acp.client')
local translate = require('agent-ide.agents.acp.translate')
local log_mod = require('agent-ide.agents.log')
local status = require('agent-ide.status')

local M = {}

M.TTL_MS = 15000
M.TIMEOUT_MS = 15000

local by_agent = {} -- agent -> SessionMeta[]
local fetched_at = {} -- agent -> vim.uv.now()
local inflight = {} -- agent -> boolean
local loading = {} -- session_id -> fun()[] callbacks waiting on external load

local function str(v) return type(v) == 'string' and v ~= '' and v or nil end
local function list(v) return type(v) == 'table' and vim.islist(v) and v or {} end

local function child_env(extra)
  if type(extra) ~= 'table' or next(extra) == nil then return nil end
  local env = vim.fn.environ()
  for k, v in pairs(extra) do env[k] = v end
  return env
end

---Convert a `session/list` entry into a `SessionMeta` for the drawer (nil when its folder is gone).
---@param agent string
---@param raw table { sessionId, cwd, title?, updatedAt? }
---@return table|nil
function M.parse_entry(agent, raw)
  if type(raw) ~= 'table' then return nil end
  local sid = str(raw.sessionId)
  local cwd = str(raw.cwd)
  if not sid or not cwd then return nil end
  -- the agent lists every session it ever had, those of deleted (temp) folders too: the
  -- drawer shows only the ones whose folder still exists
  if vim.fn.isdirectory(cwd) ~= 1 then return nil end
  local ts = status._parse_time(raw.updatedAt) or os.time()
  return {
    id = sid,
    agent = agent,
    agent_session_id = sid,
    cwd = cwd,
    title = str(raw.title) or '(untitled)',
    mtime = ts,
    activity = ts,
    size = 0,
    external = true,
  }
end

---All currently cached external sessions across every discovered ACP agent.
---@return table[]
function M.cached()
  local out = {}
  for _, entries in pairs(by_agent) do
    for _, m in ipairs(entries) do out[#out + 1] = m end
  end
  return out
end

local function list_one(agent, cfg, on_change)
  if inflight[agent] then return end
  if type(cfg.cmd) ~= 'table' or vim.fn.executable(cfg.cmd[1]) ~= 1 then return end
  inflight[agent] = true
  local c = client_mod.start(cfg.cmd, {
    env = child_env(cfg.env),
    timeout_ms = M.TIMEOUT_MS,
    on_exit = function() inflight[agent] = false end,
  })
  if not c then
    inflight[agent] = false
    return
  end
  local function finish(entries)
    inflight[agent] = false
    fetched_at[agent] = vim.uv.now()
    c:stop(nil, false)
    if entries then
      local changed = not vim.deep_equal(by_agent[agent], entries)
      by_agent[agent] = entries
      if changed and on_change then on_change() end
    end
  end
  c:request('initialize', {
    protocolVersion = 1,
    clientCapabilities = { fs = { readTextFile = false, writeTextFile = false }, terminal = false },
    clientInfo = { name = 'agent-ide.nvim', version = '0' },
  }, function(err, res)
    if err or type(res) ~= 'table' then return finish(nil) end
    local caps = type(res.agentCapabilities) == 'table' and res.agentCapabilities or {}
    local sc = type(caps.sessionCapabilities) == 'table' and caps.sessionCapabilities or {}
    if sc.list == nil then return finish({}) end
    c:request('session/list', vim.empty_dict(), function(lerr, lres)
      if lerr or type(lres) ~= 'table' then return finish(nil) end
      local out = {}
      for _, raw in ipairs(list(lres.sessions)) do
        local m = M.parse_entry(agent, raw)
        if m then out[#out + 1] = m end
      end
      finish(out)
    end, M.TIMEOUT_MS)
  end, M.TIMEOUT_MS)
end

---Refresh external sessions for all configured ACP agents with `discover = true`.
---Calls `on_change()` if any agent's list changed.
---@param on_change? fun()
---@param force? boolean ignore TTL
function M.refresh(on_change, force)
  if vim.env.AGENT_IDE_TESTING == '1' and not force then return end
  local agents_cfg = require('agent-ide.config').get().agents
  if type(agents_cfg) ~= 'table' then return end
  local now = vim.uv.now()
  for name, cfg in pairs(agents_cfg) do
    if name ~= 'claude' and type(cfg) == 'table' and cfg.kind == 'acp' and cfg.discover == true then
      local last = fetched_at[name]
      if force or not last or (now - last) >= M.TTL_MS then
        list_one(name, cfg, on_change)
      end
    end
  end
end

---Import an external ACP session's history via one-shot `session/load`, caching the replayed
---events into `agents/log.lua` so subsequent opens are instant from disk and resume via `session/resume`.
---@param s table Session
---@param adapter table ACP adapter
---@param cb fun()
function M.load_external(s, adapter, cb)
  if loading[s.id] then
    loading[s.id][#loading[s.id] + 1] = cb
    return
  end
  loading[s.id] = { cb }
  local function done()
    local cbs = loading[s.id] or {}
    loading[s.id] = nil
    for _, fn in ipairs(cbs) do pcall(fn) end
  end
  local cfg = adapter.cfg or {}
  local c = client_mod.start(cfg.cmd, {
    cwd = s.cwd,
    env = child_env(cfg.env),
    timeout_ms = 60000,
  })
  if not c then return vim.schedule(done) end
  local tr = translate.new({ replay_prompts = true })
  local events, meta = {}, {}
  local function collect(actions)
    for _, a in ipairs(actions) do
      if a.type == 'event' and a.event and not a.event.live_only then
        events[#events + 1] = a.event
      elseif a.type == 'context' then
        meta.context_tokens = a.tokens
        if a.limit then meta.context_limit = a.limit end
      elseif a.type == 'title' and str(a.title) then
        meta.title = a.title
      end
    end
  end
  c:on_notification('session/update', function(params)
    local u = type(params) == 'table' and params.update or nil
    if u then collect(tr:update(u, '')) end
  end)
  c:request('initialize', {
    protocolVersion = 1,
    clientCapabilities = { fs = { readTextFile = false, writeTextFile = false }, terminal = false },
    clientInfo = { name = 'agent-ide.nvim', version = '0' },
  }, function(err)
    if err then c:stop(nil, true); return done() end
    c:request('session/load', { sessionId = s.agent_session_id, cwd = s.cwd, mcpServers = {} }, function(lerr, r)
      collect(tr:flush_all())
      c:stop(nil, false)
      if lerr then return done() end
      if type(r) == 'table' then
        local parsed = require('agent-ide.agents.acp.adapter')._parse_settings(r, adapter.plugin_mode)
        if parsed.model then meta.model = parsed.model; s.transcript_model = parsed.model end
        if parsed.thought_level then meta.thought_level = parsed.thought_level; s.thought_level = parsed.thought_level end
        if parsed.modes then s.modes = parsed.modes; s.capabilities.modes = true end
        if parsed.models then s.models = parsed.models; s.capabilities.models = true end
        if parsed.config_options then s.config_options = parsed.config_options end
        require('agent-ide.agents.acp.cache').record(s.agent, {
          models = parsed.models, modes = parsed.modes,
          model = parsed.model, thought_levels = parsed.thought_levels,
        })
      end
      if meta.title and (not s.title or s.title == '(untitled)') then s.title = meta.title end
      if meta.context_tokens then s.context_tokens = meta.context_tokens end
      if meta.context_limit then s.context_limit = meta.context_limit end
      -- Persist imported history to `agents/log.lua` so future opens skip `session/load`
      local l = s.log or log_mod.open(s)
      if l then
        s.log = l
        if next(meta) then l:meta(meta) end
        for _, ev in ipairs(events) do l:append(ev) end
      end
      local extra = vim.list_slice(s.events, 1)
      s.events = vim.list_extend(events, extra)
      s.turn_start = #s.events + 1
      s.external = false
      s.sent_before = true
      s:_emit('events')
      s:_emit('meta')
      done()
    end, 60000)
  end, 30000)
end

---Test only.
function M._reset() by_agent, fetched_at, inflight, loading = {}, {}, {}, {} end
function M._set_cached(agent, entries) by_agent[agent] = entries end

return M
