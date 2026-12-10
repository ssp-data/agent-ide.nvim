-- The queue panel of a chat: a narrow window left of the transcript listing the prompt Claude
-- works on (with what it produced so far) and the ones queued behind it, numbered, then the
-- timeline of the prompts sent, each with its time and what it produced (ui/queue_timeline.lua).
-- `Q` in the chat shows or hides it; it follows the chat to another session and redraws as the
-- session changes. In the panel: <CR> on a prompt puts the transcript cursor on it, on a queued
-- one focuses the prompt; `x` takes a queued prompt out of the queue, back into the prompt
-- buffer; `e`, `dd`, `J` and `K` edit, delete and move queued prompts (ui/queue_edit.lua); the
-- timeline's fold and jump keys are in ui/queue_keys.lua; `q` closes.
local api = vim.api

local M = {}

M.WIDTH = 36
-- the transcript's width left beside a panel that opens by itself (`queue.open`)
M.MIN_TRANSCRIPT = 80

local ns = api.nvim_create_namespace('agent-ide.queue')
local Q = { win = nil, buf = nil, s = nil, rows = {}, folds = {} }
local augroup

local function valid_win(w) return w ~= nil and api.nvim_win_is_valid(w) end

local function chat() return require('agent-ide.ui.chat') end

local function first_line(text)
  local l = tostring(text or ''):match('^%s*([^\r\n]*)')
  return l ~= '' and l or '(empty)'
end

---The event of the prompt Claude works on now, nil when none.
---@param s table Session
---@return integer|nil
function M.running(s)
  return (s.state == 'busy' or s.state == 'waiting') and s.turn_start <= #s.events
    and s.events[s.turn_start] and s.events[s.turn_start].kind == 'prompt' and s.turn_start or nil
end

