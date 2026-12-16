-- What the drawer shows about sessions, apart from its window: the state of a session, its
-- state word (what a waiting one waits for, why one failed, where it runs), new sessions
-- no scan has listed yet, and which sessions go into a project's `Hidden (n)` group.
local live = require('agent-ide.live')
local session = require('agent-ide.session')

local M = {}

-- Sessions started from "+ New session" that no scan has listed yet: id -> { key, activity, n }
local unsaved = {}
local unsaved_n = 0 -- order of `add_unsaved` calls (activity has whole seconds only)

---Remember a session started from "+ New session" in project `key` until a scan lists it.
---@param id string
---@param key string project key
function M.add_unsaved(id, key)
  unsaved_n = unsaved_n + 1
  unsaved[id] = { key = key, activity = os.time(), n = unsaved_n }
end

---State shown for a session: its Session's state when this Neovim has one that is not
---parked, else the live state (another Claude, e.g. in a tmux pane).
---@param id string
---@return string
function M.state_of(id)
  local s = session.get(id)
  if s and s.state ~= 'parked' then return s.state end
  -- a keeper of this plugin holds its Claude (busy, waiting or idle in the background)
  local k = require('agent-ide.keeper').info(id)
  if k and (k.state == 'busy' or k.state == 'waiting' or k.state == 'idle') then return k.state end
  -- the live list may still show the process we just stopped until its next poll
  local e = live.get()[id]
  if s and e and s.pid ~= nil and e.pid == s.pid then return 'parked' end
  return live.state_of(live.get(), id)
end

local function first_line(text) return (text or ''):match('^%s*([^\r\n]*)') end

