-- The queue panel (ui/queue.lua): Q in the chat, the timeline of sent, running and queued
-- prompts, x takes a queued one back, it follows the chat.
local fake = dofile(vim.fn.getcwd() .. '/tests/fake.lua')
local eq = MiniTest.expect.equality
local child = MiniTest.new_child_neovim()
local queue = require('agent-ide.ui.queue')

local FIXTURE_ID = '11111111-1111-4111-8111-111111111111'
local FIXTURE = vim.fn.getcwd() .. '/tests/fixtures/projects/-home-u-git-alpha/' .. FIXTURE_ID .. '.jsonl'
local ICONS = { open = 'v', closed = '>', project = 'P', waiting = 'W', busy = 'B', idle = 'I', parked = '.',
  done = 'D', failed = 'F', new = '+' }

local tmp, repo, projects, log

local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    tmp = vim.uv.fs_realpath(vim.fn.tempname()) or vim.fn.tempname()
    vim.fn.mkdir(tmp, 'p')
    tmp = vim.uv.fs_realpath(tmp)
    repo = tmp .. '/repo'
    projects = tmp .. '/projects'
    vim.fn.mkdir(repo, 'p')
    vim.fn.system({ 'git', 'init', '-q', repo })
    local dir = projects .. '/-repo'
    vim.fn.mkdir(dir, 'p')
    local lines = {}
    for i, l in ipairs(vim.fn.readfile(FIXTURE)) do lines[i] = l:gsub('/home/u/git/alpha', repo) end
    vim.fn.writefile(lines, dir .. '/' .. FIXTURE_ID .. '.jsonl')
  end,
  post_case = function()
    child.stop()
    vim.uv.os_unsetenv('FAKE_CLAUDE_LOG')
    vim.fn.delete(tmp, 'rf')
  end,
  post_once = function() child.stop() end,
} })

