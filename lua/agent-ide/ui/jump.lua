-- Jumps between sessions across projects: `]a` / `[a` step through the active sessions (every
-- one not parked, in the drawer's order with all projects, whatever the scope), and
-- `<leader>a;` goes back to the session you were in last, like tmux's last-session.
local api = vim.api

local M = {}

local HISTORY_MAX = 20
local history = {} -- session ids, the chat focused last first

local function notify(msg) vim.notify('Agent-IDE: ' .. msg, vim.log.levels.INFO) end
local function chat() return require('agent-ide.ui.chat') end
local function drawer() return require('agent-ide.ui.drawer') end

---Remember that the chat of session `id` was opened or entered.
---@param id string
function M.touch(id)
  if history[1] == id then return end
  for i = #history, 1, -1 do
    if history[i] == id then table.remove(history, i) end
  end
  table.insert(history, 1, id)
  history[HISTORY_MAX + 1] = nil
end

---The session to go back to: the most recent one other than `current` for which `valid(id)` holds.
---@param current? string id of the chat shown now (nil: not in a chat)
---@param valid fun(id: string): boolean
---@return string|nil
function M.recent(current, valid)
  for _, id in ipairs(history) do
    if id ~= current and valid(id) then return id end
  end
end

---Active sessions in the drawer's order (projects as listed, sessions as listed under each):
---those whose state is not `parked`, hidden ones skipped. Pure.
---@param projects table[]
---@param state_of fun(id: string): string
---@param is_hidden? fun(id: string): boolean
---@return { m: table, p: table }[]
function M.active(projects, state_of, is_hidden)
  local out = {}
  for _, p in ipairs(projects) do
    for _, m in ipairs(p.sessions or {}) do
      if not (is_hidden and is_hidden(m.id)) and state_of(m.id) ~= 'parked' then out[#out + 1] = { m = m, p = p } end
    end
  end
  return out
end

---The entry `offset` steps from session `id` in `list`, wrapping; from a session not in the list
---the first (forward) or the last (backward). Nil when there is nowhere else to go. Pure.
---@param list { m: table }[]
---@param id? string
---@param offset integer
---@return table|nil
function M.step(list, id, offset)
  local at
  for i, e in ipairs(list) do
    if e.m.id == id then at = i break end
  end
  if not at then
    if #list == 0 then return nil end
    return offset > 0 and list[1] or list[#list]
  end
  if #list < 2 then return nil end
  return list[(at - 1 + offset) % #list + 1]
end

-- The drawer's projects with every project, whatever the scope (as the drawer would show them
-- in scope all: new sessions added, your names applied).
local function all_projects()
  local model = require('agent-ide.ui.drawer_model')
  return require('agent-ide.names').with(model.with_unsaved(model.with_added(drawer().state().projects or {})))
end

---`]a` / `[a`: open the next / previous active session of any project, from session `from`
---(nil: the first or the last). The focus stays where it was; the drawer's cursor follows.
---@param from? table Session
---@param offset integer
function M.step_active(from, offset)
  local state_of, hidden = require('agent-ide.ui.drawer_model').state_of, require('agent-ide.hidden').is
  -- a hidden session the drawer lists among the normal rows while it is not idle counts here too
  local function is_hidden(id) return hidden(id) and state_of(id) == 'idle' end
  local list = M.active(all_projects(), state_of, is_hidden)
  local e = M.step(list, from and from.id, offset)
  if not e then return notify(#list == 0 and 'no active session' or 'no other active session') end
  chat().open_row(e.m, e.p)
end

-- The Agents tab, opened when it is not.
local function to_agents_tab()
  local tab = drawer().state().tab
  if not (tab and api.nvim_tabpage_is_valid(tab)) then
    require('agent-ide').toggle()
  elseif api.nvim_get_current_tabpage() ~= tab then
    api.nvim_set_current_tabpage(tab)
  end
end

---`<leader>a;`: from a chat, the session you were in before it; from anywhere else (a file),
---the session you were in last. Its chat opens in the Agents tab with the prompt focused.
function M.back()
  local session = require('agent-ide.session')
  local cur = chat().current()
  local id = M.recent(cur and cur.id, function(x) return session.get(x) ~= nil end)
  if not id then return notify(cur and 'no other recent session' or 'no recent session') end
  local s = session.get(id)
  to_agents_tab()
  local p = chat().project_of(s)
  chat().open(s, p)
  drawer().reveal(s.id, p.key)
end

---History, most recent first (tests).
function M._history() return history end

---Forget the history (tests).
function M._reset() history = {} end

return M
