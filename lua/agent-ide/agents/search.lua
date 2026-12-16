-- Search over ACP session logs (`agents/log.lua`): titles, prompts, answers, and tool calls,
-- using `search/match.lua`. Results match the helper's hit shape and merge cleanly into
-- `index/search.lua` for both the helper and Lua backends.
local log_mod = require('agent-ide.agents.log')
local match = require('agent-ide.search.match')
local render = require('agent-ide.transcript.render')

local M = {}

local DEFAULT_KINDS = { title = true, prompt = true, answer = true }
local KIND_RANK = { title = 0, prompt = 1, answer = 2, tool = 3, project = 4 }
local QUALITY = { substring = 1, prefix = 2, recent = 3 }

local cache = {} -- path -> { key, header, chunks, events }

local function in_scope(m, scope)
  if type(scope) ~= 'table' then return true end
  if scope.session then return m.id == scope.session end
  if scope.project then return vim.tbl_contains(scope.sessions or {}, m.id) end
  return true
end

local function project_of(m, projects)
  if not m.cwd then return '?' end
  return (projects and projects[m.cwd]) or m.cwd:match('([^/]*)$') or '?'
end

local function parse_doc(path, key)
  local hit = cache[path]
  if hit and hit.key == key then return hit end
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then return nil end
  local header, events = log_mod.parse(table.concat(lines, '\n'))
  local chunks = {}
  for i, ev in ipairs(events) do
    if not ev.sidechain then
      local kind, text
      if ev.kind == 'prompt' and type(ev.text) == 'string' and ev.text:find('%S') then
        kind, text = 'prompt', ev.text
      elseif ev.kind == 'text' and type(ev.text) == 'string' and ev.text:find('%S') then
        kind, text = 'answer', ev.text
      elseif ev.kind == 'tool_call' then
        local sum = render.tool_parts(ev.name or '?', ev.input)
        kind, text = 'tool', tostring(ev.name or '?') .. ': ' .. tostring(sum or '')
      end
      if kind and text then
        local cap_t, cut = match.cap(text, match.TEXT_CAP)
        chunks[#chunks + 1] = { kind = kind, event = i, ts = ev.ts, text = cap_t, cut = cut, p = match.prepare(cap_t) }
      end
    end
  end
  local doc = { key = key, header = header, chunks = chunks, events = events }
  cache[path] = doc
  return doc
end

---True when `path` is an ACP session log under `agents/log.lua`'s folder.
---@param path string|nil
---@return boolean
function M.is_log_path(path)
  if type(path) ~= 'string' then return false end
  local dir = log_mod.dir()
  return vim.startswith(path, dir .. '/')
end

---The turn holding 1-based `event` in ACP log `path`: `cb(first, events)`.
---@param path string
---@param event integer
---@param cb fun(first: integer|nil, events: table[]|nil)
function M.context(path, event, cb)
  vim.uv.fs_stat(path, vim.schedule_wrap(function(_, st)
    if not st then return cb(nil, nil) end
    local doc = parse_doc(path, st.mtime.sec .. ':' .. st.size)
    local events = doc and doc.events or {}
    if event < 1 or event > #events then return cb(nil, nil) end
    local first = 1
    for i = event, 1, -1 do
      if render.starts_turn(events[i]) then first = i; break end
    end
    local last = #events
    for i = event + 1, #events do
      if render.starts_turn(events[i]) then last = i - 1; break end
    end
    cb(first, vim.list_slice(events, first, last))
  end))
end

---Search all ACP session logs; `cb(hits)` asynchronously.
---@param params table
---@param cb fun(hits: table[], sessions_count: integer)
function M.search(params, cb)
  if not vim.uv.fs_stat(log_mod.dir()) then return cb({}, 0) end
  log_mod.scan(function(metas)
    if #metas == 0 then return cb({}, 0) end
    local words = match.words(params.query)
    local empty = #words == 0
    local kinds = {}
    for _, k in ipairs(params.kinds or {}) do kinds[k] = true end
    if next(kinds) == nil then kinds = DEFAULT_KINDS end
    local projects = params.projects or {}
    local hits = {}
    local function push(m, kind, item, quality, text)
      local at = 1
      for _, w in ipairs(words) do
        local s = match.exact(item and item.p or match.prepare(text), w)
        if s then at = s; break end
      end
      if empty then at = text:find('%S') or 1 end
      local snippet, positions = match.snippet(text, at, words)
      hits[#hits + 1] = {
        session = m.id, agent = m.agent, agent_session_id = m.agent_session_id,
        path = m.path, cwd = m.cwd, project = project_of(m, projects),
        title = m.title, kind = kind, event = item and item.event or nil,
        ts = item and item.ts or m.activity, snippet = snippet, positions = positions,
        match = quality, score = 0,
      }
    end
    for _, m in ipairs(metas) do
      if in_scope(m, params.scope) then
        local project = project_of(m, projects)
        if kinds.title then
          local q, via = 'recent', false
          if not empty then q, via = match.match(match.prepare(m.title), words, project) end
          if q then push(m, via and 'project' or 'title', nil, q, m.title) end
        end
        if kinds.prompt or kinds.answer or kinds.tool then
          local doc = parse_doc(m.path, (m.mtime or 0) .. ':' .. (m.size or 0))
          for _, c in ipairs(doc and doc.chunks or {}) do
            if kinds[c.kind] then
              local q = empty and 'recent' or match.match(c.p, words)
              if q then push(m, c.kind, c, q, c.text) end
            end
          end
        end
      end
    end
    table.sort(hits, function(a, b)
      local ta, tb = a.ts or 0, b.ts or 0
      if empty then
        if ta ~= tb then return ta > tb end
        if a.kind ~= b.kind then return (KIND_RANK[a.kind] or 9) < (KIND_RANK[b.kind] or 9) end
      else
        if a.kind ~= b.kind then return (KIND_RANK[a.kind] or 9) < (KIND_RANK[b.kind] or 9) end
        if a.match ~= b.match then return (QUALITY[a.match] or 0) > (QUALITY[b.match] or 0) end
        if ta ~= tb then return ta > tb end
      end
      return tostring(a.session) < tostring(b.session)
    end)
    cb(hits, #metas)
  end)
end

---Merge ACP hits into a primary search result, respecting `limit` and sort order.
---@param res table
---@param acp_hits table[]
---@param acp_sessions integer
---@param params table
---@return table
function M.merge(res, acp_hits, acp_sessions, params)
  if not acp_hits or #acp_hits == 0 then return res end
  local empty = #match.words(params.query) == 0
  local merged = vim.list_extend(vim.list_slice(res.hits or {}), acp_hits)
  table.sort(merged, function(a, b)
    local ta, tb = a.ts or 0, b.ts or 0
    if empty then
      if ta ~= tb then return ta > tb end
      return (KIND_RANK[a.kind] or 9) < (KIND_RANK[b.kind] or 9)
    end
    if a.kind ~= b.kind then return (KIND_RANK[a.kind] or 9) < (KIND_RANK[b.kind] or 9) end
    local qa, qb = QUALITY[a.match] or 2, QUALITY[b.match] or 2
    if qa ~= qb then return qa > qb end
    if (a.score or 0) ~= (b.score or 0) then return (a.score or 0) > (b.score or 0) end
    return ta > tb
  end)
  local limit = math.max(1, math.min(params.limit or 50, 500))
  if #merged > limit then merged = vim.list_slice(merged, 1, limit) end
  res.hits = merged
  res.total = (res.total or #(res.hits or {})) + #acp_hits
  res.sessions = (res.sessions or 0) + (acp_sessions or 0)
  return res
end

function M._reset() cache = {} end

return M
