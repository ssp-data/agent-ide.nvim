-- What a session did, prompt by prompt, for the queue panel's timeline: per prompt you sent, the
-- files it changed, the docs and the plan it wrote, the commits it made, the commands that
-- failed, the pages it looked up, and the first line of its last answer. Only what explains what
-- was done or produced: reads, searches and shell commands that worked are left out (the
-- transcript keeps everything). From the session's events; nothing asks the model. Pure.
local M = {}

local function str(v) return type(v) == 'string' and v or nil end

-- Lines of a text as an editor counts them: `a\nb` and `a\nb\n` are 2, `` is 0.
local function line_count(s)
  s = str(s) or ''
  if s == '' then return 0 end
  local _, n = s:gsub('\n', '')
  return s:sub(-1) == '\n' and n or n + 1
end

local function first_line(s)
  for line in (str(s) or ''):gmatch('[^\n]+') do
    local t = vim.trim(line)
    if t ~= '' then return t end
  end
end

-- `cwd/a/b` → `a/b`; under home → `~/…`; else as it is.
local function label_path(path, cwd)
  if cwd and cwd ~= '' then
    local prefix = cwd:sub(-1) == '/' and cwd or cwd .. '/'
    if path:sub(1, #prefix) == prefix then return path:sub(#prefix + 1) end
  end
  return vim.fn.fnamemodify(path, ':~')
end

-- The lines a file-changing call adds and removes, by what it sent (not a git diff), and the
-- first line of the new text (where `gd` puts the cursor).
local function change_of(name, input, acp_kind)
  if name == 'Edit' or name == 'edit_file' or (acp_kind == 'edit' and (input.old_string or input.new_string or input.edits)) then
    if type(input.edits) == 'table' and #input.edits > 0 then
      local add, del, first = 0, 0, nil
      for _, e in ipairs(input.edits) do
        if type(e) == 'table' then
          add, del = add + line_count(e.new_string), del + line_count(e.old_string)
          first = first or first_line(e.new_string)
        end
      end
      return add, del, first
    end
    return line_count(input.new_string), line_count(input.old_string), first_line(input.new_string)
  elseif name == 'MultiEdit' then
    local add, del, first = 0, 0, nil
    for _, e in ipairs(type(input.edits) == 'table' and input.edits or {}) do
      if type(e) == 'table' then
        add, del = add + line_count(e.new_string), del + line_count(e.old_string)
        first = first or first_line(e.new_string)
      end
    end
    return add, del, first
  elseif name == 'Write' or name == 'write_file' then
    return line_count(input.content), 0, first_line(input.content)
  elseif name == 'NotebookEdit' then
    return line_count(input.new_source), 0, nil
  end
  return 0, 0, nil
end

local FILE_TOOLS = {
  Edit = 'file_path', MultiEdit = 'file_path', Write = 'file_path', NotebookEdit = 'notebook_path',
  edit_file = 'file_path', write_file = 'file_path',
}

local function new_summary() return { files = 0, add = 0, del = 0, docs = 0, commits = 0, failed = 0, web = 0 } end
local function new_counts() return { file = 0, doc = 0, plan = 0, commit = 0, failed = 0, web = 0 } end

---The timeline of `events`.
---@param events table[]
---@param opts { cwd?: string, time_of?: fun(ev: table): integer|nil }
---@return { entries: table[], summary: table, first_ts: integer|nil, last_ts: integer|nil }
function M.build(events, opts)
  opts = opts or {}
  local time_of = opts.time_of or function(ev) return ev.ts end
  local results = {}
  for _, ev in ipairs(events) do
    if ev.kind == 'tool_result' and ev.id ~= nil then results[ev.id] = ev end
  end
  local out = { entries = {}, summary = new_summary() }
  local seen = { file = {}, doc = {} } -- across entries: a file is counted once in the summary
  local entry, by_path, outcome
  local function close()
    if entry and outcome then entry.rows[#entry.rows + 1] = outcome end
    entry, by_path, outcome = nil, nil, nil
  end
  local function add_row(row)
    entry.rows[#entry.rows + 1] = row
    entry.counts[row.kind] = entry.counts[row.kind] + 1
  end

  for i, ev in ipairs(events) do
    local t = time_of(ev)
    if t then
      out.first_ts = out.first_ts or (ev.kind == 'prompt' and not ev.sidechain and t or nil)
      if not out.last_ts or t > out.last_ts then out.last_ts = t end
    end
    if ev.kind == 'prompt' and not ev.sidechain then
      close()
      entry = { event = i, text = str(ev.text) or '', ts = t, rows = {}, counts = new_counts() }
      by_path = {}
      out.entries[#out.entries + 1] = entry
    elseif entry and ev.kind == 'tool_call' and type(ev.input) == 'table' then
      local input, name = ev.input, ev.name
      local res = results[ev.id]
      local failed = res ~= nil and res.is_error == true
      local key = FILE_TOOLS[name] or (ev.acp_kind == 'edit' and 'file_path' or nil)
      if key and str(input[key]) and not failed then
        local path = input[key]
        local add, del, first = change_of(name, input, ev.acp_kind)
        local kind = ((name == 'Write' or name == 'write_file') and path:match('%.md$')) and 'doc' or 'file'
        local row = by_path[path]
        if row then
          row.add, row.del = row.add + add, row.del + del
          if kind == 'doc' and row.kind == 'file' then -- written as a whole after edits: a doc
            entry.counts.file, entry.counts.doc = entry.counts.file - 1, entry.counts.doc + 1
            row.kind, row.label = 'doc', vim.fs.basename(path)
          end
        else
          row = { kind = kind, event = i, path = path, add = add, del = del, first_line = first,
            label = kind == 'doc' and vim.fs.basename(path) or label_path(path, opts.cwd) }
          by_path[path] = row
          add_row(row)
        end
      elseif not ev.sidechain then
        if name == 'ExitPlanMode' then
          add_row({ kind = 'plan', event = i, label = 'plan: ' .. (first_line(input.plan) or '') })
        elseif name == 'Bash' or name == 'run_command' or ev.acp_kind == 'execute' then
          local command = str(input.command) or ''
          local hash, subject
          if res and not failed and command:find('git%s+commit') then
            hash, subject = (str(res.text) or ''):match('%[[^%]\n]- (%x%x%x%x%x%x%x+)%] ([^\n]*)')
          end
          if hash then
            add_row({ kind = 'commit', event = i, hash = hash, label = hash .. ' ' .. subject })
          elseif failed then
            add_row({ kind = 'failed', event = i, label = str(input.description) or first_line(command) or 'command' })
          end
        elseif (name == 'WebFetch' or ev.acp_kind == 'fetch') and str(input.url) then
          add_row({ kind = 'web', event = i, url = input.url, label = (input.url:gsub('^%a[%w+.-]*://', '')) })
        elseif (name == 'WebSearch' or name == 'search_web' or ev.acp_kind == 'search') and str(input.query) then
          add_row({ kind = 'web', event = i, label = input.query })
        end
      end
    elseif entry and ev.kind == 'text' and not ev.sidechain then
      local line = first_line(ev.text)
      if line then outcome = { kind = 'outcome', event = i, label = line } end
    end
    -- the prompt's last moment: how long its turn took
    if entry and t and (not entry.ended or t > entry.ended) then entry.ended = t end
  end
  close()

  local sum = out.summary
  for _, e in ipairs(out.entries) do
    for _, r in ipairs(e.rows) do
      if r.kind == 'file' or r.kind == 'doc' then
        local set = seen[r.kind]
        if not set[r.path] then
          set[r.path] = true
          if r.kind == 'file' then sum.files = sum.files + 1 else sum.docs = sum.docs + 1 end
        end
        if r.kind == 'file' then sum.add, sum.del = sum.add + r.add, sum.del + r.del end
      elseif r.kind == 'commit' then sum.commits = sum.commits + 1
      elseif r.kind == 'failed' then sum.failed = sum.failed + 1
      elseif r.kind == 'web' then sum.web = sum.web + 1 end
    end
  end
  return out
end

---The timeline of session `s`, built again only when its events changed (their count, or the
---last one: the running turn may replace it). The panel redraws every second while a turn runs.
---@param s table Session
function M.cached(s)
  local events = s.events or {}
  local c = s._timeline
  if c and c.n == #events and c.last == events[#events] then return c.value end
  local time_of = s.time_of and function(ev) return s:time_of(ev) end or nil
  local value = M.build(events, { cwd = s.cwd, time_of = time_of })
  s._timeline = { n = #events, last = events[#events], value = value }
  return value
end

return M
