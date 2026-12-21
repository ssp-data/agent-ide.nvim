-- How a Session reacts to decoded stream Actions and to the exit of its process.
local activity = require('agent-ide.session.activity')

local M = {}

local ECHO_WARNING = 'Prompt echoed by Claude differs from what was sent'

-- Events the session makes itself; they are never in the agent's transcript.
local function live_meta(label, text) return { kind = 'meta', label = label, text = text, live_only = true } end

local function clear_permissions(s)
  if #s.pending_permissions == 0 then return end
  s.pending_permissions = {}
  s:_emit('permission')
end

-- The agent started a turn by itself (e.g. after a background task): busy without a prompt.
local function turn_begins(s)
  if s.state ~= 'busy' and s.state ~= 'waiting' then
    activity.turn(s.activity, vim.uv.now(), s.context_tokens)
    s:_set_state('busy')
  end
end

local H = {}

local function plugin_mode(s, m)
  if s.adapter and s.adapter.plugin_mode then return s.adapter.plugin_mode(m) end
  return m == 'default' and 'manual' or m
end

-- Agent reports mode `m`: a request for it is fulfilled.
local function mode_is(s, m)
  s.mode = m
  if s.mode_requested == m then s.mode_requested = nil end
end

function H.init(s, a)
  s.model, s.slash_commands = a.model, a.slash_commands
  if a.thought_level ~= nil then s.thought_level = a.thought_level end
  if a.config_options ~= nil then s.config_options = a.config_options end
  if a.model then require('agent-ide.prefs').set_agent_model(s.agent, a.model) end
  if a.thought_level then require('agent-ide.prefs').set_thought_level(s.agent, a.thought_level) end
  if s.cwd and type(a.slash_commands) == 'table' and #a.slash_commands > 0 then
    require('agent-ide.session.commands').record(s.cwd, a.slash_commands, s.agent)
  end
  mode_is(s, a.mode)
  s:_emit('meta')
  turn_begins(s)
end

function H.status(s, a)
  if a.mode then
    mode_is(s, plugin_mode(s, a.mode))
    s:_emit('meta')
  end
  if a.busy then turn_begins(s) end
end

function H.delta(s, a)
  s.streaming = s.streaming .. a.text
  s:_emit('delta')
end

-- Claude writes a model switch to the transcript as the user's `/model <name>` command, then
-- its output; the stream shows only the output. Record the command too (history equals live).
local function model_command(s)
  local id, req
  for rid, r in pairs(s.requests) do
    if r.subtype == 'set_model' and not r.recorded and (not id or tonumber(rid:sub(2)) < tonumber(id:sub(2))) then
      id, req = rid, r
    end
  end
  if not req then return end
  req.recorded = true
  s:_append({ kind = 'prompt', text = '/model ' .. tostring(req.model) })
end

function H.event(s, a)
  local ev = a.event
  ev.streamed = nil
  if a.streamed then s.streaming = '' end
  if a.command_stdout then model_command(s) end
  activity.event(s.activity, ev, vim.uv.now())
  s:_append(ev)
end

-- A request to the model and a background agent's task: counted for the queue panel. They come
-- before the events of their message, whose redraw shows them.
function H.call(s, a)
  activity.call(s.activity, a)
  s:_emit('activity')
end

function H.task(s, a)
  activity.task(s.activity, a, vim.uv.now())
  s:_emit('activity')
end

-- Todo list updated directly by an ACP `plan` update.
function H.todos(s, a)
  if type(a.todos) == 'table' then
    s.activity.todos = a.todos
    s:_emit('activity')
  end
end

-- Auto-generated title pushed by the agent (ACP `session_info_update`).
function H.title(s, a)
  if type(a.title) ~= 'string' or a.title == '' or s.title == a.title then return end
  s.title = a.title
  if s.log and not s.replaying then s.log:meta({ title = a.title }) end
  s:_emit('meta')
end

-- Updated config options (ACP `config_option_update`: model, thought_level, mode).
function H.config_options(s, a)
  if type(a.config_options) == 'table' then s.config_options = a.config_options end
  if type(a.model) == 'string' and a.model ~= '' then
    s.model = a.model
    if s.model_requested == a.model then s.model_requested = nil end
    require('agent-ide.prefs').set_agent_model(s.agent, a.model)
  end
  if a.thought_level ~= nil then
    s.thought_level = a.thought_level ~= false and a.thought_level or nil
    if s.thought_level_requested == s.thought_level then s.thought_level_requested = nil end
    if s.thought_level then require('agent-ide.prefs').set_thought_level(s.agent, s.thought_level) end
  end
  if type(a.mode) == 'string' and a.mode ~= '' then
    mode_is(s, plugin_mode(s, a.mode))
  end
  s:_emit('meta')
