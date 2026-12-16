-- ACP messages -> the shared Actions (session/actions.lua), per docs/protocol-acp.md. Pure:
-- no I/O, no timers. Keeps the state of the running turn: streamed answer text, thought
-- chunks, tool calls (with diff & rawOutput extraction), per-step turnUsage deltas, and
-- interactive `ask_question` pauses. Nothing is dropped silently: an unknown update becomes
-- an `unknown` action.
local M = {}

local Translator = {}
Translator.__index = Translator

---@param opts? { replay_prompts?: boolean }
---@return table translator
function M.new(opts)
  opts = opts or {}
  return setmetatable({
    text = '', thought = '', user_text = '', calls = {}, done = {}, asked = {},
    step_n = 0, turn_usage = nil, replay_prompts = opts.replay_prompts == true,
  }, Translator)
end

local function unknown(label, raw) return { type = 'unknown', label = label, raw = raw } end
local function str(v) return type(v) == 'string' and v or nil end
local function num(v) return type(v) == 'number' and v or nil end
local function list(v) return type(v) == 'table' and vim.islist(v) and v or {} end

---Extract the first `{ type = 'diff', path, oldText, newText }` entry of `content[]`, if any.
---@param content table|nil
---@return { path?: string, old_string: string, new_string: string }|nil
function M.diff_of(content)
  for _, c in ipairs(list(content)) do
    if type(c) == 'table' and c.type == 'diff' then
      return { path = str(c.path), old_string = str(c.oldText) or '', new_string = str(c.newText) or '' }
    end
  end
end