---Pids of the sessions running in another Claude (their tmux panes label the drawer rows).
---@return integer[]
function M.elsewhere_pids()
  local pids = {}
  local kept = require('agent-ide.keeper').claude_pids()
  for id, e in pairs(live.get()) do
    local s = session.get(id)
    if e.pid and not kept[e.pid] and (not s or s:_elsewhere()) then pids[#pids + 1] = e.pid end
  end
  table.sort(pids)
  return pids
end

local FAIL_REASON_MAX = 20

-- First line of the last error event of `s`, at most 20 characters.
local function fail_reason(s)
  for i = #s.events, 1, -1 do
    local ev = s.events[i]
    if ev.kind == 'meta' and ev.label == 'error' then
      local r = vim.trim(first_line(ev.text))
      if r == '' then return nil end
      return require('agent-ide.ui.layout').truncate(r, FAIL_REASON_MAX)
    end
  end
end

local WAIT_WORD = { AskUserQuestion = 'question', ask_question = 'question', ExitPlanMode = 'plan to approve' }

---The state word of a session's drawer row, `{ text, hl_group }`, or nil:
---waiting: `permission: <tool>`, `question`, `plan to approve` (another Claude: `input`);
---done: `done, unread`; failed: `failed[: reason]`; handed to native Claude: `native`;
---running in another Claude: `tmux <window>.<pane>` (pane known) or `elsewhere`.
---@param id string
---@param state string as shown (see `state_of`)
---@return table|nil
function M.note_of(id, state)
  local s = session.get(id)
  local handoff = package.loaded['agent-ide.ui.handoff']
  if s and handoff and handoff.away(s) then return { 'native', 'AgentIdeAge' } end
  -- held by a keeper, not attached here: it needs you, or it runs in the background
  if require('agent-ide.keeper').info(id) and not (s and s:_alive()) then
    if state == 'waiting' then return { 'input', 'AgentIdeWaiting' } end
    if state == 'busy' or state == 'idle' then return { 'background', 'AgentIdeAge' } end
  end
  local e = live.get()[id]
  local elsewhere = e ~= nil and (s == nil or s:_elsewhere())
  if state == 'waiting' then
    local p = not elsewhere and s and s.state == 'waiting' and s.pending_permissions[1]
    if not p then return { 'input', 'AgentIdeWaiting' } end
    local tool = tostring(p.tool_name)
    return { WAIT_WORD[tool] or ('permission: ' .. tool), 'AgentIdeWaiting' }
  elseif state == 'done' then
    return { 'done, unread', 'AgentIdeDone' }
  elseif state == 'failed' then
    local r = s and fail_reason(s)
    return { r and ('failed: ' .. r) or 'failed', 'AgentIdeFailed' }
  elseif elsewhere and (state == 'busy' or state == 'idle') then
    local pane = e.pid and require('agent-ide.tmux').pane_label(e.pid)
    return { pane and ('tmux ' .. pane) or 'elsewhere', 'AgentIdeAge' }
  end
end

---Projects with the unsaved new sessions (once they have a prompt) added to their project.
---A session a scan lists is dropped from `unsaved`, so it never shows twice.
---@param projects table[]
---@return table[]
function M.with_unsaved(projects)
  if next(unsaved) == nil then return projects end
  local listed = {}
  for _, p in ipairs(projects) do
    for _, m in ipairs(p.sessions) do listed[m.id] = true end
  end
  for _, id in ipairs(vim.tbl_keys(unsaved)) do
    if listed[id] or not session.get(id) then unsaved[id] = nil end
  end
  local out = {}
  for i, p in ipairs(projects) do
    local extra = {}
    for id, u in pairs(unsaved) do
      local s = session.get(id)
      if u.key == p.key and #s.events > 0 then
        local title = s.title
        if not title then
          for _, ev in ipairs(s.events) do
            if ev.kind == 'prompt' then title = first_line(ev.text); break end
          end
        end
        extra[#extra + 1] = {
          id = id, cwd = s.cwd, agent = s.agent, agent_session_id = s.agent_session_id,
          title = title or 'new session', activity = u.activity,
        }
      end
    end
    if #extra == 0 then
      out[i] = p
    else
      table.sort(extra, function(a, b)
        if a.activity ~= b.activity then return a.activity > b.activity end
        return a.id < b.id
      end)
      out[i] = setmetatable({ sessions = vim.list_extend(extra, p.sessions) }, { __index = p })
    end
  end
  return out
end

local added = {} -- folders added with `A` (ui/drawer_folder.lua): project key -> project

---Show project `p` (a folder added with `A`) until a scan lists a project with its key.
---@param p table project, as drawer_folder.project_of makes it
function M.add_folder(p) added[p.key] = p end

---Projects with the added folders that no scan lists yet in front (newest first), empty.
---@param projects table[]
---@return table[]
function M.with_added(projects)
  if next(added) == nil then return projects end
  for _, p in ipairs(projects) do added[p.key] = nil end
  local extra = vim.tbl_values(added)
  if #extra == 0 then return projects end
  table.sort(extra, function(a, b)
    if a.activity ~= b.activity then return a.activity > b.activity end
    return a.key < b.key
  end)
  return vim.list_extend(extra, projects)
end

---Projects in scope (see scope.lua): all of them without `sp`; else the one project keyed
---`sp.key`, or, when no session of it is listed yet (a fresh repository), an empty one made from
---`sp`, so "+ New session" is there.
---@param projects table[]
---@param sp? { key: string, name?: string, root?: string, is_git?: boolean } the scoped project
---@return table[]
function M.in_scope(projects, sp)
  if not sp then return projects end
  for _, p in ipairs(projects) do
    if p.key == sp.key then return { p } end
  end
  return { { key = sp.key, name = sp.name or sp.key:match('([^/]*)$'), root = sp.root, is_git = sp.is_git == true,
    missing = vim.uv.fs_stat(sp.key) == nil, activity = 0, sessions = {} } }
end

-- States in which a session of another project is counted on the drawer's last line.
local NEEDS = { waiting = true, done = true, failed = true }

---Sessions outside the scoped project that need the user: those alive in this Neovim (waiting,
---done unread, failed) and those waiting for input in another Claude (the current live map).
---@param matches fun(s: table): boolean in scope
---@return integer
function M.others_needing(matches)
  local n, mine = 0, {}
  for _, s in ipairs(session.all()) do
    mine[s.id] = s.state ~= 'parked' or nil
    if NEEDS[s.state] and not matches(s) then n = n + 1 end
  end
  for id, e in pairs(require('agent-ide.live').fresh()) do
    if not mine[id] and e.status == 'waiting' and not matches(e) then n = n + 1 end
  end
  return n
end

---The newest session started from "+ New session" in project `key` that has sent nothing yet
---(no prompt, no process): pressing the row again shows it, with its draft. Nil when none.
---@param key string project key
---@return table|nil Session
function M.unsent_new(key, agent)
  local want = agent or require('agent-ide.agents').default()
  local best, best_n
  for id, u in pairs(unsaved) do
    local s = session.get(id)
    if u.key == key and s and (s.agent or 'claude') == want and not s.sent_before and #s.events == 0 and not s:_alive()
      and (not best_n or u.n > best_n) then
      best, best_n = s, u.n
    end
  end
  return best
end

-- States in which a hidden session counts as visible: hiding never swallows an ask or a result.
local ATTENTION = { waiting = true, busy = true, done = true, failed = true }

---Projects with their hidden sessions (`is_hidden`) moved from `sessions` to `hidden`, unless
---they need attention (waiting, busy, done, failed: then they stay among the visible ones).
---A project's activity and order follow its visible sessions; one with only hidden sessions
---shows the age of the newest of them and sorts after every project with a visible one.
---@param projects table[]
---@param is_hidden fun(id: string): boolean
---@param state_of fun(id: string): string
---@return table[]
function M.with_hidden(projects, is_hidden, state_of)
  local out, touched = {}, false
  for i, p in ipairs(projects) do
    local shown, hidden = {}, {}
    for _, s in ipairs(p.sessions) do
      if is_hidden(s.id) and not ATTENTION[state_of(s.id)] then hidden[#hidden + 1] = s else shown[#shown + 1] = s end
    end
    if #hidden == 0 then
      out[i] = { p = p, n = i, activity = p.activity }
    else
      touched = true
      local newest, all = 0, 0
      for _, s in ipairs(shown) do newest = math.max(newest, s.activity or 0) end
      for _, s in ipairs(hidden) do all = math.max(all, s.activity or 0) end
      local only = #shown == 0
      out[i] = { n = i, only = only, activity = only and all or newest,
        p = setmetatable({ sessions = shown, hidden = hidden, activity = only and all or newest }, { __index = p }) }
    end
  end
  if not touched then return projects end
  table.sort(out, function(a, b)
    if (a.only or false) ~= (b.only or false) then return not a.only end
    if a.activity ~= b.activity then return a.activity > b.activity end
    return a.n < b.n
  end)
  return vim.tbl_map(function(o) return o.p end, out)
end

---The session `offset` steps (1: next, -1: previous) from `id` in `sessions` (the drawer's
---order), wrapping around; sessions hidden by `is_hidden` are skipped, the one of `id` never.
---Nil when `id` is not listed or no other session remains.
---@param sessions table[] SessionMeta
---@param id string
---@param offset integer
---@param is_hidden? fun(id: string): boolean
---@return table|nil SessionMeta
function M.neighbor(sessions, id, offset, is_hidden)
  local list, at = {}, nil
  for _, m in ipairs(sessions) do
    if m.id == id or not (is_hidden and is_hidden(m.id)) then
      list[#list + 1] = m
      if m.id == id then at = #list end
    end
  end
  if not at or #list < 2 then return nil end
  return list[(at - 1 + offset) % #list + 1]
end

return M
