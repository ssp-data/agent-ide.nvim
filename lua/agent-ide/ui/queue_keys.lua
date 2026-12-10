-- The queue panel's timeline keys (config `keys.queue`): `za`, `zo`, `zc` fold the Timeline
-- section (on its header) or a prompt (on it or a row under it), `zR` / `zM` open or close every
-- prompt, `]]` / `[[` step prompts; `<CR>` and `gd` go to what a row stands for (a file in an
-- editor window, a commit's full diff, a call or a prompt in the transcript), `<leader>gd` opens
-- the full diff on a file, `gx` a file or a page with the system's opener, and `p` shows the
-- row's place in the transcript while the cursor stays in the panel.
local api = vim.api

local M = {}

local function notify(msg) vim.notify('Agent-IDE: ' .. msg, vim.log.levels.INFO) end

---The prompts open by default: the `folds.newest` (default 5) newest sent ({ [event] = true }).
---@param folds table
---@param tl table timeline
---@param running integer|nil
---@return table<integer, boolean>
function M.newest(folds, tl, running)
  local set, left = {}, folds.newest or 5
  for k = #tl.entries, 1, -1 do
    if left <= 0 then break end
    local e = tl.entries[k]
    if e.event ~= running then set[e.event], left = true, left - 1 end
  end
  return set
end

---Whether prompt `event` shows its rows: your own choice, else open when it is one of the
---newest (`M.newest`; pass `newest` when asking for many prompts).
---@param folds table
---@param tl table timeline
---@param running integer|nil
---@param event integer
---@param newest? table<integer, boolean>
function M.is_open(folds, tl, running, event, newest)
  if folds.prompts[event] ~= nil then return folds.prompts[event] end
  return (newest or M.newest(folds, tl, running))[event] == true
end

-- The prompt a row belongs to (its event), nil for other rows.
local function entry_of(row)
  if not row then return nil end
  if row.kind == 'sent' then return row.event end
  if row.kind == 'tl' then return row.entry end
end

---A fold key on `row`: `how` is 'toggle', 'open' or 'close'. Returns the event of the prompt
---the cursor should go to (a prompt closed from a row under it), or nil.
---@param ctx { folds: table, tl: table, running: integer|nil }
function M.fold(ctx, row, how)
  local folds = ctx.folds
  if not row then return end
  if row.kind == 'tl_header' then
    local open = how == 'open' or (how == 'toggle' and not folds.open)
    if open ~= folds.open then
      folds.open = open
      require('agent-ide.prefs').set('timeline', open)
    end
    return
  end
  if row.kind == 'tl_earlier' then
    if how ~= 'close' then folds.all = true end
    return
  end
  local event = entry_of(row)
  if not event then return end
  local now = M.is_open(folds, ctx.tl, ctx.running, event)
  local open = how == 'open' or (how == 'toggle' and not now)
  folds.prompts[event] = open
  if not open and row.kind == 'tl' then return event end
end

---`zR` / `zM`: every prompt open (and the earlier ones listed) or closed.
function M.fold_all(ctx, open)
  for _, e in ipairs(ctx.tl.entries) do ctx.folds.prompts[e.event] = open end
  ctx.folds.all = open
end

-- The last window of the tab showing a file of yours (not one of the plugin's), else a new
-- one above the transcript.
local function editor_window(twin)
  local prev = vim.fn.win_getid(vim.fn.winnr('#'))
  local function usable(w)
    if w == 0 or not api.nvim_win_is_valid(w) or api.nvim_win_get_config(w).relative ~= '' then return false end
    local b = api.nvim_win_get_buf(w)
    return vim.bo[b].buftype == '' and not vim.bo[b].filetype:match('^agent%-ide') and not api.nvim_buf_get_name(b):match('^agents://')
  end
  if usable(prev) then return prev end
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if usable(w) then return w end
  end
  if not (twin and api.nvim_win_is_valid(twin)) then return nil end
  local win
  api.nvim_win_call(twin, function()
    vim.cmd('aboveleft split')
    win = api.nvim_get_current_win()
  end)
  return win
end

---Open `path` in an editor window, the cursor on the first line of `first_line` when found.
function M.open_file(path, first_line, twin)
  if not vim.uv.fs_stat(path) then return notify('file not found: ' .. vim.fn.fnamemodify(path, ':~')) end
  local win = editor_window(twin)
  if not win then return end
  api.nvim_set_current_win(win)
  vim.cmd('edit ' .. vim.fn.fnameescape(path))
  if first_line and first_line ~= '' then
    api.nvim_win_set_cursor(win, { 1, 0 })
    vim.fn.search('\\V' .. vim.fn.escape(first_line, '\\'), 'cW')
  end
end

-- The full diff of the session's repository on scope `scope`, the cursor on `path` when given.
local function full_diff(cwd, scope, path)
  require('agent-ide.git').toplevel(cwd, function(top)
    if not top then return notify('not a git repository: ' .. vim.fn.fnamemodify(cwd, ':~')) end
    local rel = path and path:sub(1, #top + 1) == top .. '/' and path:sub(#top + 2) or nil
    require('agent-ide.ui.fulldiff').open({ root = top, scope = scope, focus_path = rel })
  end)
end

local function commit_scope(r) return { kind = 'commit', commit = { hash = r.hash, short = r.hash, subject = r.label:sub(#r.hash + 2) } } end

---`gd` on a timeline row. `ctx.jump(event)` puts the transcript cursor on an event.
---@param ctx { s: table, jump: fun(event: integer), twin: integer|nil }
function M.definition(ctx, row)
  if not row then return end
  if row.kind == 'sent' or row.kind == 'running' then return ctx.jump(row.event) end
  if row.kind ~= 'tl' then return end
  local r = row.row
  if r.kind == 'file' or r.kind == 'doc' then return M.open_file(r.path, r.first_line, ctx.twin) end
  if r.kind == 'commit' then return full_diff(ctx.s.cwd, commit_scope(r)) end
  ctx.jump(r.event)
end

---`gx`: a file or a page with the system's opener.
function M.external(row)
  local r = row and row.kind == 'tl' and row.row
  if not r then return end
  local target = r.url or ((r.kind == 'file' or r.kind == 'doc') and r.path) or nil
  if target then vim.ui.open(target) end
end

---`<leader>gd`: the full diff on a row's file (the branch against the work tree) or its commit.
---@param ctx { s: table }
function M.diff(ctx, row)
  local r = row and row.kind == 'tl' and row.row
  if not r then return end
  if r.kind == 'file' or r.kind == 'doc' then return full_diff(ctx.s.cwd, { kind = 'branch' }, r.path) end
  if r.kind == 'commit' then return full_diff(ctx.s.cwd, commit_scope(r)) end
end

---The event a row shows in the transcript (`p`): a prompt, a row's call, an agent's call.
---@param s table Session
---@return integer|nil
function M.event_of(s, row)
  if not row then return nil end
  if row.kind == 'sent' or row.kind == 'running' then return row.event end
  if row.kind == 'tl' then return row.row.event end
  if row.kind == 'agent' then
    for i, ev in ipairs(s.events) do
      if ev.kind == 'tool_call' and ev.id == row.id then return i end
    end
  end
end

---`]]` / `[[`: the line of the next (`by` 1) or previous (-1) prompt after `line`, nil at the end.
---@param rows table<integer, table> the panel's rows by line
---@param line integer
---@param by 1|-1
---@param last integer the panel's line count
---@return integer|nil
function M.step_prompt(rows, line, by, last)
  local l = line + by
  while l >= 1 and l <= last do
    local r = rows[l]
    if r and (r.kind == 'sent' or r.kind == 'running') then return l end
    l = l + by
  end
end

---`<CR>` on a timeline row (other rows keep the panel's own `<CR>`): as `gd` (a file or doc
---opens, a commit's full diff, else the transcript); on the header or `… earlier`: fold.
---true when it was a timeline row.
---@param ctx { s: table, jump: fun(event: integer), twin: integer|nil, fold: fun(row: table) }
function M.open(ctx, row)
  if not row then return false end
  if row.kind == 'tl_header' or row.kind == 'tl_earlier' then
    ctx.fold(row)
    return true
  end
  if row.kind ~= 'tl' then return false end
  M.definition(ctx, row)
  return true
end

M.HELP = {
  { 'fold', 'Timeline header: fold the section; a prompt or a row under it: fold that prompt' },
  { 'fold_open', 'open the fold under the cursor' },
  { 'fold_close', 'close the fold under the cursor' },
  { 'open_all', 'open every prompt of the timeline' },
  { 'close_all', 'close every prompt of the timeline' },
  { 'next_prompt', 'the next prompt' },
  { 'prev_prompt', 'the previous prompt' },
  { 'definition', 'go to it (as <CR>): a file in an editor window, a commit\'s full diff, a call or a prompt in the transcript' },
  { 'diff', 'the full diff on the file (the branch against the work tree) or the commit' },
  { 'external', 'open a file or a page with the system\'s opener' },
  { 'preview', 'show its place in the transcript, the cursor stays in the panel' },
}

return M