end

function H.echo(s, a)
  local expected = s.echo_expected
  s.echo_expected = nil
  if expected == nil or a.text == expected then return end
  s:_append(live_meta('warning', ECHO_WARNING))
  if not s.echo_warned then
    s.echo_warned = true
    vim.notify('agent-ide: ' .. ECHO_WARNING, vim.log.levels.WARN)
  end
end

-- The agent's command list changed (ACP `available_commands_update`): the `/` menu follows.
function H.commands(s, a)
  s.slash_commands = a.slash_commands
  s.capabilities.commands = type(a.slash_commands) == 'table' and #a.slash_commands > 0
  if s.cwd and type(a.slash_commands) == 'table' and #a.slash_commands > 0 then
    require('agent-ide.session.commands').record(s.cwd, a.slash_commands, s.agent)
  end
  s:_emit('meta')
end

function H.permission(s, a)
  s.pending_permissions[#s.pending_permissions + 1] = {
    request_id = a.request_id, tool_name = a.tool_name, input = a.input,
    description = a.description, suggestions = a.suggestions,
    options = a.options, -- an ACP agent's own choices (`{ optionId, name, kind }`)
    kind = a.kind, -- e.g. 'ask_question' for ACP interactive questions
    tool_call_id = a.tool_call_id,
  }
  s:_emit('permission')
  s:_set_state('waiting')
end

