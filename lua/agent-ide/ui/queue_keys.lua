-- The queue panel's timeline keys (config `keys.queue`): `za`, `zo`, `zc` fold the Timeline
-- section (on its header) or a prompt (on it or a row under it), `zR` / `zM` open or close every
-- prompt; `gd` goes to what a row stands for (a file in an editor window, a commit's full diff,
-- a call or a prompt in the transcript), `gx` opens a file or a page with the system's opener,
-- and `<CR>` on a timeline row does its main thing (a file: the full diff on that file).
local api = vim.api

local M = {}

local function notify(msg) vim.notify('Agent-IDE: ' .. msg, vim.log.levels.INFO) end

---Whether prompt `event` shows its rows: your own choice, else open when it is the latest.
---@param folds table
---@param tl table timeline
---@param running integer|nil
---@param event integer
function M.is_open(folds, tl, running, event)
  if folds.prompts[event] ~= nil then return folds.prompts[event] end
  local latest
  for _, e in ipairs(tl.entries) do
    if e.event ~= running then latest = e.event end
  end
  return event == latest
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

---`<CR>` on a timeline row (other rows keep the panel's own `<CR>`): a file's full diff, a
---doc opened, a commit's full diff, else the transcript. true when it was a timeline row.
---@param ctx { s: table, jump: fun(event: integer), twin: integer|nil, fold: fun(row: table) }
function M.open(ctx, row)
  if not row then return false end
  if row.kind == 'tl_header' or row.kind == 'tl_earlier' then
    ctx.fold(row)
    return true
  end
  if row.kind ~= 'tl' then return false end
  local r = row.row
  if r.kind == 'file' then
    full_diff(ctx.s.cwd, { kind = 'branch' }, r.path)
  else
    M.definition(ctx, row)
  end
  return true
end

M.HELP = {
  { 'fold', 'Timeline header: fold the section; a prompt or a row under it: fold that prompt' },
  { 'fold_open', 'open the fold under the cursor' },
  { 'fold_close', 'close the fold under the cursor' },
  { 'open_all', 'open every prompt of the timeline' },
  { 'close_all', 'close every prompt of the timeline' },
  { 'definition', 'go to it: a file in an editor window, a commit\'s full diff, a call or a prompt in the transcript' },
  { 'external', 'open a file or a page with the system\'s opener' },
}

return M