---Text of a tool call's `content[]`: text blocks as they are, a diff as `--- <path>` and
---`- ` / `+ ` lines, anything else by its type.
---@param content table|nil
---@return string
function M.content_text(content)
  local parts = {}
  for _, c in ipairs(list(content)) do
    if type(c) ~= 'table' then
      parts[#parts + 1] = '[' .. type(c) .. ']'
    elseif c.type == 'content' and type(c.content) == 'table' and c.content.type == 'text' then
      parts[#parts + 1] = str(c.content.text) or ''
    elseif c.type == 'diff' then
      local lines = { '--- ' .. tostring(c.path or '?') }
      for _, l in ipairs(vim.split(str(c.oldText) or '', '\n', { plain = true })) do lines[#lines + 1] = '- ' .. l end
      for _, l in ipairs(vim.split(str(c.newText) or '', '\n', { plain = true })) do lines[#lines + 1] = '+ ' .. l end
      parts[#parts + 1] = table.concat(lines, '\n')
    else
      parts[#parts + 1] = '[' .. tostring(c.type) .. ']'
    end
  end
  return table.concat(parts, '\n')
end

---Fallback result text from `rawOutput` when `content[]` is empty (e.g. denied/failed commands).
---@param raw_output any
---@return string
function M.raw_output_text(raw_output)
  if type(raw_output) == 'string' then return raw_output end
  if type(raw_output) == 'table' and next(raw_output) ~= nil then
    local ok, encoded = pcall(vim.json.encode, raw_output)
    return ok and encoded or ''
  end
  return ''
end

---The input shown for a tool call: merges `rawInput` with normalized `file_path`, `command`,
---and `old_string`/`new_string` so fold headers, Edit diff rendering, and the Timeline work
---uniformly across Claude and ACP agents without losing any original fields.
---@param u table the `tool_call` update
---@return table
function M.call_input(u)
  local input = {}
  local raw = type(u.rawInput) == 'table' and u.rawInput or nil
  if raw then
    for k, v in pairs(raw) do input[k] = v end
  end
  local loc = list(u.locations)[1]
  local path = (type(loc) == 'table' and str(loc.path))
    or (raw and (str(raw.Path) or str(raw.file_path) or str(raw.path)))
    or nil
  if path and not str(input.file_path) then input.file_path = path end
  if u.kind == 'execute' then
    local cmd = (raw and (str(raw.CommandLine) or str(raw.command))) or str(u.title) or ''
    if not str(input.command) then input.command = cmd end
    if raw and str(raw.toolSummary) and not str(input.description) then input.description = raw.toolSummary end
  elseif path then
    if not str(input.description) and str(u.title) and u.title ~= path and not u.title:find('^File %.%./') then
      input.description = u.title
    end
  else
    if not str(input.description) and str(u.title) then input.description = u.title end
  end
  -- Normalize Antigravity edit_file / write_file fields for Edit folds & Timeline line counts
  if raw then
    if str(raw.Target) and str(raw.Replacement) and not str(input.old_string) then
      input.old_string, input.new_string = raw.Target, raw.Replacement
    end
    if type(raw.Edits) == 'table' and vim.islist(raw.Edits) and not input.edits then
      local edits = {}
      for _, e in ipairs(raw.Edits) do
        if type(e) == 'table' and str(e.Target) and str(e.Replacement) then
          edits[#edits + 1] = { old_string = e.Target, new_string = e.Replacement }
        end
      end
      if #edits > 0 then input.edits = edits end
    end
    if str(raw.Content) and not str(input.content) then input.content = raw.Content end
    if str(raw.query) and not str(input.query) then input.query = raw.query end
  end
  local diff = M.diff_of(u.content)
  if diff then
    if diff.path and not str(input.file_path) then input.file_path = diff.path end
    if not str(input.old_string) and not str(input.new_string) then
      input.old_string, input.new_string = diff.old_string, diff.new_string
    end
  end
  return input
end

---The name of a tool call: the agent's `name`, else its `kind`, else `tool`.
function M.call_name(u) return str(u.name) or str(u.kind) or 'tool' end

function Translator:flush_user(out)
  if self.user_text == '' then return end
  if self.replay_prompts then
    out[#out + 1] = { type = 'event', event = { kind = 'prompt', text = self.user_text } }
  else
    out[#out + 1] = { type = 'event', event = { kind = 'meta', label = 'user', text = self.user_text } }
  end
  self.user_text = ''
end

function Translator:flush_text(out)
  if self.text == '' then return end
  out[#out + 1] = { type = 'event', event = { kind = 'text', text = self.text }, streamed = not self.replay_prompts }
  self.text = ''
end

function Translator:flush_thought(out)
  if self.thought == '' then return end
  out[#out + 1] = { type = 'event', event = { kind = 'thinking', text = self.thought } }
  self.thought = ''
end

---Flush any buffered replay text (called at the end of a `session/load` replay).
---@return table[] actions
function Translator:flush_all()
  local out = {}
  self:flush_user(out)
  self:flush_thought(out)
  self:flush_text(out)
  return out
end

local function normalize_plan_status(s)
  if s == 'done' or s == 'completed' then return 'completed' end
  if s == 'in_progress' then return 'in_progress' end
  return 'pending'
end

local function plan_todos(u)
  local todos = {}
  for _, e in ipairs(list(u.entries)) do
    if type(e) == 'table' and str(e.content) then
      todos[#todos + 1] = { text = e.content, status = normalize_plan_status(e.status) }
    end
  end
  return todos
end

local U = {}

function U.agent_message_chunk(self, u, raw, out)
  local c = u.content
  if type(c) ~= 'table' or c.type ~= 'text' or type(c.text) ~= 'string' then
    out[#out + 1] = unknown('session/update/agent_message_chunk', raw)
    return
  end
  self:flush_user(out)
  self:flush_thought(out)
  self.text = self.text .. c.text
  if not self.replay_prompts then
    out[#out + 1] = { type = 'delta', text = c.text }
  end
end

function U.agent_thought_chunk(self, u, raw, out)
  local c = u.content
  if type(c) ~= 'table' or c.type ~= 'text' or type(c.text) ~= 'string' then
    out[#out + 1] = unknown('session/update/agent_thought_chunk', raw)
    return
  end
  self:flush_user(out)
  self:flush_text(out)
  self.thought = self.thought .. c.text
end

function U.user_message_chunk(self, u, raw, out)
  local c = u.content
  if type(c) ~= 'table' or c.type ~= 'text' or type(c.text) ~= 'string' then
    out[#out + 1] = unknown('session/update/user_message_chunk', raw)
    return
  end
  self:flush_thought(out)
  self:flush_text(out)
  self.user_text = self.user_text .. c.text
  if not self.replay_prompts then self:flush_user(out) end
end

function U.tool_call(self, u, raw, out)
  local id = u.toolCallId
  if id == nil then
    out[#out + 1] = unknown('session/update/tool_call', raw)
    return
  end
  self:flush_user(out)
  self:flush_text(out)
  self:flush_thought(out)
  id = tostring(id)
  if self.calls[id] then return U.tool_call_update(self, u, raw, out) end
  local name = M.call_name(u)
  local ev = { kind = 'tool_call', id = id, name = name, acp_kind = str(u.kind), input = M.call_input(u) }
  self.calls[id] = { content = u.content, status = u.status, name = name, ev = ev }
  out[#out + 1] = { type = 'event', event = ev }
  if u.status == 'completed' or u.status == 'failed' then U.tool_call_update(self, u, raw, out) end
end

function U.tool_call_update(self, u, raw, out)
  local id = u.toolCallId
  if id == nil then
    out[#out + 1] = unknown('session/update/tool_call_update', raw)
    return
  end
  id = tostring(id)
  local call = self.calls[id] or { name = M.call_name(u) }
  self.calls[id] = call
  if type(u.content) == 'table' and #u.content > 0 then call.content = u.content end
  if u.status ~= nil then call.status = u.status end
  -- Enrich the tool_call event with diff metadata if it arrived only on completion
  local diff = M.diff_of(u.content)
  if diff and call.ev and type(call.ev.input) == 'table' then
    if diff.path and not str(call.ev.input.file_path) then call.ev.input.file_path = diff.path end
    if not str(call.ev.input.old_string) and not str(call.ev.input.new_string) then
      call.ev.input.old_string, call.ev.input.new_string = diff.old_string, diff.new_string
    end
  end
  -- Antigravity `ask_question` pauses on status == 'pending' without `session/request_permission`
  local name = str(u.name) or call.name
  if not self.replay_prompts and name == 'ask_question' and u.status == 'pending' and not self.asked[id]
    and type(u.rawInput) == 'table' and type(u.rawInput.questions) == 'table' then
    self.asked[id] = true
    out[#out + 1] = {
      type = 'permission', kind = 'ask_question', request_id = 'q:' .. id,
      tool_name = 'ask_question', input = u.rawInput, tool_call_id = id,
    }
    return
  end
  if (u.status == 'completed' or u.status == 'failed') and not self.done[id] then
    self.done[id] = true
    self:flush_text(out)
    local text = M.content_text(call.content)
    if text == '' and u.rawOutput ~= nil then text = M.raw_output_text(u.rawOutput) end
    out[#out + 1] = { type = 'event', event = { kind = 'tool_result', id = id, text = text,
      is_error = u.status == 'failed' } }
  end
end

local function plan_text(u)
  local lines = {}
  for _, e in ipairs(list(u.entries)) do
    if type(e) == 'table' then
      lines[#lines + 1] = ('- [%s] %s%s'):format(tostring(e.status or '?'), tostring(e.content or ''),
        e.priority and (' (' .. tostring(e.priority) .. ')') or '')
    end
  end
  return table.concat(lines, '\n')
end

function U.plan(self, u, _, out)
  self:flush_text(out)
  out[#out + 1] = { type = 'event', event = { kind = 'meta', label = 'plan', text = plan_text(u) } }
  local todos = plan_todos(u)
  if #todos > 0 then out[#out + 1] = { type = 'todos', todos = todos } end
end

function U.available_commands_update(_, u, _, out)
  local names = {}
  for _, c in ipairs(list(u.availableCommands)) do
    if type(c) == 'table' and str(c.name) then names[#names + 1] = c.name end
  end
  out[#out + 1] = { type = 'commands', slash_commands = names }
end

function U.current_mode_update(_, u, raw, out)
  if not str(u.currentModeId) then
    out[#out + 1] = unknown('session/update/current_mode_update', raw)
    return
  end
  out[#out + 1] = { type = 'status', mode = u.currentModeId }
end

function U.session_info_update(_, u, _, out)
  if str(u.title) and u.title ~= '' then
    out[#out + 1] = { type = 'title', title = u.title }
  end
end

function U.config_option_update(_, u, _, out)
  local opts = list(u.configOptions)
  local action = { type = 'config_options' }
  if #opts > 0 then
    action.config_options = opts
    local saw_thought = false
    for _, o in ipairs(opts) do
      if type(o) == 'table' then
        if o.category == 'model' or o.id == 'model' then action.model = str(o.currentValue)
        elseif o.category == 'mode' or o.id == 'mode' then action.mode = str(o.currentValue)
        elseif o.category == 'thought_level' or o.id == 'thought_level' then
          saw_thought = true
          action.thought_level = str(o.currentValue) or false
        end
      end
    end
    if not saw_thought then action.thought_level = false end
  elseif str(u.configId) and str(u.value) then
    if u.configId == 'model' then action.model = u.value
    elseif u.configId == 'mode' then action.mode = u.value
    elseif u.configId == 'thought_level' then action.thought_level = u.value end
  end
  out[#out + 1] = action
end

function U.usage_update(self, u, _, out)
  local used = num(u.used)
  local size = num(u.size)
  if used and used > 0 then
    out[#out + 1] = { type = 'context', tokens = used, limit = size }
  end
  -- Antigravity turnUsage: cumulative across the turn; emit per-step deltas as `call` actions
  local meta = type(u._meta) == 'table' and u._meta.antigravity
  local tu = type(meta) == 'table' and type(meta.turnUsage) == 'table' and meta.turnUsage or nil
  if not self.replay_prompts and tu then
    local prev = self.turn_usage or { input = 0, read = 0, write = 0, out = 0 }
    local cur = {
      input = num(tu.inputTokens) or 0,
      read = num(tu.cachedReadTokens) or 0,
      write = num(tu.cachedWriteTokens) or 0,
      out = num(tu.outputTokens) or 0,
    }
    local d_in = math.max(0, cur.input - prev.input)
    local d_read = math.max(0, cur.read - prev.read)
    local d_write = math.max(0, cur.write - prev.write)
    local d_out = math.max(0, cur.out - prev.out)
    self.turn_usage = cur
    if d_in + d_read + d_write + d_out > 0 then
      self.step_n = self.step_n + 1
      out[#out + 1] = {
        type = 'call', id = 'acp-' .. self.step_n, tokens = used,
        input = d_in, read = d_read, write = d_write, out = d_out,
      }
    end
  end
end

---Actions for one `session/update` notification's `update` object.
---@param u any
---@param raw string the line as received (kept in `unknown` actions)
---@return table[] actions
function Translator:update(u, raw)
  local out = {}
  local kind = type(u) == 'table' and u.sessionUpdate or nil
  local h = type(kind) == 'string' and U[kind] or nil
  if not h then return { unknown('session/update/' .. tostring(kind), raw) } end
  local ok, err = pcall(h, self, u, raw, out)
  if not ok then return { unknown('session/update/' .. kind .. ': ' .. tostring(err), raw) } end
  return out
end

---The `permission` action of a `session/request_permission` request.
---@param id any the JSON-RPC id
---@param params table
---@return table action
function Translator:permission(id, params)
  local tc = type(params.toolCall) == 'table' and params.toolCall or {}
  return { type = 'permission', request_id = tostring(id), tool_name = M.call_name(tc), input = M.call_input(tc),
    description = str(tc.title), options = list(params.options), tool_call_id = tc.toolCallId }
end

---The option id to answer an ask with: `allow` picks the first `allow_once` option (else any
---`allow_*`), deny the first `reject_once` (else any `reject_*`); nil when there is none.
---@param options table[]
---@param allow boolean
---@return string|nil
function M.pick_option(options, allow)
  local want = allow and 'allow_once' or 'reject_once'
  local prefix = allow and '^allow' or '^reject'
  local fallback
  for _, o in ipairs(list(options)) do
    if type(o) == 'table' and o.optionId ~= nil then
      if o.kind == want then return o.optionId end
      if not fallback and type(o.kind) == 'string' and o.kind:find(prefix) then fallback = o.optionId end
    end
  end
  return fallback
end

local OK_STOP = { end_turn = true, cancelled = true }

---Actions that end a turn: the answer to `session/prompt`.
---@param err table|nil
---@param result any
---@return table[] actions
function Translator:result(err, result)
  local out = {}
  self:flush_user(out)
  self:flush_thought(out)
  self:flush_text(out)
  self.calls, self.done, self.asked = {}, {}, {}
  self.turn_usage, self.step_n = nil, 0
  if err then
    out[#out + 1] = { type = 'result', is_error = true, text = tostring(err.message or err.code or 'turn failed') }
    return out
  end
  local reason = type(result) == 'table' and str(result.stopReason) or nil
  if reason and OK_STOP[reason] then
    out[#out + 1] = { type = 'result', is_error = false }
  else
    out[#out + 1] = { type = 'result', is_error = true, text = 'Turn ended: ' .. tostring(reason or 'no stop reason') }
  end
  return out
end

M._Translator = Translator
return M