-- Claude's answer to `initialize`: its models (for the picker and the plugin-wide latest list)
-- and its commands (the `/` menu before the first turn's `init` brings the list).
local function initialized(s, r)
  if type(r) ~= 'table' then return end
  local models = require('agent-ide.claude.models')
  local list = models.normalize(r.models)
  if list then
    s.models, s.models_at = list, os.time()
    models.record(list, type(r.claude_code_version) == 'string' and r.claude_code_version or nil)
  end
  if type(r.commands) == 'table' and not (type(s.slash_commands) == 'table' and #s.slash_commands > 0) then
    local names = {}
    for _, c in ipairs(r.commands) do
      if type(c) == 'table' and type(c.name) == 'string' and c.name ~= '' then names[#names + 1] = c.name end
    end
    if #names > 0 then s.slash_commands = names end
  end
  s:_emit('meta')
end

-- Answers to our own requests; anything else (e.g. Claude echoing our permission
-- answers) is informational only.
function H.control_ok(s, a)
  local req = s.requests[a.request_id]
  if not req then return end
  s.requests[a.request_id] = nil
  if req.subtype == 'initialize' then
    initialized(s, a.response)
  elseif req.subtype == 'set_model' then
    s.model, s.model_chosen = req.model, req.model
    require('agent-ide.prefs').set_agent_model(s.agent, req.model)
    if s.model_requested == req.model then s.model_requested = nil end
    s:_emit('meta')
  elseif req.subtype == 'set_permission_mode' then
    local m = type(a.response) == 'table' and type(a.response.mode) == 'string' and a.response.mode or req.mode
    mode_is(s, plugin_mode(s, m))
    s:_emit('meta')
  elseif req.subtype == 'set_thought_level' then
    s.thought_level = req.level
    require('agent-ide.prefs').set_thought_level(s.agent, req.level)
    if s.thought_level_requested == req.level then s.thought_level_requested = nil end
    s:_emit('meta')
  end
end

-- What a refused mode, model or thinking-level request was for: { field, value, what }.
local SETTING = {
  set_permission_mode = function(s, req) return 'mode_requested', plugin_mode(s, req.mode), 'mode' end,
  set_model = function(_, req) return 'model_requested', req.model, 'model' end,
  set_thought_level = function(_, req) return 'thought_level_requested', req.level, 'thinking level' end,
}

function H.control_error(s, a)
  local req = s.requests[a.request_id]
  if not req then return end
  s.requests[a.request_id] = nil
  -- a refused `initialize` changes nothing (the picker falls back); the raw view keeps it
  if req.subtype == 'initialize' then return end
  s:_append(live_meta('error', req.subtype .. ': ' .. tostring(a.error)))
  local setting = SETTING[req.subtype]
  if not setting then return end
  local field, value, what = setting(s, req)
  if s[field] == value then
    s[field] = nil
    s:_emit('meta')
  end
  -- the UI tells the user (only for the session on screen)
  s.control_error = { what = what, value = value, error = a.error }
  s:_emit('control_error')
end

function H.quota(s, a)
  require('agent-ide.session')._set_quota(a.windows, s.agent)
  s:_emit('quota')
end

-- The size of the conversation as of the last request (winbar, the questions before a resume
-- and before parking). `context_key` names the transcript version a value was read from; the
-- stream's value is fresher than any file.
function H.context(s, a)
  local changed = s.context_tokens ~= a.tokens or (a.limit and s.context_limit ~= a.limit)
  if not changed then return end
  s.context_tokens, s.context_key = a.tokens, nil
  if a.limit then s.context_limit = a.limit end
  s.capabilities.context = true
  s:_emit('meta')
end

-- After a compaction the size is what it left, else unknown until the next request.
function H.compact(s, a)
  s.context_tokens, s.context_key = a.post_tokens, nil
  s:_emit('meta')
end

function H.thinking(s, a) activity.thinking(s.activity, a.tokens) end -- the panel's clock shows it

-- What an API error status means, in a few words (the status and the agent's own text stay).
local API_ERRORS = {
  [400] = 'bad request', [401] = 'not logged in or the login expired', [403] = 'not allowed',
  [404] = 'not found (the model?)', [413] = 'request too large (the conversation?)',
  [429] = 'rate or usage limit reached', [500] = 'server error at Anthropic', [529] = 'Anthropic is overloaded',
}

-- The error line of a failed turn: the agent's text, then the API status and the reason it ended.
local function failure_text(a)
  local text = a.text or 'Turn failed'
  local why = {}
  if a.api_error_status then
    local what = API_ERRORS[a.api_error_status] or (a.api_error_status >= 500 and 'server error' or nil)
    why[#why + 1] = ('API error %d%s'):format(a.api_error_status, what and (': ' .. what) or '')
  end
  if a.terminal_reason and a.terminal_reason ~= 'completed' then why[#why + 1] = 'ended: ' .. a.terminal_reason end
  if #why > 0 then text = text .. '\n(' .. table.concat(why, '; ') .. ')' end
  return text
end
M._failure_text = failure_text

function H.result(s, a)
  s:_flush_streaming()
  activity.finish(s.activity, vim.uv.now(), a)
  if s.log and not s.replaying and (s.context_tokens or s.model) then
    local meta = {}
    if s.context_tokens then meta.context_tokens = s.context_tokens end
    if s.context_limit then meta.context_limit = s.context_limit end
    if s.model then meta.model = s.model end
    if s.thought_level then meta.thought_level = s.thought_level end
    s.log:meta(meta)
  end
  -- a mode sent with a permission answer is reported within the turn; never pending for ever
  if s.mode_by_answer then
    if s.mode_requested == s.mode_by_answer then
      s.mode_requested = nil
      s:_emit('meta')
    end
    s.mode_by_answer = nil
  end
  s.echo_expected = nil
  if a.is_error then s:_append(live_meta('error', failure_text(a))) end
  clear_permissions(s)
  -- after an interrupt or while parking, the queue does not go on by itself
  local hold = s.interrupted or s.parking
  s.interrupted = false
  if not hold and #s.queue > 0 then
    local text = table.remove(s.queue, 1)
    s:_emit('meta')
    if s:_start_turn(text) then return end
  end
  s:_settle(a.is_error)
end

function H.unknown(s, a)
  s:_append({ kind = 'unknown', label = a.label, raw = a.raw, live_only = true })
end

---@param s table Session
---@param a table Action from the stream decoder
function M.handle(s, a)
  local h = H[a.type]
  if h then
    h(s, a)
  else
    s:_append({ kind = 'unknown', label = 'action/' .. tostring(a.type), raw = vim.inspect(a), live_only = true })
  end
end

---The session's process exited (stopped by park, crashed, or ended on its own).
---@param s table Session
---@param code integer
---@param tail string|nil stderr tail
function M.on_exit(s, code, tail)
  s.proc, s.owned, s.echo_expected, s.interrupted = nil, false, nil, false
  activity.stopped(s.activity, vim.uv.now())
  -- requests in flight die with the process (deferred ones were sent at its start)
  if s.mode_requested or s.model_requested or s.thought_level_requested then
    s.mode_requested, s.model_requested, s.thought_level_requested = nil, nil, nil
    s:_emit('meta')
  end
  s:_flush_streaming()
  clear_permissions(s)
  local parking, cbs = s.parking, s.park_cbs
  s.parking, s.park_cbs = false, {}
  if parking then
    s:_set_state('parked')
  elseif s.state == 'busy' or s.state == 'waiting' then
    local label = s.adapter and s.adapter.label or 'Claude'
    local text = ('%s exited (code %s)'):format(label, tostring(code))
    tail = vim.trim(tail or '')
    if tail ~= '' then text = text .. '\n' .. tail end
    s:_append(live_meta('error', text))
    s:_settle(true)
  elseif s.state == 'idle' then
    s:_set_state('parked')
  end
  for _, cb in ipairs(cbs) do cb() end
end

return M
