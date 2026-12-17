-- Reattaching an ACP Session to its keeper (lua/agent-ide/keeper): loads the events the log
-- held before the keeper started, then replays every JSON-RPC line sent to and received from
-- the agent since through the ACP translator so the transcript, streaming text, open asks,
-- model, mode, thinking level, commands and state come back as the first Neovim had them.
local client_mod = require('agent-ide.agents.acp.client')
local translate = require('agent-ide.agents.acp.translate')
local log_mod = require('agent-ide.agents.log')
local DECODE_OPTS = require('agent-ide.transcript.parse').DECODE_OPTS

local M = {}

local function notify(msg, level) vim.notify('Agent-IDE: ' .. msg, level or vim.log.levels.INFO) end

local function log_before(path, offset, cb)
  if not path or not offset or offset <= 0 or not vim.uv.fs_stat(path) then
    return vim.schedule(function() cb({}, {}) end)
  end
  vim.uv.fs_open(path, 'r', 438, function(err, fd)
    if err then return vim.schedule(function() cb({}, {}) end) end
    vim.uv.fs_read(fd, offset, 0, function(_, data)
      vim.uv.fs_close(fd, function()
        vim.schedule(function()
          local header, events = log_mod.parse(data or '')
          cb(header, events)
        end)
      end)
    end)
  end)
end