---Rows of the panel for session `s` and `width` columns: lines, highlights and, per line, what
---it stands for ({ kind = 'sent'|'running'|'queued', event = i | n = k }, a timeline row's
---`{ kind = 'tl', row, entry }`, `tl_header`, `tl_earlier`, or an agent's `{ kind = 'agent', id }`).
---The running and queued prompts come first, then the timeline of the prompts sent
---(ui/queue_timeline.lua) with `view`'s folds (all open by default). With `activity`
---(`{ now, large }`), the session's size and its turn's agents follow (ui/queue_activity.lua). Pure.
---@param s table Session
---@param width integer
---@param icons table
---@param activity? { now: integer, large: integer|false|nil }
---@param view? { folds?: table, height?: integer, clock?: integer }
---@return { lines: string[], hl: table[], rows: table[] }
function M.layout(s, width, icons, activity, view)
  view = view or {}
  local truncate = require('agent-ide.ui.layout').truncate
  local out = { lines = {}, hl = {}, rows = {} }
  local function add(text, group, row, prefix, prefix_group)
    local n = #out.lines + 1
    local label = truncate(first_line(text), math.max(4, width - vim.fn.strdisplaywidth(prefix) - 1))
    out.lines[n] = prefix .. label
    if prefix_group and prefix ~= '' then out.hl[#out.hl + 1] = { line = n, col_start = 0, col_end = #prefix, group = prefix_group } end
    if group then out.hl[#out.hl + 1] = { line = n, col_start = #prefix, col_end = #out.lines[n], group = group } end
    out.rows[n] = row
  end
  -- a line already fitted to the width, with highlight spans ({ col_start, col_end, group })
  local function add_line(text, group, row, spans)
    local n = #out.lines + 1
    out.lines[n] = truncate(text, width - 1)
    if group then out.hl[#out.hl + 1] = { line = n, col_start = 0, col_end = #out.lines[n], group = group } end
    for _, sp in ipairs(spans or {}) do
      if sp[1] < #out.lines[n] then
        out.hl[#out.hl + 1] = { line = n, col_start = sp[1], col_end = math.min(sp[2], #out.lines[n]), group = sp[3] }
      end
    end
    out.rows[n] = row
  end
  local running = M.running(s)
  local tl = require('agent-ide.session.timeline').cached(s)
  local qt = require('agent-ide.ui.queue_timeline')
  local n = #s.queue
  add(('Queue · %d waiting'):format(n), 'AgentIdeSection', nil, '', nil)
  if running then
    local waiting = s.state == 'waiting'
    add(s.events[running].text, nil, { kind = 'running', event = running },
      (waiting and (icons.waiting or '●') or (icons.busy or '◐')) .. ' ', waiting and 'AgentIdeWaiting' or 'AgentIdeBusy')
    -- what the running turn produced so far
    for _, e in ipairs(tl.entries) do
      if e.event == running then qt.rows(add_line, e, '  ', width) end
    end
  end
  for k, text in ipairs(s.queue) do
    add(text, nil, { kind = 'queued', n = k }, ('%d. '):format(k), 'AgentIdeSection')
  end
  if #out.lines == 1 and #tl.entries == 0 then add('nothing sent yet', 'AgentIdeAge', nil, '', nil) end
  qt.append(add_line, tl, width, { running = running, height = view.height, clock = view.clock or os.time(),
    folds = view.folds or { open = true, prompts = {} } })
  if activity then
    require('agent-ide.ui.queue_activity').append(out, s, width,
      { icons = icons, now = activity.now, large = activity.large })
  end
  return out
end

-- The timeline's folds of the panel's session: its prompts (per session, in memory) and the
-- section, open or closed everywhere (prefs.json).
local function folds()
  local id = Q.s and Q.s.id or ''
  local f = Q.folds[id]
  if not f then
    f = { prompts = {}, all = false }
    Q.folds[id] = f
  end
  f.open = require('agent-ide.prefs').get('timeline') ~= false
  local n = (require('agent-ide.config').get().queue or {}).open_prompts
  f.newest = type(n) == 'number' and n or 5
  return f
end

local function render()
  if not (Q.s and Q.buf and api.nvim_buf_is_valid(Q.buf)) then return end
  local width = valid_win(Q.win) and api.nvim_win_get_width(Q.win) or M.WIDTH
  local cfg = require('agent-ide.config').get()
  local large = (cfg.context or {}).large
  local height = valid_win(Q.win) and api.nvim_win_get_height(Q.win) or nil
  local l = M.layout(Q.s, width, cfg.icons or {}, { now = vim.uv.now(), large = large },
    { folds = folds(), height = height, clock = os.time() })
  vim.bo[Q.buf].modifiable = true
  api.nvim_buf_set_lines(Q.buf, 0, -1, false, l.lines)
  vim.bo[Q.buf].modifiable = false
  api.nvim_buf_clear_namespace(Q.buf, ns, 0, -1)
  for _, h in ipairs(l.hl) do
    api.nvim_buf_set_extmark(Q.buf, ns, h.line - 1, h.col_start, { end_col = h.col_end, hl_group = h.group })
  end
  Q.rows = l.rows
end

local function row_at_cursor()
  if not valid_win(Q.win) then return nil end
  return Q.rows[api.nvim_win_get_cursor(Q.win)[1]]
end

-- The transcript cursor on event `event` of the panel's session; with `stay` (preview) the
-- transcript only shows it, the cursor stays in the panel.
local function jump(event, stay)
  local s = Q.s
  local line = s and event and require('agent-ide.transcript.locate').line(s.events, event)
  local twin = chat()._windows().transcript
  if not line or not valid_win(twin) then return end
  api.nvim_win_call(twin, function()
    pcall(api.nvim_win_set_cursor, twin, { math.min(line, api.nvim_buf_line_count(api.nvim_win_get_buf(twin))), 0 })
    vim.cmd('normal! zv')
    if stay then vim.cmd('normal! zt') end
  end)
  if not stay then api.nvim_set_current_win(twin) end
end

-- ]] / [[: the cursor to the next or previous prompt.
local function step_prompt(by)
  if not (valid_win(Q.win) and Q.buf) then return end
  local line = require('agent-ide.ui.queue_keys').step_prompt(Q.rows, api.nvim_win_get_cursor(Q.win)[1], by,
    api.nvim_buf_line_count(Q.buf))
  if line then api.nvim_win_set_cursor(Q.win, { line, 0 }) end
end

local function qkeys() return require('agent-ide.ui.queue_keys') end

-- What the timeline keys work with (ui/queue_keys.lua).
local function key_ctx()
  local c = { s = Q.s, folds = folds(), tl = require('agent-ide.session.timeline').cached(Q.s),
    running = M.running(Q.s), jump = jump, twin = chat()._windows().transcript }
  c.fold = function(row)
    qkeys().fold(c, row, 'toggle')
    render()
  end
  return c
end

-- za, zo, zc: fold the section or a prompt; a prompt closed from a row under it keeps the cursor
-- on the prompt.
local function fold(how)
  if not Q.s then return end
  local back = qkeys().fold(key_ctx(), row_at_cursor(), how)
  render()
  if back and valid_win(Q.win) then
    for line, row in pairs(Q.rows) do
      if row.kind == 'sent' and row.event == back then pcall(api.nvim_win_set_cursor, Q.win, { line, 0 }) end
    end
  end
end

-- <CR>: a sent or running prompt: the transcript cursor goes to it; a queued one: the prompt; a
-- timeline row: its file's full diff, its doc, its commit, its call (ui/queue_keys.lua).
local function open_row()
  local row = row_at_cursor()
  if not row then return end
  local s = Q.s
  if row.kind == 'queued' then return chat().focus_prompt(s, false) end
  if qkeys().open(key_ctx(), row) then return end
  local event = row.event
  if row.kind == 'agent' then -- the Agent call that started it
    for i, ev in ipairs(s.events) do
      if ev.kind == 'tool_call' and ev.id == row.id then event = i; break end
    end
    if not event then return end
  end
  jump(event)
end

-- x: a queued prompt leaves the queue and goes back into the prompt buffer, above the draft.
local function unqueue()
  local row = row_at_cursor()
  if not row or row.kind ~= 'queued' then return end
  local s = Q.s
  local text = table.remove(s.queue, row.n)
  if not text then return end
  local _, pbuf = chat().buffers(s)
  if pbuf then
    require('agent-ide.ui.prompt').restore(pbuf, { text })
  else
    vim.fn.setreg('"', text)
    vim.notify('Agent-IDE: the prompt has no buffer; the text is in the unnamed register', vim.log.levels.INFO)
  end
  s:_emit('meta')
end

-- e, dd, J, K on a queued row (ui/queue_edit.lua); the cursor stays on the prompt it moved.
local function queued_row()
  local row = row_at_cursor()
  if row and row.kind == 'queued' then return row.n end
end

local function edit_row()
  local n = queued_row()
  if n then require('agent-ide.ui.queue_edit').edit(Q.s, n, chat()._windows().transcript) end
end

local function delete_row()
  local n = queued_row()
  if n then require('agent-ide.ui.queue_edit').delete(Q.s, n) end
end

local function move_row(by)
  local n = queued_row()
  local to = n and require('agent-ide.ui.queue_edit').move(Q.s, n, by)
  if to and valid_win(Q.win) then
    for line, row in pairs(Q.rows) do
      if row.kind == 'queued' and row.n == to then pcall(api.nvim_win_set_cursor, Q.win, { line, 0 }) end
    end
  end
end

local function help()
  local keys = require('agent-ide.util.keys')
  local rows = {
    { key = '<CR>', desc = 'prompt: go to it in the transcript; queued: focus the prompt; agent: its call; timeline: a file\'s full diff, a doc, a commit\'s full diff, else its call' },
    { key = 'x', desc = 'queued prompt: take it out of the queue, back into the prompt buffer' },
    { key = 'e', desc = 'queued prompt: edit it in a buffer; :w puts it back in the queue' },
    { key = 'dd', desc = 'queued prompt: delete it (the text goes to the unnamed register)' },
    { key = 'J / K', desc = 'queued prompt: move it down / up in the queue' },
  }
  for _, h in ipairs(qkeys().HELP) do
    local label = keys.label(keys.get('queue', h[1]))
    if label then rows[#rows + 1] = { key = label, desc = h[2] } end
  end
  rows[#rows + 1] = { key = 'q', desc = 'close the panel' }
  rows[#rows + 1] = { key = keys.label(require('agent-ide.ui.chat_keys').keys().queue) or 'Q', desc = 'close the panel (the same key shows it again from the chat or the drawer)' }
  require('agent-ide.ui.help').open('Agent-IDE queue', rows, { win = Q.win })
end

-- While the panel shows a running turn, its clock ticks once a second (no other work).
local clock
local function tick()
  local running = Q.s and valid_win(Q.win) and (Q.s.state == 'busy' or Q.s.state == 'waiting')
  if running and not clock then
    clock = vim.uv.new_timer()
    clock:start(1000, 1000, vim.schedule_wrap(function()
      if Q.s and valid_win(Q.win) and (Q.s.state == 'busy' or Q.s.state == 'waiting') then
        render()
      elseif clock then
        clock:stop(); clock:close(); clock = nil
      end
    end))
  end
end

local function on_session(s, what)
  if s == Q.s and (what == 'meta' or what == 'state' or what == 'events' or what == 'activity') then
    render()
    tick()
  end
end

local function ensure_buf(s)
  if Q.buf and api.nvim_buf_is_valid(Q.buf) then return Q.buf end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].filetype = 'agent-ide-queue'
  vim.bo[buf].modifiable = false
  local function map(lhs, fn, desc) vim.keymap.set('n', lhs, fn, { buffer = buf, nowait = true, silent = true, desc = 'Agent-IDE queue: ' .. desc }) end
  map('<CR>', open_row, 'go to the prompt')
  map('x', unqueue, 'take a queued prompt back')
  map('e', edit_row, 'edit a queued prompt')
  map('dd', delete_row, 'delete a queued prompt')
  map('J', function() move_row(1) end, 'move a queued prompt down')
  map('K', function() move_row(-1) end, 'move a queued prompt up')
  -- the timeline (config keys.queue)
  local keys = require('agent-ide.util.keys')
  local function each(name, fn, desc)
    for _, lhs in ipairs(keys.get('queue', name)) do map(lhs, fn, desc) end
  end
  each('fold', function() fold('toggle') end, 'fold the timeline or a prompt')
  each('fold_open', function() fold('open') end, 'open a fold')
  each('fold_close', function() fold('close') end, 'close a fold')
  each('open_all', function() if Q.s then qkeys().fold_all(key_ctx(), true); render() end end, 'open every prompt')
  each('close_all', function() if Q.s then qkeys().fold_all(key_ctx(), false); render() end end, 'close every prompt')
  each('definition', function() if Q.s then qkeys().definition(key_ctx(), row_at_cursor()) end end, 'go to it')
  each('external', function() qkeys().external(row_at_cursor()) end, 'open with the system')
  each('diff', function() if Q.s then qkeys().diff(key_ctx(), row_at_cursor()) end end, 'full diff on the file')
  each('preview', function() if Q.s then jump(qkeys().event_of(Q.s, row_at_cursor()), true) end end, 'show it in the transcript')
  each('next_prompt', function() step_prompt(1) end, 'next prompt')
  each('prev_prompt', function() step_prompt(-1) end, 'previous prompt')
  map('q', function() M.close() end, 'close')
  for _, lhs in ipairs(require('agent-ide.util.keys').list(require('agent-ide.ui.chat_keys').keys().queue)) do
    map(lhs, function() M.close() end, 'close')
  end
  map('g?', help, 'help')
  Q.buf = buf
  return buf
end

---Show the panel for session `s` (the current chat's when nil) left of the transcript.
---@param s? table Session
function M.open(s)
  s = s or chat().current()
  if not s then return vim.notify('Agent-IDE: no chat open', vim.log.levels.INFO) end
  Q.dismissed = false
  local twin = chat()._windows().transcript
  if not valid_win(twin) then return end
  local switched = Q.s ~= s
  if switched then
    Q.s = s
    local buf = ensure_buf(s)
    require('agent-ide.ui.bufname').track(buf, s, ' · queue', function() return chat().project_of(s) end)
  end
  local buf = ensure_buf(s)
  local fresh = switched or not valid_win(Q.win) or api.nvim_win_get_buf(Q.win) ~= buf
  if not valid_win(Q.win) then
    Q.win = api.nvim_open_win(buf, false, { split = 'left', win = twin, width = M.WIDTH })
    for name, value in pairs({ winfixwidth = true, number = false, relativenumber = false, signcolumn = 'no',
      wrap = false, list = false, cursorline = true, foldenable = false, winbar = '' }) do
      api.nvim_set_option_value(name, value, { scope = 'local', win = Q.win })
    end
  elseif api.nvim_win_get_buf(Q.win) ~= buf then
    api.nvim_win_set_buf(Q.win, buf)
  end
  if not augroup then
    augroup = api.nvim_create_augroup('agent-ide.queue', { clear = true })
    api.nvim_create_autocmd('WinClosed', { group = augroup, callback = function(ev)
      if tonumber(ev.match) == Q.win then Q.win = nil end
    end })
    local session = require('agent-ide.session')
    session.off_change(on_session)
    session.on_change(on_session)
  end
  render()
  tick()
  -- a panel just shown starts where the work is: the running prompt, else the last one sent
  if fresh and valid_win(Q.win) then
    local at, last = nil, 1
    for line, row in pairs(Q.rows) do
      if row.kind == 'running' then at = line end
      if row.kind == 'sent' and line > last then last = line end
    end
    pcall(api.nvim_win_set_cursor, Q.win, { at or last, 0 })
  end
end

---Close the panel (the session stays known, so `Q` reopens it there). Closed by you, it no
---longer opens with every chat (`queue.open`) until `Q` shows it again.
function M.close()
  local w = Q.win
  Q.win = nil
  Q.dismissed = true
  if valid_win(w) then pcall(api.nvim_win_close, w, true) end
end

---`Q`: show or hide the panel for the current chat.
function M.toggle()
  if valid_win(Q.win) then return M.close() end
  M.open()
end

---The chat moved to session `s`: an open panel follows it; with `queue.open` (and not closed
---by you) a closed one opens.
---@param s table Session
function M.follow(s)
  if valid_win(Q.win) then
    if Q.s ~= s then M.open(s) end
    return
  end
  local cfg = require('agent-ide.config').get().queue
  if not (type(cfg) == 'table' and cfg.open and not Q.dismissed) then return end
  -- only where the transcript keeps room to read beside it (`Q` opens it anywhere)
  local twin = chat()._windows().transcript
  if valid_win(twin) and api.nvim_win_get_width(twin) >= M.WIDTH + 1 + M.MIN_TRANSCRIPT then M.open(s) end
end

---Test only.
function M._state() return { win = valid_win(Q.win) and Q.win or nil, buf = Q.buf, sid = Q.s and Q.s.id, rows = Q.rows } end

return M
