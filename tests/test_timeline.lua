-- The session timeline (session/timeline.lua): what each prompt produced. Pure; synthetic events.
local timeline = require('agent-ide.session.timeline')
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local CWD = '/w/proj'

local function prompt(text, ts) return { kind = 'prompt', text = text, ts = ts } end
local function call(id, name, input, extra)
  return vim.tbl_extend('force', { kind = 'tool_call', id = id, name = name, input = input }, extra or {})
end
local function result(id, text, is_error, extra)
  return vim.tbl_extend('force', { kind = 'tool_result', id = id, text = text or '', is_error = is_error == true }, extra or {})
end
local function text(t) return { kind = 'text', text = t } end

local function kinds(rows) return vim.tbl_map(function(r) return r.kind .. ':' .. r.label end, rows) end

T['no prompts: no entries, empty summary'] = function()
  local tl = timeline.build({ text('hello') }, { cwd = CWD })
  eq(tl.entries, {})
  eq(tl.summary, { files = 0, add = 0, del = 0, docs = 0, commits = 0, failed = 0, web = 0 })
end

T['a prompt with an answer only: the outcome row, its first non-empty line'] = function()
  local tl = timeline.build({ prompt('why', 100), text('\n  \nBecause of X.\nMore.'), text('Final word.\nrest') }, { cwd = CWD })
  eq(#tl.entries, 1)
  eq({ tl.entries[1].event, tl.entries[1].text, tl.entries[1].ts }, { 1, 'why', 100 })
  eq(kinds(tl.entries[1].rows), { 'outcome:Final word.' })
  eq(tl.entries[1].rows[1].event, 3)
end

T['edits: one row per file, counts summed, relative path; failed edits add nothing; Write counts all as added'] = function()
  local ev = {
    prompt('fix'),
    call('e1', 'Edit', { file_path = CWD .. '/lua/a.lua', old_string = 'x\ny', new_string = 'x\ny\nz' }),
    result('e1', 'ok'),
    call('e2', 'Write', { file_path = CWD .. '/b.txt', content = 'one\ntwo\n' }),
    result('e2', 'ok'),
    call('e3', 'MultiEdit', { file_path = CWD .. '/lua/a.lua', edits = { { old_string = 'a', new_string = 'b' }, { old_string = 'c', new_string = '' } } }),
    result('e3', 'ok'),
    call('e4', 'Edit', { file_path = CWD .. '/c.lua', old_string = 'q', new_string = 'r' }),
    result('e4', 'String not found', true),
    call('e5', 'NotebookEdit', { notebook_path = '/elsewhere/n.ipynb', new_source = 'print(1)' }),
    result('e5', 'ok'),
  }
  local tl = timeline.build(ev, { cwd = CWD })
  local rows = tl.entries[1].rows
  eq(kinds(rows), { 'file:lua/a.lua', 'file:b.txt', 'file:/elsewhere/n.ipynb' })
  eq({ rows[1].add, rows[1].del, rows[1].path, rows[1].event, rows[1].first_line }, { 4, 4, CWD .. '/lua/a.lua', 2, 'x' })
  eq({ rows[2].add, rows[2].del }, { 2, 0 })
  eq(tl.entries[1].counts.file, 3)
  eq({ tl.summary.files, tl.summary.add, tl.summary.del }, { 3, 7, 4 })
end

T['a path outside the cwd under home is shortened with ~'] = function()
  local home = vim.uv.os_homedir()
  local tl = timeline.build({ prompt('p'), call('e', 'Write', { file_path = home .. '/notes/x.txt', content = 'a' }), result('e') }, { cwd = '/w/other' })
  eq(tl.entries[1].rows[1].label, '~/notes/x.txt')
end

T['docs: a .md written is a doc (file name); a plan; edits of .md stay files'] = function()
  local ev = {
    prompt('spec'),
    call('w', 'Write', { file_path = CWD .. '/docs/specs/x-design.md', content = '# X\n' }), result('w'),
    call('e', 'Edit', { file_path = CWD .. '/README.md', old_string = 'a', new_string = 'b' }), result('e'),
    call('p', 'ExitPlanMode', { plan = '\n# Add retries\n\n1. step' }), result('p'),
  }
  local tl = timeline.build(ev, { cwd = CWD })
  eq(kinds(tl.entries[1].rows), { 'doc:x-design.md', 'file:README.md', 'plan:plan: # Add retries' })
  eq(tl.entries[1].rows[1].path, CWD .. '/docs/specs/x-design.md')
  eq({ tl.summary.docs, tl.summary.files }, { 1, 1 })
  eq({ tl.entries[1].counts.doc, tl.entries[1].counts.plan }, { 1, 1 })
end

T['commits from git commit results; failed commands; web'] = function()
  local ev = {
    prompt('commit'),
    call('c', 'Bash', { command = 'git add -A && git commit -m "drawer: no flicker"' }),
    result('c', '[dev (root-commit) a1b2c3d] drawer: no flicker\n 2 files changed'),
    call('c2', 'Bash', { command = 'git commit --amend' }), result('c2', 'nothing to commit'),
    call('t', 'Bash', { command = 'make test\n# again', description = 'Run the tests' }), result('t', 'Fails (2)', true),
    call('u', 'Bash', { command = 'false' }), result('u', '', true),
    call('ls', 'Bash', { command = 'ls' }), result('ls', 'a b'),
    call('f', 'WebFetch', { url = 'https://neovim.io/doc/user/api.html?x=1', prompt = 'p' }), result('f', 'page'),
    call('s', 'WebSearch', { query = 'nvim_win_set_cursor' }), result('s', 'hits'),
  }
  local tl = timeline.build(ev, { cwd = CWD })
  local rows = tl.entries[1].rows
  eq(kinds(rows), { 'commit:a1b2c3d drawer: no flicker', 'failed:Run the tests', 'failed:false',
    'web:neovim.io/doc/user/api.html?x=1', 'web:nvim_win_set_cursor' })
  eq(rows[1].hash, 'a1b2c3d')
  eq(rows[4].url, 'https://neovim.io/doc/user/api.html?x=1')
  eq(rows[5].url, nil)
  eq({ tl.summary.commits, tl.summary.failed, tl.summary.web }, { 1, 2, 2 })
end

T['sidechain: file changes count for the prompt; other rows, prompts and text are left out'] = function()
  local sc = { sidechain = true }
  local ev = {
    prompt('main'),
    prompt('agent task', nil), call('w', 'Write', { file_path = CWD .. '/a.lua', content = 'x' }, sc), result('w', 'ok', false, sc),
    call('b', 'Bash', { command = 'false' }, sc), result('b', '', true, sc),
    text('agent answer'),
    text('main answer'),
  }
  ev[2].sidechain = true
  ev[7].sidechain = true
  local tl = timeline.build(ev, { cwd = CWD })
  eq(#tl.entries, 1)
  eq(kinds(tl.entries[1].rows), { 'file:a.lua', 'outcome:main answer' })
end

T['entries split at prompts; files counted once across entries; times from time_of; first and last'] = function()
  local ev = {
    prompt('one', 100), call('e', 'Write', { file_path = CWD .. '/a', content = 'x' }), result('e'),
    prompt('two'), call('f', 'Write', { file_path = CWD .. '/a', content = 'y' }), result('f'), text('done'),
  }
  local tl = timeline.build(ev, { cwd = CWD, time_of = function(e) return e.ts or (e.kind == 'text' and 300 or nil) end })
  eq(#tl.entries, 2)
  eq({ tl.entries[1].ts, tl.entries[2].ts }, { 100, nil })
  eq(tl.summary.files, 1)
  eq({ tl.first_ts, tl.last_ts }, { 100, 300 })
end

T['an interrupted turn: no outcome row, no crash on a call without a result'] = function()
  local tl = timeline.build({ prompt('go'), call('e', 'Edit', { file_path = CWD .. '/a', old_string = 'a', new_string = 'b' }) }, { cwd = CWD })
  eq(kinds(tl.entries[1].rows), { 'file:a' })
end

T['cached: the same table while the events are unchanged, rebuilt after an append'] = function()
  local s = { cwd = CWD, events = { prompt('one') } }
  local a = timeline.cached(s)
  eq(timeline.cached(s) == a, true)
  s.events[2] = text('answer')
  local b = timeline.cached(s)
  eq(b ~= a, true)
  eq(kinds(b.entries[1].rows), { 'outcome:answer' })
  s.events[2] = text('replaced')
  eq(kinds(timeline.cached(s).entries[1].rows), { 'outcome:replaced' })
end

return T