local function prompt_text(params)
  if type(params) ~= 'table' or type(params.prompt) ~= 'table' then return '' end
  local parts = {}
  for _, p in ipairs(params.prompt) do
    if type(p) == 'table' and p.type == 'text' and type(p.text) == 'string' then parts[#parts + 1] = p.text end
  end
  return table.concat(parts, '\n')
end

---Attach ACP session `s` to its keeper (`info` from `keeper.info`).
---@param s table Session
---@param info table
---@param adapter table ACP adapter
---@param cb fun(ok: boolean, why?: string)
---@return boolean
function M.attach(s, info, adapter, cb)
  if s:_alive() or s.attaching then return false end
  local keeper = require('agent-ide.keeper')
  local process = require('agent-ide.claude.process')
  local acp_adapter = require('agent-ide.agents.acp.adapter')
  local actions = require('agent-ide.session.actions')
  s.attaching = true
  local path = s.path or info.path or log_mod.path(s.agent, s.id)
  log_before(path, info.offset, function(header, history)
    if s:_alive() then
      s.attaching = false
      return cb(true)
    end
    if type(header.agent_session_id) == 'string' and not s.agent_session_id then
      s.agent_session_id = header.agent_session_id
    end
    if type(info.agent_session_id) == 'string' and not s.agent_session_id then
      s.agent_session_id = info.agent_session_id
    end
    if not s.log then
      local l = log_mod.open(s)
      if l then s.log = l end
    end
    local fs_scope = adapter.cfg.fs == nil and 'cwd' or adapter.cfg.fs
    local sink = s:_sink()
    local handle = setmetatable({
      s = s, sink = sink, translator = translate.new(), ready = false, waiting = {},
      deferred = {}, asks = {}, ask_tcs = {}, ask_n = 0, config_ids = {}, label = adapter.label, cfg = adapter.cfg,
      plugin_mode = adapter.plugin_mode, wire_mode = adapter.wire_mode, in_flight_prompts = 0,
      sid = s.agent_session_id, keeper = true,
    }, acp_adapter._Handle)
    local kclient, c, greeted
    local function mine() return s.proc == handle end
    local req_methods = {} -- id -> method for replayed outgoing requests

    local function gone(code, tail)
      if not greeted then
        keeper.forget(s.id)
        s.attaching = false
        return cb(false, tail)
      end
      if not mine() then return end
      process.untrack(kclient)
      keeper.forget(s.id)
      s.replaying, s.attaching = false, false
      if c then c:mark_exited(code, nil, tail) else actions.on_exit(s, code, tail) end
    end

    local function on_sent_replay(line)
      local ok, obj = pcall(vim.json.decode, line, DECODE_OPTS)
      if not ok or type(obj) ~= 'table' then return end
      if obj.method ~= nil and obj.id ~= nil then
        c:bump_id(obj.id)
        req_methods[tostring(obj.id)] = obj.method
        if obj.method == 'session/prompt' then
          local text = prompt_text(obj.params)
          if text ~= '' then
            s:_append({ kind = 'prompt', text = text })
            s.turn_start = #s.events
            s.sent_before = true
            s:_set_state('busy')
          end
          if handle.in_flight_prompts == 0 then handle.turn_mode = s.mode end
          handle.turn = true
          handle.in_flight_prompts = handle.in_flight_prompts + 1
          c:track_pending(obj.id, function(err, result)
            handle.in_flight_prompts = math.max(0, handle.in_flight_prompts - 1)
            if handle.in_flight_prompts > 0 then return end
            handle.turn, handle.turn_mode = false, nil
            handle:_watch(true)
            if err and err.code == 'exit' then return end
            handle:_actions(handle.translator:result(err, result))
          end)
        elseif obj.method == 'initialize' then
          c:track_pending(obj.id, function(_, result)
            if type(result) == 'table' then
              local caps = type(result.agentCapabilities) == 'table' and result.agentCapabilities or {}
              local sc = type(caps.sessionCapabilities) == 'table' and caps.sessionCapabilities or {}
              s.capabilities.resume = caps.loadSession == true or sc.load ~= nil or sc.resume ~= nil
              handle.can_resume = sc.resume ~= nil
            end
          end)
        elseif obj.method == 'session/new' or obj.method == 'session/load' or obj.method == 'session/resume' then
          if obj.method == 'session/load' then handle.replaying = true end
          c:track_pending(obj.id, function(_, r)
            handle.replaying = false
            if type(r) == 'table' then
              if type(r.sessionId) == 'string' then
                s.agent_session_id = r.sessionId
                handle.sid = r.sessionId
              end
              local parsed = handle:_apply_settings(r, handle.plugin_mode)
              if parsed.model then s.model = parsed.model end
              if parsed.mode then s.mode = parsed.mode end
              handle.ready = true
            end
          end)
        elseif obj.method == 'session/set_config_option' then
          c:track_pending(obj.id, function(_, r)
            if type(r) == 'table' then
              local parsed = handle:_apply_settings(r, handle.plugin_mode)
              if parsed.model then s.model = parsed.model end
              if parsed.mode then s.mode = parsed.mode end
            end
          end)
        elseif obj.method == 'session/set_mode' then
          local mode_id = type(obj.params) == 'table' and obj.params.modeId
          c:track_pending(obj.id, function(err)
            if not err and type(mode_id) == 'string' then s.mode = handle.plugin_mode(mode_id) end
          end)
        end
      elseif obj.method == nil and obj.id ~= nil then
        -- Client answered a replayed permission ask earlier: clear matching pending ask
        local key = tostring(obj.id)
        for i, p in ipairs(s.pending_permissions) do
          if p._rpc_id == key then
            handle.asks[p.request_id] = nil
            handle.ask_tcs[p.request_id] = nil
            table.remove(s.pending_permissions, i)
            break
          end
        end
        if #s.pending_permissions == 0 and s.state == 'waiting' then s:_set_state('busy') end
      end
    end

    kclient = keeper.attach(s.id, {
      on_busy = function()
        s.attaching = false
        notify('another Neovim drives this session', vim.log.levels.WARN)
        cb(false, 'busy')
      end,
      on_hello = function(h)
        greeted = true
        c = client_mod.from_transport(kclient, {
          on_raw = function(dir, line)
            if dir == 'in' then handle.last_raw = line end
            sink.raw(dir, line)
          end,
          on_garbage = function(line) if mine() then sink.garbage(line) end end,
          on_exit = function(code, _, tail) if mine() then sink.exit(code, tail) end end,
        })
        c.suppress_auto_reply = true
        acp_adapter._wire_client(handle, c, s, sink, fs_scope)
        -- Capture raw rpc id during replay so replayed answers clear them; live asks use handle:_permission
        c:on_request('session/request_permission', function(params, respond, rpc_id)
          if not mine() then return respond(nil, { code = -32000, message = 'session gone' }) end
          if not s.replaying then return handle:_permission(params, respond) end
          if type(params) ~= 'table' then return respond(nil, { code = -32602, message = 'invalid params' }) end
          handle.ask_n = handle.ask_n + 1
          local a = handle.translator:permission('p' .. handle.ask_n, params)
          handle.asks[a.request_id] = respond
          handle.ask_tcs[a.request_id] = params.toolCall
          sink.action(a)
          local last = s.pending_permissions[#s.pending_permissions]
          if last and last.request_id == a.request_id then last._rpc_id = tostring(rpc_id) end
        end)
        handle.pid = h.claude_pid
        if type(h.agent_session_id) == 'string' and h.agent_session_id ~= '' then
          s.agent_session_id = h.agent_session_id
          handle.sid = h.agent_session_id
        end
        if type(h.mode) == 'string' and h.mode ~= '' then
          s.mode = handle.plugin_mode(h.mode)
        end
        s.proc, s.owned, s.pid = handle, true, h.claude_pid
        s.parking, s.interrupted, s.sent_before = false, false, true
        s.requests, s.deferred, s.park_cbs = {}, {}, {}
        s.replaying = true
        s.queue = vim.list_extend(vim.list_extend({}, h.queue or {}), s.queue)
        s.events, s.turn_start, s.streaming, s.pending_permissions = history, #history + 1, '', {}
        s.loaded_key = nil
        kclient.queue_source = function() return s.queue end
        process.track(kclient)
        s:_emit('events')
      end,
      on_line = function(dir, line)
        if not mine() then return end
        if dir == 'in' then
          s:_raw('out', line)
          if s.replaying then on_sent_replay(line) end
        else
          c:feed_line(line)
        end
      end,
      on_synced = function()
        if not mine() then return end
        c.suppress_auto_reply = false
        handle.ready = handle.sid ~= nil
        s.replaying, s.attaching = false, false
        handle:_auto_approve_pending()
        for _, what in ipairs({ 'events', 'meta', 'permission', 'state' }) do s:_emit(what) end
        cb(true)
      end,
      on_exit = function(code, _, tail) gone(code, tail) end,
      on_lost = function() gone(nil, 'keeper lost') end,
    })
  end)
  return true
end

return M