T['layout: header with the count, sent prompts dim, the running one, queued ones numbered; cut to the width'] = function()
  local s = { state = 'busy', turn_start = 4, queue = { 'third prompt\nmore', 'fourth' }, events = {
    { kind = 'prompt', text = 'first prompt' }, { kind = 'text', text = 'a' },
    { kind = 'prompt', text = 'sub', sidechain = true },
    { kind = 'prompt', text = 'second prompt that is rather long for the panel' }, { kind = 'text', text = 'b' },
  } }
  local RULE = ('─'):rep(29)
  local l = queue.layout(s, 30, { busy = 'B', waiting = 'W' })
  eq(l.lines, { 'Queue · 2 waiting', 'B second prompt that is rath…', '  → b', '1. third prompt', '2. fourth',
    RULE, '▾ Timeline · 1 prompt', '✓ first prompt', '  → a' })
  local function kinds(rows, n)
    local out = {}
    for i = 1, n do
      local r = rows[i]
      out[i] = r and (r.kind .. ':' .. (r.event or r.n or (r.row and r.row.event) or '')) or 'none'
    end
    return out
  end
  eq(kinds(l.rows, 9), { 'none', 'running:4', 'tl:5', 'queued:1', 'queued:2', 'none', 'tl_header:', 'sent:1', 'tl:2' })
  for _, w in ipairs(l.lines) do eq(vim.fn.strdisplaywidth(w) <= 30, true) end
  -- waiting: the waiting mark and colour; idle: no running row; every sent prompt is listed
  s.state = 'waiting'
  eq(queue.layout(s, 30, { busy = 'B', waiting = 'W' }).lines[2], 'W second prompt that is rath…')
  s.state, s.queue = 'idle', {}
  -- the newest prompts open (5 by default), older ones folded
  eq(queue.layout(s, 30, {}).lines, { 'Queue · 0 waiting', RULE, '▾ Timeline · 2 prompts', '✓ first prompt', '  → a',
    '✓ second prompt that is rath…', '  → b' })
  eq(queue.layout(s, 30, {}, nil, { folds = { open = true, prompts = {}, newest = 1 } }).lines,
    { 'Queue · 0 waiting', RULE, '▾ Timeline · 2 prompts', '✓ first prompt', '✓ second prompt that is rath…', '  → b' })
  local many = { state = 'idle', turn_start = 1, queue = {}, events = {} }
  for i = 1, 8 do many.events[i] = { kind = 'prompt', text = 'p' .. i } end
  local lines = queue.layout(many, 30, {}).lines
  eq(#lines, 11)
  eq({ lines[4], lines[#lines] }, { '✓ p1', '✓ p8' })
  eq(queue.layout({ state = 'idle', turn_start = 1, queue = {}, events = {} }, 30, {}).lines, { 'Queue · 0 waiting', 'nothing sent yet' })
end

-- a session of three prompts at known local times (today and the day before)
local function timed_session()
  local now = os.time()
  local today = os.time({ year = tonumber(os.date('%Y', now)), month = tonumber(os.date('%m', now)), day = tonumber(os.date('%d', now)), hour = 14, min = 2 })
  local yesterday = today - 86400
  local events = {
    { kind = 'prompt', text = 'old question', ts = yesterday },
    { kind = 'text', text = 'old answer', ts = yesterday + 60 },
    { kind = 'prompt', text = 'fix the flicker', ts = today },
    { kind = 'tool_call', id = 'e1', name = 'Edit', input = { file_path = '/w/p/ui/drawer.lua', old_string = 'a', new_string = 'b\nc' }, ts = today },
    { kind = 'tool_result', id = 'e1', text = 'ok', ts = today },
    { kind = 'tool_call', id = 'b1', name = 'Bash', input = { command = 'make test' }, ts = today },
    { kind = 'tool_result', id = 'b1', text = 'Fails (1)', is_error = true, ts = today },
    { kind = 'prompt', text = 'commit it', ts = today + 1800 },
    { kind = 'tool_call', id = 'c', name = 'Bash', input = { command = 'git commit -m x' }, ts = today + 1800 },
    { kind = 'tool_result', id = 'c', text = '[main a1b2c3d] x', ts = today + 1800 },
    { kind = 'text', text = 'Committed.', ts = today + 1860 },
  }
  return { state = 'idle', turn_start = 1, queue = {}, cwd = '/w/p', events = events }, today, yesterday
end

T['timeline: times, the day row, counts on prompt rows, the latest open, summary line'] = function()
  local s, today, yesterday = timed_session()
  local l = queue.layout(s, 36, {}, nil, { clock = today + 3600, folds = { open = true, prompts = {}, newest = 1 } })
  local day = os.date('%a ', yesterday) .. tonumber(os.date('%d', yesterday)) .. os.date(' %b', yesterday)
  local today_label = os.date('%a ', today) .. tonumber(os.date('%d', today)) .. os.date(' %b', today)
  eq(vim.list_slice(l.lines, 3), {
    '▾ Timeline ' .. os.date('%H:%M', yesterday) .. '–' .. os.date('%H:%M', today + 1860) .. ' · 3 prompts',
    '✎1 +2 −1 · ●1 · ✗1',
    day,
    os.date('%H:%M', yesterday) .. ' ✓ old question  1m',
    today_label,
    os.date('%H:%M', today) .. ' ✓ fix the flicker  ✎1 ✗1',
    os.date('%H:%M', today + 1800) .. ' ✓ commit it  ●1 · 1m',
    '        ● a1b2c3d x',
    '        → Committed.',
  })
  for _, w in ipairs(l.lines) do eq(vim.fn.strdisplaywidth(w) <= 35, true) end
  -- za state: the middle prompt open, the latest closed by hand
  local folds = { open = true, prompts = { [3] = true, [8] = false }, newest = 1 }
  l = queue.layout(s, 36, {}, nil, { clock = today + 3600, folds = folds })
  eq(vim.list_slice(l.lines, 8, 11), {
    os.date('%H:%M', today) .. ' ✓ fix the flicker  ✎1 ✗1',
    '        ✎ ui/drawer.lua  +2 −1',
    '        ✗ make test',
    os.date('%H:%M', today + 1800) .. ' ✓ commit it  ●1 · 1m',
  })
  eq(l.rows[9].kind, 'tl')
  eq(l.rows[9].row.path, '/w/p/ui/drawer.lua')
  -- the section closed: one line with the counts
  l = queue.layout(s, 36, {}, nil, { clock = today + 3600, folds = { open = false, prompts = {} } })
  eq(vim.list_slice(l.lines, 3), { '▸ Timeline · 3 prompts · ✎1 ●1 ✗1' })
  eq(l.rows[3].kind, 'tl_header')
end

T['timeline: past half the height, older prompts under one row; all of them with folds.all; narrow'] = function()
  local s = { state = 'idle', turn_start = 1, queue = {}, events = {} }
  for i = 1, 30 do s.events[i] = { kind = 'prompt', text = 'p' .. i } end
  local l = queue.layout(s, 30, {}, nil, { height = 20, folds = { open = true, prompts = {} } })
  eq(l.lines[4], '… 20 earlier prompts')
  eq(l.rows[4].kind, 'tl_earlier')
  eq({ l.lines[5], l.lines[#l.lines] }, { '✓ p21', '✓ p30' })
  l = queue.layout(s, 30, {}, nil, { height = 20, folds = { open = true, prompts = {}, all = true } })
  eq({ l.lines[4], #l.lines }, { '✓ p1', 33 })
  local t = timed_session()
  for _, w in ipairs(queue.layout(t, 20, {}, nil, { folds = { open = true, prompts = { [3] = true } } }).lines) do
    eq(vim.fn.strdisplaywidth(w) <= 20, true)
  end
end

-- Child helpers -----------------------------------------------------------------------------

local function init()
  return { emit = { type = 'system', subtype = 'init', session_id = 'x', model = 'claude-haiku-5-5-20261001',
    permissionMode = 'default', slash_commands = {}, claude_code_version = '2.1.306' } }
end
local function say(t)
  return { emit = { type = 'assistant', message = { id = 'm', type = 'message', role = 'assistant',
    content = { { type = 'text', text = t } } } } }
end
local function result(t) return { emit = { type = 'result', subtype = 'success', is_error = false, result = t } } end

-- the panel opens with Q in these cases (queue.open = false) unless `open` is true
local function start(steps, open)
  local cmd
  cmd, log = fake.cmd(steps or {})
  child.restart({ '-u', 'tests/minimal_init.lua' })
  child.lua([[
    local log, opts = ...
    vim.env.TMUX = nil
    vim.uv.os_setenv('FAKE_CLAUDE_LOG', log)
    _G.notes = {}
    vim.notify = function(msg) table.insert(_G.notes, msg) end
    require('agent-ide').setup(opts)
  ]], { log, {
    projects_dir = projects, helper = { enabled = false },
    live = { interval_ms = 50, cmd = { 'echo', '[]' } }, icons_style = 'plain', icons = ICONS, claude = { cmd = cmd },
    queue = { open = open == true },
  } })
end

local function wait_for(cond, what, ms)
  local ok = vim.wait(ms or 5000, cond, 20)
  if not ok then error('timed out waiting for ' .. what, 2) end
end

local function has_line(lines, text)
  for i, l in ipairs(lines) do
    if l:find(text, 1, true) then return i end
  end
end

local function drawer_lines()
  return child.lua_get([[(function()
    local s = require('agent-ide.ui.drawer').state()
    return s.buf and vim.api.nvim_buf_get_lines(s.buf, 0, -1, false) or {}
  end)()]])
end

local function drawer_cursor_to(text)
  wait_for(function() return has_line(drawer_lines(), text) ~= nil end, 'drawer line ' .. text)
  local row = has_line(drawer_lines(), text)
  child.lua('local s = require("agent-ide.ui.drawer").state(); vim.api.nvim_set_current_win(s.win); vim.api.nvim_win_set_cursor(s.win, { ..., 0 })', { row })
end

local function current()
  return child.lua_get('(function() local s = require("agent-ide.ui.chat").current(); return s and { id = s.id, state = s.state, queue = #s.queue, events = #s.events } end)()')
end

local function expand()
  child.lua('local d = require("agent-ide.ui.drawer"); if not d.state().win then require("agent-ide").toggle() end')
  if has_line(drawer_lines(), '> repo') then
    drawer_cursor_to('> repo')
    child.type_keys('<CR>')
  end
end

local function open_new()
  expand()
  drawer_cursor_to('    + New session')
  child.type_keys('<CR>')
  wait_for(function() return current() ~= vim.NIL end, 'chat open')
end

local function panel() return child.lua_get('require("agent-ide.ui.queue")._state()') end
local function all_panel_lines()
  local p = panel()
  return p.win and child.lua_get('vim.api.nvim_buf_get_lines(..., 0, -1, false)', { p.buf }) or nil
end
-- the prompt rows only: the session's section (ui/queue_activity.lua) starts at a blank line
local function panel_lines()
  local lines = all_panel_lines()
  if not lines then return nil end
  local out = {}
  for _, l in ipairs(lines) do
    if l == '' then break end
    out[#out + 1] = l
  end
  return out
end
local function prompt_lines()
  return child.lua_get('vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(require("agent-ide.ui.chat")._windows().prompt), 0, -1, false)')
end

T['Q opens the panel left of the transcript; it shows the running and queued prompts; x takes one back'] = function()
  start({ { expect = 'first' }, init(), { expect = 'interrupt' }, result('stopped') })
  open_new()
  child.type_keys('Q')
  local p = panel()
  eq(p.win ~= nil, true)
  local twin = child.lua_get('require("agent-ide.ui.chat")._windows().transcript')
  eq(child.lua_get('vim.fn.win_screenpos(...)[2] < vim.fn.win_screenpos(' .. twin .. ')[2]', { p.win }), true)
  eq(child.lua_get('vim.api.nvim_win_get_width(...)', { p.win }), 36)
  eq(child.lua_get('vim.api.nvim_get_current_win() ~= ...', { p.win }), true) -- never takes the focus
  eq(panel_lines(), { 'Queue · 0 waiting', 'nothing sent yet' })
  eq(child.lua_get('vim.api.nvim_buf_get_name(...)', { p.buf }), 'agents://repo/new session · queue')
  -- a prompt runs, two more are queued
  child.type_keys('i', 'first', '<Esc>', '\\<CR>')
  wait_for(function() return current().state == 'busy' end, 'busy')
  child.type_keys('i', 'second one', '<Esc>', '\\<CR>')
  child.type_keys('i', 'third one', '<Esc>', '\\<CR>')
  wait_for(function() return current().queue == 2 end, 'queued')
  wait_for(function() return vim.deep_equal(panel_lines(), { 'Queue · 2 waiting', 'B first', '1. second one', '2. third one' }) end, 'panel rows')
  -- below them, the session: the running turn with its clock and requests
  local all = all_panel_lines()
  eq(all[7], 'Session')
  eq(all[8]:match('^  turn %d+s · 0 requests$') ~= nil, true)
  -- x on a queued row: back into the prompt buffer
  child.lua('vim.api.nvim_set_current_win(...)', { p.win })
  child.lua('vim.api.nvim_win_set_cursor(0, { 3, 0 })')
  child.type_keys('x')
  wait_for(function() return current().queue == 1 end, 'dequeued')
  eq(panel_lines(), { 'Queue · 1 waiting', 'B first', '1. third one' })
  eq(prompt_lines(), { 'second one' })
  -- Q again closes; Q reopens
  child.lua('vim.api.nvim_set_current_win(require("agent-ide.ui.chat")._windows().transcript)')
  child.type_keys('Q')
  eq(panel().win, nil)
  child.type_keys('Q')
  eq(panel().win ~= nil, true)
  eq(panel_lines(), { 'Queue · 1 waiting', 'B first', '1. third one' })
  -- interrupt: the queue comes back to the prompt, the panel follows
  child.type_keys('<C-c>')
  wait_for(function() return current().state == 'idle' end, 'idle')
  -- the prompt sent is in the timeline now, with the time it was sent
  local sent_row
  wait_for(function()
    local l = panel_lines()
    sent_row = l and l[1] == 'Queue · 0 waiting' and l[3] and l[3]:find('▾ Timeline', 1, true) and has_line(l, '✓ first')
    return sent_row ~= nil
  end, 'after interrupt')
  eq(panel_lines()[sent_row]:match('^%d%d:%d%d ✓ first$') ~= nil, true)
  -- <CR> on the sent row: the transcript cursor on its prompt
  child.lua('vim.api.nvim_set_current_win(...)', { panel().win })
  child.lua('vim.api.nvim_win_set_cursor(0, { ..., 0 })', { sent_row })
  child.type_keys('<CR>')
  eq(child.lua_get('vim.api.nvim_get_current_win()'), twin)
  eq(child.lua_get('vim.api.nvim_get_current_line()'), 'first')
  -- the panel follows the chat to another session
  drawer_cursor_to('Alpha basics')
  child.type_keys('<CR>')
  wait_for(function() return current().id == FIXTURE_ID end, 'fixture open')
  wait_for(function() return panel().sid == FIXTURE_ID end, 'panel follows')
  eq(child.lua_get('vim.api.nvim_buf_get_name(...)', { panel().buf }), 'agents://repo/Alpha basics · queue')
  -- q in the panel closes it; g? lists its keys
  child.lua('vim.api.nvim_set_current_win(...)', { panel().win })
  child.lua('_G.rows = nil; require("agent-ide.ui.help").open = function(_, rows) _G.rows = rows end')
  child.type_keys('g?')
  eq(vim.tbl_map(function(r) return r.key end, child.lua_get('_G.rows')), { '<CR>', 'x', 'e', 'dd', 'J / K', 'za', 'zo', 'zc', 'zR', 'zM', ']]', '[[', 'gd', '<leader>gd', 'gx', 'p', 'q', 'Q / <leader>aQ' })
  child.type_keys('q')
  eq(panel().win, nil)
end

T['Q in the drawer: opens the session under the cursor with its panel, then toggles; Q in the panel closes; ? lists it'] = function()
  start({})
  expand()
  drawer_cursor_to('Alpha basics')
  local dwin = child.lua_get('require("agent-ide.ui.drawer").state().win')
  child.type_keys('Q')
  wait_for(function() return current() ~= vim.NIL and panel().win ~= nil end, 'chat and panel')
  eq(current().id, FIXTURE_ID)
  eq(panel().sid, FIXTURE_ID)
  eq(child.lua_get('vim.api.nvim_get_current_win()'), dwin) -- the focus stays in the drawer
  -- on a non-session row: toggles the panel of the chat shown
  drawer_cursor_to('Sessions (')
  child.type_keys('Q')
  eq(panel().win, nil)
  child.type_keys('Q')
  eq(panel().win ~= nil, true)
  -- Q inside the panel closes it
  child.lua('vim.api.nvim_set_current_win(...)', { panel().win })
  child.type_keys('Q')
  eq(panel().win, nil)
  -- the drawer's help lists it
  child.lua('vim.api.nvim_set_current_win(...)', { dwin })
  local rows = child.lua_get('require("agent-ide.ui.drawer").help_rows()')
  local found
  for _, r in ipairs(rows) do
    if r.key and r.key:find('Q', 1, true) and r.desc:find('queue panel', 1, true) then found = r end
  end
  eq(found ~= nil, true)
end

T['queued prompts: e edits one in a buffer and :w puts it back; dd deletes; J and K move'] = function()
  start({ { expect = 'first' }, init(), { expect = 'interrupt' }, result('stopped') })
  open_new()
  child.type_keys('Q')
  child.type_keys('i', 'first', '<Esc>', '\\<CR>')
  wait_for(function() return current().state == 'busy' end, 'busy')
  for _, t in ipairs({ 'two', 'three', 'four' }) do child.type_keys('i', t, '<Esc>', '\\<CR>') end
  wait_for(function() return current().queue == 3 end, 'queued')
  local function q() return child.lua_get('require("agent-ide.ui.chat").current().queue') end
  local function to_panel(line)
    child.lua('vim.api.nvim_set_current_win(...)', { panel().win })
    child.lua('vim.api.nvim_win_set_cursor(0, { ..., 0 })', { line })
  end
  -- e on `1. two`: a buffer with its text; :w puts the edit back in place, byte for byte
  wait_for(function() return has_line(panel_lines() or {}, '1. two') ~= nil end, 'panel rows')
  to_panel(has_line(panel_lines(), '1. two'))
  child.type_keys('e')
  eq(child.lua_get('vim.b.agent_ide_kind'), 'queued')
  eq(child.lua_get('vim.api.nvim_buf_get_lines(0, 0, -1, false)'), { 'two' })
  child.lua('vim.api.nvim_buf_set_lines(0, 0, -1, false, { "two, edited", "  second line " })')
  child.cmd('write')
  eq(q(), { 'two, edited\n  second line ', 'three', 'four' })
  eq(child.lua_get('vim.bo.modified'), false)
  child.cmd('close')
  -- K on `3. four`: moves up, the cursor stays on it
  to_panel(has_line(panel_lines(), '3. four'))
  child.type_keys('K')
  eq(q(), { 'two, edited\n  second line ', 'four', 'three' })
  eq(child.lua_get('vim.api.nvim_get_current_line()'), '2. four')
  child.type_keys('J')
  eq(q(), { 'two, edited\n  second line ', 'three', 'four' })
  -- dd on `2. three`: gone, its text in the unnamed register
  to_panel(has_line(panel_lines(), '2. three'))
  child.type_keys('dd')
  eq(q(), { 'two, edited\n  second line ', 'four' })
  eq(child.lua_get('vim.fn.getreg(\'"\')'), 'three')
  -- a prompt sent (or taken back) while its buffer is open: :w changes nothing and says so
  to_panel(has_line(panel_lines(), '2. four'))
  child.type_keys('e')
  child.lua('table.remove(require("agent-ide.ui.chat").current().queue, 2)')
  child.lua('vim.api.nvim_buf_set_lines(0, 0, -1, false, { "late" })')
  child.cmd('write')
  eq(q(), { 'two, edited\n  second line ' })
  eq(child.lua_get('_G.notes[#_G.notes]'):find('no longer queued', 1, true) ~= nil, true)
end

T['queue.open: the panel opens with a chat where there is room, never taking the focus; closed with Q it stays closed'] = function()
  -- a narrow chat: no room beside the transcript, the panel waits for Q
  start({}, true)
  open_new()
  eq(panel().win, nil)
  start({}, true)
  child.lua('vim.o.columns = 220; vim.o.lines = 50')
  open_new()
  wait_for(function() return panel().win ~= nil end, 'panel opens with the chat')
  eq(child.lua_get('vim.api.nvim_get_current_win() == require("agent-ide.ui.chat")._windows().prompt'), true)
  child.type_keys('<Esc>', 'Q')
  eq(panel().win, nil)
  child.lua('require("agent-ide.ui.chat").open(require("agent-ide.ui.chat").current(), { key = "r", name = "repo", sessions = {} })')
  eq(panel().win, nil)
  child.type_keys('Q')
  eq(panel().win ~= nil, true)
end

T['timeline keys: za folds the section (remembered) and a prompt; gd opens a file; gx a page'] = function()
  start({})
  child.lua('vim.o.columns = 220; vim.o.lines = 50')
  open_new()
  vim.fn.writefile({ 'one', 'two', 'three' }, repo .. '/notes.txt')
  -- a session that edited a file and looked up a page (events as a transcript gives them)
  child.lua([[
    local repo = ...
    local s = require('agent-ide.ui.chat').current()
    s.events = {
      { kind = 'prompt', text = 'older', ts = 1767323045 },
      { kind = 'prompt', text = 'tidy notes', ts = 1767323105 },
      { kind = 'tool_call', id = 'e', name = 'Edit', input = { file_path = repo .. '/notes.txt', old_string = 'x', new_string = 'two' } },
      { kind = 'tool_result', id = 'e', text = 'ok' },
      { kind = 'tool_call', id = 'f', name = 'WebFetch', input = { url = 'https://example.org/doc' } },
      { kind = 'tool_result', id = 'f', text = 'page' },
      { kind = 'text', text = 'Done.' },
    }
    s:_emit('events')
    _G.opened = {}
    vim.ui.open = function(t) table.insert(_G.opened, t) end
  ]], { repo })
  child.type_keys('Q')
  local function line_of(text)
    local l = all_panel_lines() or {}
    return has_line(l, text)
  end
  wait_for(function() return line_of('✎ notes.txt') ~= nil end, 'file row')
  local function at(text)
    child.lua('vim.api.nvim_set_current_win(...)', { panel().win })
    child.lua('vim.api.nvim_win_set_cursor(0, { ..., 0 })', { line_of(text) })
  end
  -- gx on the page; gd on the file: an editor window, on the changed line
  at('⌕ example.org/doc')
  child.type_keys('gx')
  eq(child.lua_get('_G.opened'), { 'https://example.org/doc' })
  at('✎ notes.txt')
  child.type_keys('gd')
  eq(child.lua_get('vim.api.nvim_buf_get_name(0)'), repo .. '/notes.txt')
  eq(child.lua_get('vim.api.nvim_win_get_cursor(0)[1]'), 2)
  eq(child.lua_get('vim.bo.buftype'), '')
  -- <CR> on the file does the same; the editor window is reused
  child.lua('vim.cmd("enew")')
  at('✎ notes.txt')
  child.type_keys('<CR>')
  eq(child.lua_get('vim.api.nvim_buf_get_name(0)'), repo .. '/notes.txt')
  -- ]] and [[ step the prompts
  child.lua('vim.api.nvim_set_current_win(...); vim.api.nvim_win_set_cursor(0, { 1, 0 })', { panel().win })
  child.type_keys(']]')
  eq(child.lua_get('vim.api.nvim_get_current_line()'):match('✓ older') ~= nil, true)
  child.type_keys(']]')
  eq(child.lua_get('vim.api.nvim_get_current_line()'):match('✓ tidy notes') ~= nil, true)
  child.type_keys('[[')
  eq(child.lua_get('vim.api.nvim_get_current_line()'):match('✓ older') ~= nil, true)
  -- p: the transcript shows the call, the cursor stays in the panel
  at('✎ notes.txt')
  child.type_keys('p')
  eq(child.lua_get('vim.api.nvim_get_current_win()'), panel().win)
  local tline = child.lua_get('(function() local w = require("agent-ide.ui.chat")._windows().transcript; return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), vim.api.nvim_win_get_cursor(w)[1] - 1, vim.api.nvim_win_get_cursor(w)[1], false)[1] end)()')
  eq(tline:find('Edit', 1, true) ~= nil, true)
  -- za on a row under the prompt closes the prompt, the cursor on it
  at('✎ notes.txt')
  child.type_keys('za')
  eq(line_of('✎ notes.txt'), nil)
  eq(child.lua_get('vim.api.nvim_get_current_line()'):match('✓ tidy notes.*$'), '✓ tidy notes  ✎1 ⌕1')
  child.type_keys('za')
  eq(line_of('✎ notes.txt') ~= nil, true)
  -- za on the header: the section closes to one line, and stays closed (prefs.json)
  at('▾ Timeline')
  child.type_keys('za')
  eq(line_of('▸ Timeline · 2 prompts · ✎1 ⌕1') ~= nil, true)
  eq(line_of('tidy notes'), nil)
  eq(child.lua_get('require("agent-ide.prefs").get("timeline")'), false)
  child.type_keys('zo')
  eq(line_of('▾ Timeline') ~= nil, true)
end

return T
