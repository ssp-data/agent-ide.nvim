-- The coarse state of an agent process read off its wire lines, for the keeper's json file and
-- the drawer of a Neovim that is not attached: `busy` after a prompt went in, `waiting` while a
-- permission or question is open, `idle` after a turn ends. Supports both Claude stream-json
-- (`protocol = 'claude'`, default) and ACP JSON-RPC (`protocol = 'acp'`). Pure.
local M = {}

---@param protocol? 'claude'|'acp'
---@return table
function M.new(protocol)
  return { protocol = protocol or 'claude', state = 'idle', mode = nil, pending = {}, prompt_ids = {}, ended = false }
end

local function decode(line)
  local ok, obj = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
  return ok and type(obj) == 'table' and obj or nil
end

local function mode_from_config_options(opts)
  if type(opts) ~= 'table' then return nil end
  for _, o in ipairs(opts) do
    if type(o) == 'table' and (o.category == 'mode' or o.id == 'mode') and type(o.currentValue) == 'string' then
      return o.currentValue
    end
  end
end

local function step_acp(st, dir, obj)
  st.ended = false
  if dir == 'in' then
    if obj.method == 'session/prompt' and obj.id ~= nil then
      st.prompt_ids[tostring(obj.id)] = true
      st.state = 'busy'
    elseif obj.method == nil and obj.id ~= nil then
      st.pending[tostring(obj.id)] = nil
      if next(st.pending) == nil and st.state == 'waiting' then st.state = 'busy' end
    end
  else
    if obj.method == 'session/request_permission' and obj.id ~= nil then
      st.pending[tostring(obj.id)] = true
      st.state = 'waiting'
    elseif obj.method == 'session/update' and type(obj.params) == 'table' then
      local u = type(obj.params.update) == 'table' and obj.params.update or nil
      if u and u.sessionUpdate == 'tool_call_update' and u.name == 'ask_question' and u.status == 'pending' then
        st.state = 'waiting'
      elseif u and u.sessionUpdate == 'current_mode_update' and type(u.currentModeId) == 'string' then
        st.mode = u.currentModeId
      elseif u and u.sessionUpdate == 'config_option_update' then
        local m = mode_from_config_options(u.configOptions)
        if not m and u.configId == 'mode' and type(u.value) == 'string' then m = u.value end
        if m then st.mode = m end
      end
    elseif obj.method == nil and obj.id ~= nil then
      if type(obj.result) == 'table' then
        local m = mode_from_config_options(obj.result.configOptions)
        if not m and type(obj.result.modes) == 'table' and type(obj.result.modes.currentModeId) == 'string' then
          m = obj.result.modes.currentModeId
        end
        if m then st.mode = m end
      end
      local k = tostring(obj.id)
      if st.prompt_ids[k] then
        st.prompt_ids[k] = nil
        if next(st.prompt_ids) == nil then
          st.pending = {}
          st.state = 'idle'
          st.ended = true
        end
      end
    end
  end
end

---One line went in (`dir` 'in': Neovim to agent) or came out ('out': agent to Neovim).
---@param st table from `new`
---@param dir 'in'|'out'
---@param line string
---@return boolean changed the state word or mode changed
function M.step(st, dir, line)
  local obj = decode(line)
  if not obj then return false end
  local before, before_mode = st.state, st.mode
  if st.protocol == 'acp' then
    step_acp(st, dir, obj)
    return st.state ~= before or st.mode ~= before_mode
  end
  if dir == 'in' then
    if obj.type == 'user' then
      st.state = 'busy'
    elseif obj.type == 'control_response' then
      local r = type(obj.response) == 'table' and obj.response or {}
      if r.request_id ~= nil then st.pending[r.request_id] = nil end
      if next(st.pending) == nil and st.state == 'waiting' then st.state = 'busy' end
    end
  else
    if obj.type == 'control_request' and obj.request_id ~= nil then
      local sub = type(obj.request) == 'table' and obj.request.subtype or nil
      if sub == 'can_use_tool' then
        st.pending[obj.request_id] = true
        st.state = 'waiting'
      end
    elseif obj.type == 'result' then
      st.pending = {}
      st.state = 'idle'
    end
  end
  return st.state ~= before
end

---True when `line` (an 'out' line) ends a turn.
---@param line string
---@param st? table state from `new` (needed for ACP)
---@return boolean
function M.ends_turn(line, st)
  if st and st.protocol == 'acp' then return st.ended == true end
  local obj = decode(line)
  return obj ~= nil and obj.type == 'result'
end

return M
