-- Full-parity tests for Antigravity CLI (`agy`) via ACP: two-step model+thinking picker,
-- modes+plan toggle, ask_question & permissions in ask_float, Edit diffs/Timeline/Activity,
-- drawer `<leader>A` & tags, native handoff, external session discovery & session/load,
-- ACP keepers (state + detach/reattach), ACP search, and `agy usage --json` footer quota.
local config = require('agent-ide.config')
local session = require('agent-ide.session')
local mode_ui = require('agent-ide.ui.mode')
local render = require('agent-ide.transcript.render')
local timeline = require('agent-ide.session.timeline')
local activity = require('agent-ide.session.activity')
local tree = require('agent-ide.ui.tree')
local handoff = require('agent-ide.ui.handoff')
local kstate = require('agent-ide.keeper.state')
local discover = require('agent-ide.agents.acp.discover')
local quota = require('agent-ide.agents.quota')
local status = require('agent-ide.status')
local log_mod = require('agent-ide.agents.log')
local search = require('agent-ide.index.search')
local acp = dofile(vim.fn.getcwd() .. '/tests/acp.lua')
local eq = MiniTest.expect.equality

local dir, orig_notify, orig_select, notes

local function wait(pred, ms) return vim.wait(ms or 5000, pred, 10) end

local T = MiniTest.new_set({ hooks = {
  pre_case = function()
    config.setup({ helper = { enabled = false }, keeper = { enabled = false } })
    notes = {}
    orig_notify = vim.notify
    orig_select = vim.ui.select
    vim.notify = function(msg, level) notes[#notes + 1] = { msg = msg, level = level } end
    dir = vim.uv.fs_realpath(vim.fn.tempname()) or vim.fn.tempname()
    vim.fn.mkdir(dir, 'p')
    vim.fn.delete(log_mod.dir(), 'rf')
    discover._reset()
    quota._reset()
    search._reset()
    status._reset()
  end,
  post_case = function()
    for _, s in ipairs(session.all()) do
      if s.log then vim.wait(2000, function() return s.log:idle() end, 10) end
    end
    session._reset()
    vim.notify = orig_notify
    vim.ui.select = orig_select
    vim.uv.os_unsetenv('FAKE_ACP_LOG')
    discover._reset()
    quota._reset()
    search._reset()
    status._reset()
    config.setup({})
    vim.fn.delete(dir, 'rf')
    vim.fn.delete(log_mod.dir(), 'rf')
  end,
} })

local function agy_script(steps, extra)
  local cmd, lg = acp.cmd(steps)
  config.setup({
    helper = { enabled = false },
    keeper = { enabled = false },
    agents = {
      agy = vim.tbl_extend('force', {
        kind = 'acp', cmd = cmd, label = 'Antigravity', tag = 'agy',
        native_cmd = { 'agy', '--resume' },
        modes = { 'default', 'accept-edits', 'auto' }, default_mode = 'default',
        compact = false, discover = true,
      }, extra or {}),
    },
  })
  return lg
end

local function agy_config_options(model, thought, with_thought)
  local opts = {
    { id = 'model', category = 'model', type = 'select', currentValue = model, options = {
      { value = 'gemini-4-neon', name = 'Gemini 4 Neon' },
      { value = 'gemini-4-hydrogen', name = 'Gemini 4 Hydrogen' },
      { value = 'gemini-pro-orchestrator', name = 'Orchestrator' },
    } },
    { id = 'mode', category = 'mode', type = 'select', currentValue = 'default', options = {
      { value = 'default', name = 'Default' },
      { value = 'accept-edits', name = 'Accept edits' },
      { value = 'auto', name = 'Auto' },
      { value = 'plan', name = 'Plan' },
    } },
  }
  if with_thought ~= false then
    table.insert(opts, 2, { id = 'thought_level', category = 'thought_level', type = 'select', currentValue = thought or 'high', options = {
      { value = 'low', name = 'Low' }, { value = 'medium', name = 'Medium' }, { value = 'high', name = 'High' }, { value = 'xhigh', name = 'Extra' },
    } })
  end
  return opts
end

T['two-step <leader>M picker: model -> thinking level when offered; 1 step for Orchestrator'] = function()
  local lg = agy_script(acp.flat(
    { expect = '"initialize"' }, { respond = acp.init_result() },
    { expect = '"session/new"' }, { respond = { sessionId = 'agy-1', configOptions = agy_config_options('gemini-4-neon', 'high', true) } },
    { expect = '"session/prompt"' }, acp.chunk('ok'), acp.end_turn(),
    -- switch to hydrogen (has thought_level)
    { expect = '"session/set_config_option"' }, { respond = { configOptions = agy_config_options('gemini-4-hydrogen', 'high', true) } },
    -- pick thought_level = low
    { expect = '"session/set_config_option"' }, { respond = { configOptions = agy_config_options('gemini-4-hydrogen', 'low', true) } },
    -- switch to orchestrator (no thought_level)
    { expect = '"session/set_config_option"' }, { respond = { configOptions = agy_config_options('gemini-pro-orchestrator', nil, false) } }
  ))
  local s = session.open({ cwd = dir, agent = 'agy' })
  s:send('hi')
  assert(wait(function() return s.state == 'done' end))
  eq({ s.model, s.thought_level, s.capabilities.thought_level }, { 'gemini-4-neon', 'high', true })

  -- Step 1 + Step 2 for Hydrogen -> Low
  local prompts = {}
  vim.ui.select = function(items, opts, cb)
    prompts[#prompts + 1] = opts.prompt
    if opts.prompt == 'Model' then
      cb(items[2]) -- gemini-4-hydrogen
    else
      cb(items[1]) -- low
    end
  end
  local picked
  mode_ui.pick_model(s, function(v) picked = v end)
  assert(wait(function() return picked ~= nil and s.thought_level == 'low' end))
  eq(prompts, { 'Model', 'Thinking level (Gemini 4 Hydrogen)' })
  eq(picked, 'gemini-4-hydrogen (low)')
  eq({ s.model, s.thought_level }, { 'gemini-4-hydrogen', 'low' })
  local mlabel = mode_ui.labels(s)
  eq(mlabel, 'gemini 4 hydrogen (low)')

  -- Orchestrator has no thought_level: finishes in 1 step
  prompts, picked = {}, nil
  vim.ui.select = function(items, opts, cb)
    prompts[#prompts + 1] = opts.prompt
    cb(items[3]) -- orchestrator
  end
  mode_ui.pick_model(s, function(v) picked = v end)
  assert(wait(function() return picked ~= nil end))
  eq(prompts, { 'Model' })
  eq(picked, 'gemini-pro-orchestrator')
  eq({ s.model, s.thought_level, s.capabilities.thought_level }, { 'gemini-pro-orchestrator', nil, false })
  local ins = acp.ins(lg)
  eq(ins[4].params, { sessionId = 'agy-1', configId = 'model', value = 'gemini-4-hydrogen' })
  eq(ins[5].params, { sessionId = 'agy-1', configId = 'thought_level', value = 'low' })
  eq(ins[6].params, { sessionId = 'agy-1', configId = 'model', value = 'gemini-pro-orchestrator' })
end

T['modes cycle (<S-Tab>) and plan toggle (<leader>am) + compact disabled notice on agy'] = function()
  local lg = agy_script(acp.flat(
    { expect = '"initialize"' }, { respond = acp.init_result() },
    { expect = '"session/new"' }, { respond = { sessionId = 'agy-2', configOptions = agy_config_options('gemini-4-neon', 'high', true) } },
    { expect = '"session/prompt"' }, acp.chunk('ok'), acp.end_turn(),
    { expect = '"session/set_config_option"' }, { respond = { configOptions = agy_config_options('gemini-4-neon', 'high', true) } },
    { expect = '"session/set_config_option"' }, { respond = { configOptions = agy_config_options('gemini-4-neon', 'high', true) } },
    { expect = '"session/set_config_option"' }, { respond = { configOptions = agy_config_options('gemini-4-neon', 'high', true) } }
  ))
  local s = session.open({ cwd = dir, agent = 'agy' })
  s:send('hi')
  assert(wait(function() return s.state == 'done' end))
  eq({ s.mode, s.capabilities.plan, s.capabilities.compact }, { 'manual', true, false })
  mode_ui.cycle(s)
  assert(wait(function() return s.mode == 'accept-edits' end))
  mode_ui.toggle_plan(s)
  assert(wait(function() return s.mode == 'plan' end))
  mode_ui.toggle_plan(s)
  assert(wait(function() return s.mode == 'accept-edits' end))
  -- compact gives honest notice without hanging
  require('agent-ide.ui.context_ask').compact(s)
  eq(notes[#notes].msg:find('does not support /compact', 1, true) ~= nil, true)
  local ins = acp.ins(lg)
  eq(ins[4].params.value, 'accept-edits')
  eq(ins[5].params.value, 'plan')
  eq(ins[6].params.value, 'accept-edits')
end

T['transcript Edit diff folds, Antigravity heading, Timeline, and Activity Todos/Subagents'] = function()
  local events = {
    { kind = 'prompt', text = 'fix it', ts = 1000 },
    { kind = 'tool_call', id = 't1', name = 'edit_file', acp_kind = 'edit', ts = 1001,
      input = { file_path = dir .. '/a.lua', old_string = 'old\nline', new_string = 'new\nline\nextra' } },
    { kind = 'tool_result', id = 't1', text = 'ok', is_error = false, ts = 1002 },
    { kind = 'tool_call', id = 't2', name = 'write_file', acp_kind = 'edit', ts = 1003,
      input = { file_path = dir .. '/spec.md', content = '# Spec\nbody' } },
    { kind = 'tool_result', id = 't2', text = 'ok', is_error = false, ts = 1004 },
    { kind = 'tool_call', id = 't3', name = 'run_command', acp_kind = 'execute', ts = 1005,
      input = { command = 'git commit -m "done"', description = 'Commit' } },
    { kind = 'tool_result', id = 't3', text = '[main abc1234] done', is_error = false, ts = 1006 },
    { kind = 'tool_call', id = 't4', name = 'run_command', acp_kind = 'execute', ts = 1007,
      input = { command = 'make test', description = 'Run tests' } },
    { kind = 'tool_result', id = 't4', text = 'failed', is_error = true, ts = 1008 },
    { kind = 'tool_call', id = 't5', name = 'search_web', acp_kind = 'search', ts = 1009,
      input = { query = 'neovim acp' } },
    { kind = 'tool_result', id = 't5', text = 'hits', is_error = false, ts = 1010 },
    { kind = 'tool_call', id = 't6', name = 'update_steps', ts = 1011,
      input = { steps = { { title = 'Step A', status = 'done' }, { title = 'Step B', status = 'in_progress' } } } },
    { kind = 'tool_call', id = 't7', name = 'invoke_subagent', ts = 1012,
      input = { Role = 'Researcher', Prompt = 'check docs' } },
    { kind = 'tool_result', id = 't7', text = 'found', is_error = false, ts = 1013 },
    { kind = 'text', text = 'All done.', ts = 1014 },
  }
  local out = render.render(events, { agent_label = 'Antigravity' })
  eq(vim.tbl_contains(out.lines, '## Antigravity'), true)
  eq(#out.edits, 1) -- edit_file starts open as an Edit fold
  eq(#out.added > 0 and #out.removed > 0 and #out.commands > 0, true)

  local tl = timeline.build(events, { cwd = dir })
  eq(tl.summary, { files = 1, add = 3, del = 2, docs = 1, commits = 1, failed = 1, web = 1 })
  eq(tl.entries[1].rows[1].kind, 'file')
  eq(tl.entries[1].rows[2].kind, 'doc')
  eq(tl.entries[1].rows[3].kind, 'commit')
  eq(tl.entries[1].rows[4].kind, 'failed')
  eq(tl.entries[1].rows[5].kind, 'web')
  eq(tl.entries[1].rows[6], { kind = 'outcome', event = 15, label = 'All done.' })

  local act = activity.replay(events)
  eq(act.todos, { { text = 'Step A', status = 'completed' }, { text = 'Step B', status = 'in_progress' } })
  local ags = activity.agents(act)
  eq({ #ags, ags[1].kind, ags[1].status }, { 1, 'Researcher', 'done' })
end

T['drawer tag, native agy --resume handoff, and ACP keeper state machine'] = function()
  local proj = { { key = dir, name = 'demo', root = dir, is_git = true, activity = 100, sessions = {
    { id = 's1', agent = 'claude', title = 'Claude chat', activity = 100 },
    { id = 's2', agent = 'agy', title = 'Agy chat', activity = 100 },
  } } }
  local t = tree.build(proj, function() return 'parked' end, { [dir] = true }, 100, { open = '▾', closed = '▸', parked = '○' })
  local claude_line, agy_line
  for i, n in ipairs(t.nodes) do
    if n.type == 'session' and n.session.id == 's1' then claude_line = t.lines[i] end
    if n.type == 'session' and n.session.id == 's2' then agy_line = t.lines[i] end
  end
  eq(claude_line:find('Claude chat', 1, true) ~= nil and claude_line:find('claude ·', 1, true) == nil, true)
  eq(agy_line:find('agy · Agy chat', 1, true) ~= nil, true)

  -- native handoff command uses agy --resume <agent_session_id> without stripping ANTHROPIC_API_KEY
  local s = session.open({ cwd = dir, agent = 'agy', agent_session_id = 'agy-ext-9' })
  local cmd = handoff.pane_command(s, 'ch1')
  eq(cmd:find('agy', 1, true) ~= nil and cmd:find('--resume', 1, true) ~= nil and cmd:find('agy-ext-9', 1, true) ~= nil, true)
  eq(cmd:find('ANTHROPIC_API_KEY', 1, true), nil)

  -- ACP keeper state transitions
  local st = kstate.new('acp')
  eq(st.state, 'idle')
  eq(kstate.step(st, 'in', '{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{}}'), true)
  eq(st.state, 'busy')
  eq(kstate.step(st, 'out', '{"jsonrpc":"2.0","id":"a1","method":"session/request_permission","params":{}}'), true)
  eq(st.state, 'waiting')
  eq(kstate.step(st, 'in', '{"jsonrpc":"2.0","id":"a1","result":{}}'), true)
  eq(st.state, 'busy')
  eq(kstate.step(st, 'out', '{"jsonrpc":"2.0","id":3,"result":{"stopReason":"end_turn"}}'), true)
  eq({ st.state, kstate.ends_turn('', st) }, { 'idle', true })
end

T['external session discovery + session/load import + ACP search + agy quota footer'] = function()
  local lg = agy_script(acp.flat(
    { expect = '"initialize"' },
    { respond = { protocolVersion = 1, agentCapabilities = { loadSession = true, sessionCapabilities = { load = {}, resume = {}, list = {} } } } },
    { expect = '"session/load"' },
    { update = { sessionUpdate = 'session_info_update', title = 'External Agy Chat' } },
    { update = { sessionUpdate = 'user_message_chunk', content = { type = 'text', text = 'find zebra bug' } } },
    { update = { sessionUpdate = 'agent_message_chunk', content = { type = 'text', text = 'Fixed the zebra bug.' } } },
    { update = { sessionUpdate = 'usage_update', used = 15000, size = 1048576 } },
    { respond = { configOptions = agy_config_options('gemini-4-neon', 'medium', true) } }
  ))
  local m = discover.parse_entry('agy', { sessionId = 'ext-sid-42', cwd = dir, title = 'External Agy Chat', updatedAt = '2026-12-16T18:00:00Z' })
  eq({ m.id, m.agent, m.agent_session_id, m.external }, { 'ext-sid-42', 'agy', 'ext-sid-42', true })
  -- agy lists every session it ever had; one whose folder is gone (a temp dir) is not shown
  eq(discover.parse_entry('agy', { sessionId = 'gone', cwd = dir .. '/no-such-folder', title = 'x' }), nil)
  local s = session.open({ id = m.id, cwd = dir, agent = 'agy', agent_session_id = m.agent_session_id, external = true, title = m.title })
  local done = false
  s:load(function() done = true end)
  assert(wait(function() return done end))
  assert(wait(function() return s.log and s.log:idle() end))
  eq({ s.external, s.context_tokens, s.thought_level }, { false, 15000, 'medium' })
  eq(vim.tbl_map(function(e) return e.kind end, s.events), { 'prompt', 'text' })
  eq({ s.events[1].text, s.events[2].text }, { 'find zebra bug', 'Fixed the zebra bug.' })
  eq(acp.ins(lg)[2].method, 'session/load')

  -- ACP search finds the imported session (prompt + answer) and loads its context turn
  local res
  search.search({ query = 'zebra', projects_dir = dir .. '/empty-claude' }, function(r) res = r end)
  assert(wait(function() return res ~= nil end))
  eq(#res.hits >= 2, true)
  eq(res.hits[1].agent, 'agy')
  local ctx_first, ctx_evs
  search.context(res.hits[1].path, res.hits[1].event or 1, function(f, e) ctx_first, ctx_evs = f, e end)
  assert(wait(function() return ctx_first ~= nil end))
  eq({ ctx_first, #ctx_evs }, { 1, 2 })

  -- agy usage --json parsing & statusline quota display when focused on agy
  local sample = vim.json.encode({
    command = { name = 'usage', data = { groups = {
      { name = 'Gemini Models', buckets = {
        { window = '5h', remaining_fraction = 0.80, reset_time = '2026-12-16T22:00:00Z' },
        { window = 'weekly', remaining_fraction = 0.90, reset_time = '2026-12-23T18:00:00Z' },
      } },
    } } },
  })
  local wins = quota.parse_agy(sample)
  eq(math.floor(wins.five_hour.utilization * 100 + 0.5), 20)
  eq(math.floor(wins.seven_day.utilization * 100 + 0.5), 10)
  quota._set('agy', wins, 1000)
  status._src.now = function() return 1010 end
  status._src.current = function() return s end
  local line = status.statusline()
  eq(line:find('5h', 1, true) ~= nil and line:find('20%%', 1, true) ~= nil, true)
  eq(line:find('week', 1, true) ~= nil and line:find('10%%', 1, true) ~= nil, true)
end

T['ACP keeper: detach while running, refresh, reattach replays events and continues'] = function()
  local cmd = acp.cmd(acp.flat(
    { expect = '"initialize"' }, { respond = acp.init_result() },
    { expect = '"session/new"' }, { respond = { sessionId = 'agy-k1', configOptions = agy_config_options('gemini-4-neon', 'high', true) } },
    { expect = '"session/prompt"' }, acp.chunk('first reply'), acp.end_turn(),
    { expect = '"session/prompt"' }, acp.chunk('second reply'), acp.end_turn()
  ))
  config.setup({
    helper = { enabled = false },
    keeper = { enabled = true, idle_minutes = 30 },
    agents = { agy = { kind = 'acp', cmd = cmd, label = 'Antigravity', tag = 'agy', keeper = true } },
  })
  local s = session.open({ cwd = dir, agent = 'agy' })
  eq(s:send('turn one'), true)
  assert(wait(function() return s.state == 'done' and s.proc and s.proc.keeper == true end, 8000))
  eq(s.events[#s.events].text, 'first reply')
  -- Detach as if Neovim quit, then reattach from a brand-new Session object (like a new Neovim)
  local id = s.id
  s.proc:detach({})
  s.proc = nil
  session._reset()
  local keeper = require('agent-ide.keeper')
  local refreshed = false
  keeper.refresh(function() refreshed = true end)
  assert(wait(function() return refreshed and keeper.info(id) ~= nil end, 5000))
  eq({ keeper.info(id).protocol, keeper.info(id).agent, keeper.info(id).agent_session_id }, { 'acp', 'agy', 'agy-k1' })
  local s2 = session.open({ id = id, cwd = dir, agent = 'agy', path = log_mod.path('agy', id) })
  local attached = false
  s2:load(function() attached = true end)
  assert(wait(function() return attached and s2:_alive() end, 5000))
  eq(s2:send('turn two'), true)
  assert(wait(function() return s2.state == 'done' end, 5000))
  eq(s2.events[#s2.events].text, 'second reply')
  s2.proc:stop(nil, true)
end

T['<leader>M on a new uncached agy session fetches models, offers thought_level, and chains settings before prompt'] = function()
  -- 1) One-off probe for models_fetch (no prompt)
  local probe_cmd = acp.cmd(acp.flat(
    { expect = '"initialize"' }, { respond = acp.init_result() },
    { expect = '"session/new"' }, { respond = { sessionId = 'probe-1', configOptions = agy_config_options('gemini-4-neon', 'high', true) } }
  ))
  config.setup({
    helper = { enabled = false }, keeper = { enabled = false },
    agents = { agy = { kind = 'acp', cmd = probe_cmd, label = 'Antigravity', tag = 'agy', modes = { 'default', 'accept-edits', 'auto' }, default_mode = 'default' } },
  })
  local s = session.open({ cwd = dir, agent = 'agy' })
  local prompts, picked = {}, nil
  vim.ui.select = function(items, opts, cb)
    prompts[#prompts + 1] = opts.prompt
    if opts.prompt == 'Model' then cb(items[2]) else cb(items[1]) end -- gemini-4-hydrogen -> low
  end
  mode_ui.pick_model(s, function(v) picked = v end)
  assert(wait(function() return picked ~= nil end, 5000))
  eq(prompts, { 'Model', 'Thinking level (Gemini 4 Hydrogen)' })
  eq(picked, 'gemini-4-hydrogen (low)')
  eq(require('agent-ide.prefs').get_agent_model('agy'), 'gemini-4-hydrogen')
  eq(require('agent-ide.prefs').get_thought_level('agy'), 'low')

  -- 2) Set mode to auto before starting, then send: model -> thought_level -> mode MUST complete before session/prompt
  local lg = agy_script(acp.flat(
    { expect = '"initialize"' }, { respond = acp.init_result() },
    { expect = '"session/new"' }, { respond = { sessionId = 'agy-seq', configOptions = agy_config_options('gemini-4-neon', 'high', true) } },
    { expect = '"gemini-4-hydrogen"' }, { respond = { configOptions = agy_config_options('gemini-4-hydrogen', 'high', true) } },
    { expect = '"low"' }, { respond = { configOptions = agy_config_options('gemini-4-hydrogen', 'low', true) } },
    { expect = '"auto"' }, { respond = { configOptions = agy_config_options('gemini-4-hydrogen', 'low', true) } },
    { expect = '"session/prompt"' }, acp.chunk('chained ok'), acp.end_turn()
  ))
  s.adapter = require('agent-ide.agents').get('agy')
  s:set_mode('auto')
  eq(s:send('go'), true)
  assert(wait(function() return s.state == 'done' end, 5000))
  eq({ s.model, s.thought_level, s.mode }, { 'gemini-4-hydrogen', 'low', 'auto' })
  local ins = acp.ins(lg)
  eq(vim.tbl_map(function(m) return m.method end, ins), {
    'initialize', 'session/new', 'session/set_config_option', 'session/set_config_option', 'session/set_config_option', 'session/prompt',
  })
  eq(ins[3].params.configId, 'model')
  eq(ins[4].params.configId, 'thought_level')
  eq(ins[5].params.configId, 'mode')
end

T['active agent persists in prefs across folders and shows on + New session; config.default_agent pins it'] = function()
  local agents = require('agent-ide.agents')
  local prefs = require('agent-ide.prefs')
  eq(agents.default(), 'claude')
  prefs.set('agent', 'agy')
  eq(agents.default(), 'agy')
  local proj = { { key = dir, name = 'demo', root = dir, is_git = true, activity = 100, sessions = {} } }
  local t = tree.build(proj, function() return 'parked' end, { [dir] = true }, 100, { open = '▾', closed = '▸', parked = '○' })
  eq(t.lines[2], '    + New session · agy')
  -- explicit config.default_agent pins it over prefs
  config.setup({ default_agent = 'claude' })
  eq(agents.default(), 'claude')
end

T['mid-turn switch to auto approves open and subsequent safe asks, still asks on risky commands'] = function()
  local auto_opts = agy_config_options('gemini-4-neon', 'high', true)
  auto_opts[3].currentValue = 'auto'
  local lg = agy_script(acp.flat(
    { expect = '"initialize"' }, { respond = acp.init_result() },
    { expect = '"session/new"' }, { respond = { sessionId = 'agy-auto', configOptions = agy_config_options('gemini-4-neon', 'high', true) } },
    { expect = '"session/prompt"' }, -- id = 3
    -- 1) Initial ask in manual mode (emit without blocking so fake can answer set_config_option next)
    acp.tool_call('c1', 'git status && git diff', 'execute'),
    { emit = { jsonrpc = '2.0', id = 'a1', method = 'session/request_permission', params = {
      sessionId = 'agy-auto',
      toolCall = { toolCallId = 'c1', name = 'run_command', kind = 'execute', title = 'git status && git diff', rawInput = { CommandLine = 'git status && git diff' } },
      options = { { optionId = 'allow', name = 'Allow', kind = 'allow_once' }, { optionId = 'deny', name = 'Deny', kind = 'reject_once' } },
    } } },
    -- User switches to auto mid-turn -> responds to set_config_option, plugin auto-approves c1!
    { expect = '"session/set_config_option"' }, { respond = { configOptions = auto_opts } },
    { expect = '"id":"a1"' },
    acp.tool_update('c1', 'completed', { content = { acp.text_content('clean') } }),
    -- 2) Subsequent safe command in same turn (even with BypassSandbox = true and 2>/dev/null): auto-approved
    acp.tool_call('c2', 'npm test 2>/dev/null', 'execute'),
    { request = { method = 'session/request_permission', params = {
      sessionId = 'agy-auto',
      toolCall = { toolCallId = 'c2', name = 'default_api:run_command', kind = 'other', title = 'npm test 2>/dev/null', rawInput = { CommandLine = 'npm test 2>/dev/null', BypassSandbox = true } },
      options = { { optionId = 'allow', name = 'Allow', kind = 'allow_once' }, { optionId = 'deny', name = 'Deny', kind = 'reject_once' } },
    } } },
    acp.tool_update('c2', 'completed', { content = { acp.text_content('pass') } }),
    -- 3) Risky commands in same turn (`rm -rf`, raw `/dev/sda` redirect): STILL ask the user
    acp.tool_call('c3', 'rm -rf build', 'execute'),
    { request = { method = 'session/request_permission', params = {
      sessionId = 'agy-auto',
      toolCall = { toolCallId = 'c3', name = 'run_command', kind = 'execute', title = 'rm -rf build', rawInput = { CommandLine = 'rm -rf build' } },
      options = { { optionId = 'allow', name = 'Allow', kind = 'allow_once' }, { optionId = 'deny', name = 'Deny', kind = 'reject_once' } },
    } } },
    acp.tool_update('c3', 'failed', { rawOutput = 'denied' }),
    acp.tool_call('c4', 'echo x > /dev/sda', 'execute'),
    { request = { method = 'session/request_permission', params = {
      sessionId = 'agy-auto',
      toolCall = { toolCallId = 'c4', name = 'run_command', kind = 'execute', title = 'echo x > /dev/sda', rawInput = { CommandLine = 'echo x > /dev/sda' } },
      options = { { optionId = 'allow', name = 'Allow', kind = 'allow_once' }, { optionId = 'deny', name = 'Deny', kind = 'reject_once' } },
    } } },
    acp.tool_update('c4', 'failed', { rawOutput = 'denied' }),
    acp.chunk('done'), { respond = { stopReason = 'end_turn' }, to = 3 }
  ))
  local s = session.open({ cwd = dir, agent = 'agy' })
  s:send('check repo')
  -- Wait for c1 permission ask in manual mode
  assert(wait(function() return s.state == 'waiting' and #s.pending_permissions == 1 end, 5000))
  eq(s.pending_permissions[1].description, 'git status && git diff')
  -- Switch to auto mid-turn: c1 and c2 (`2>/dev/null`, `kind = 'other'`) auto-approve; c3 and c4 still ask!
  s:set_mode('auto')
  assert(wait(function() return s.state == 'waiting' and #s.pending_permissions == 1 and s.pending_permissions[1].description == 'rm -rf build' end, 5000))
  eq(s:answer(s.pending_permissions[1].request_id, false), true)
  assert(wait(function() return s.state == 'waiting' and #s.pending_permissions == 1 and s.pending_permissions[1].description == 'echo x > /dev/sda' end, 5000))
  eq(s:answer(s.pending_permissions[1].request_id, false), true)
  assert(wait(function() return s.state == 'done' end, 5000))
  eq(s.events[#s.events].text, 'done')
  local answers = vim.tbl_filter(function(m) return m.result and m.result.outcome end, acp.ins(lg))
  eq(vim.tbl_map(function(m) return m.result.outcome.optionId end, answers), { 'allow', 'allow', 'deny', 'deny' })
end

-- The usual flow: send, approve an ask by hand, then <S-Tab> twice (accept-edits, auto) while
-- the turn runs. agy keeps asking for the rest of the turn (it takes the mode at turn start);
-- the plugin answers the safe asks, destructive commands still reach the user.
T['<S-Tab> to auto after a hand-approved ask: safe asks answered, rm -rf and sudo still ask'] = function()
  local opts_of = function(m)
    local o = agy_config_options('gemini-4-neon', 'high', true)
    o[3].currentValue = m
    return o
  end
  local function ask(id, cmd)
    return { request = { method = 'session/request_permission', params = {
      sessionId = 'agy-tab',
      toolCall = { toolCallId = id, name = 'run_command', kind = 'execute', title = cmd, rawInput = { CommandLine = cmd } },
      options = { { optionId = 'allow', name = 'Allow', kind = 'allow_once' }, { optionId = 'deny', name = 'Deny', kind = 'reject_once' } },
    } } }
  end
  local lg = agy_script(acp.flat(
    { expect = '"initialize"' }, { respond = acp.init_result() },
    { expect = '"session/new"' }, { respond = { sessionId = 'agy-tab', configOptions = opts_of('default') } },
    { expect = '"session/prompt"' }, -- id = 3
    acp.tool_call('c0', 'ls'), ask('c0', 'ls'),
    acp.tool_update('c0', 'completed', { content = { acp.text_content('a.txt') } }),
    { expect = '"accept-edits"' }, { respond = { configOptions = opts_of('accept-edits') } },
    { expect = '"value":"auto"' }, { respond = { configOptions = opts_of('auto') } },
    acp.tool_call('c1', 'git status 2>/dev/null'), ask('c1', 'git status 2>/dev/null'),
    acp.tool_call('c2', 'echo hi > out.txt'), ask('c2', 'echo hi > out.txt'),
    acp.tool_call('c3', 'rm -rf build'), ask('c3', 'rm -rf build'),
    acp.tool_call('c4', 'sudo make install'), ask('c4', 'sudo make install'),
    acp.chunk('done'), { respond = { stopReason = 'end_turn' }, to = 3 }
  ))
  local s = session.open({ cwd = dir, agent = 'agy' })
  s:send('clean up')
  assert(wait(function() return s.state == 'waiting' and #s.pending_permissions == 1 end, 5000))
  eq(s:answer(s.pending_permissions[1].request_id, true), true)
  assert(wait(function() return s.state == 'busy' and #s.pending_permissions == 0 end, 5000))
  mode_ui.cycle(s) -- accept-edits
  mode_ui.cycle(s) -- auto
  local seen = {}
  assert(wait(function()
    local p = s.pending_permissions[1]
    if s.state == 'waiting' and p then
      seen[#seen + 1] = p.description
      s:answer(p.request_id, false)
    end
    return s.state == 'done'
  end, 5000))
  eq({ seen, s.mode, s.events[#s.events].text }, { { 'rm -rf build', 'sudo make install' }, 'auto', 'done' })
  local answers = vim.tbl_filter(function(m) return m.result and m.result.outcome end, acp.ins(lg))
  eq(vim.tbl_map(function(m) return m.result.outcome.optionId end, answers), { 'allow', 'allow', 'allow', 'deny', 'deny' })
end

T['resuming a parked agy session restores auto mode before sending the prompt'] = function()
  local auto_opts = agy_config_options('gemini-4-neon', 'high', true)
  auto_opts[3].currentValue = 'auto'
  local lg = agy_script(acp.flat(
    { expect = '"initialize"' },
    { respond = { protocolVersion = 1, agentCapabilities = { loadSession = true, sessionCapabilities = { load = {}, resume = {}, list = {} } } } },
    -- agy's session/resume always resets mode back to default
    { expect = '"session/resume"' }, { respond = { configOptions = agy_config_options('gemini-4-neon', 'high', true) } },
    -- adapter must re-apply auto mode BEFORE sending session/prompt
    { expect = '"session/set_config_option"' }, { respond = { configOptions = auto_opts } },
    { expect = '"session/prompt"' }, acp.chunk('resumed in auto'), acp.end_turn()
  ))
  local s = session.open({ cwd = dir, agent = 'agy', agent_session_id = 'agy-res-1' })
  s.mode = 'auto'
  eq(s:send('continue'), true)
  assert(wait(function() return s.state == 'done' end, 5000))
  eq(s.mode, 'auto')
  local ins = acp.ins(lg)
  eq(vim.tbl_map(function(m) return m.method end, ins), {
    'initialize', 'session/resume', 'session/set_config_option', 'session/prompt',
  })
  eq(ins[3].params, { sessionId = 'agy-res-1', configId = 'mode', value = 'auto' })
end

T['ACP keeper tracks mode and auto-approves safe asks arriving while detached on reattach'] = function()
  local auto_opts = agy_config_options('gemini-4-neon', 'high', true)
  auto_opts[3].currentValue = 'auto'
  -- Verify keeper state tracks mode across responses and notifications
  local st = kstate.new('acp')
  eq(kstate.step(st, 'out', vim.json.encode({ jsonrpc = '2.0', id = 2, result = { configOptions = agy_config_options('gemini-4-neon', 'high', true) } })), true)
  eq(st.mode, 'default')
  eq(kstate.step(st, 'out', vim.json.encode({ jsonrpc = '2.0', method = 'session/update', params = { update = { sessionUpdate = 'current_mode_update', currentModeId = 'auto' } } })), true)
  eq(st.mode, 'auto')

  local cmd, lg = acp.cmd(acp.flat(
    { expect = '"initialize"' }, { respond = acp.init_result() },
    { expect = '"session/new"' }, { respond = { sessionId = 'agy-ka1', configOptions = agy_config_options('gemini-4-neon', 'high', true) } },
    { expect = '"session/prompt"' }, acp.chunk('first'), acp.end_turn(),
    { expect = '"session/set_config_option"' }, { respond = { configOptions = auto_opts } },
    -- Second turn: sent by keeper while detached, asks permission for a safe command
    { expect = '"session/prompt"' },
    acp.tool_call('c1', 'git status 2>/dev/null', 'execute'),
    { request = { method = 'session/request_permission', params = {
      sessionId = 'agy-ka1',
      toolCall = { toolCallId = 'c1', name = 'run_command', kind = 'execute', title = 'git status 2>/dev/null', rawInput = { CommandLine = 'git status 2>/dev/null' } },
      options = { { optionId = 'allow', name = 'Allow', kind = 'allow_once' }, { optionId = 'deny', name = 'Deny', kind = 'reject_once' } },
    } } },
    acp.tool_update('c1', 'completed', { content = { acp.text_content('ok') } }),
    acp.chunk('after reattach'), acp.end_turn()
  ))
  config.setup({
    helper = { enabled = false },
    keeper = { enabled = true, idle_minutes = 30 },
    agents = { agy = { kind = 'acp', cmd = cmd, label = 'Antigravity', tag = 'agy', keeper = true } },
  })
  local s = session.open({ cwd = dir, agent = 'agy' })
  eq(s:send('turn one'), true)
  assert(wait(function() return s.state == 'done' and s.proc and s.proc.keeper == true end, 8000))
  eq(s:set_mode('auto'), true)
  assert(wait(function() return s.mode == 'auto' end, 5000))

  -- Detach handing over a queued prompt; keeper sends it and hits `waiting` on the permission ask
  local id = s.id
  s.proc:detach({ 'turn two' })
  s.proc = nil
  session._reset()
  local keeper = require('agent-ide.keeper')
  assert(wait(function()
    local done = false
    keeper.refresh(function() done = true end)
    vim.wait(500, function() return done end, 10)
    local info = keeper.info(id)
    return info ~= nil and info.state == 'waiting' and info.mode == 'auto'
  end, 8000))

  -- Reattach from a fresh Session: auto-approves the pending ask immediately and finishes the turn
  local s2 = session.open({ id = id, cwd = dir, agent = 'agy', path = log_mod.path('agy', id) })
  local attached = false
  s2:load(function() attached = true end)
  assert(wait(function() return attached and s2.state == 'done' end, 8000))
  eq({ s2.mode, #s2.pending_permissions, s2.events[#s2.events].text }, { 'auto', 0, 'after reattach' })
  local answers = vim.tbl_filter(function(m) return m.result and m.result.outcome end, acp.ins(lg))
  eq(vim.tbl_map(function(m) return m.result.outcome.optionId end, answers), { 'allow' })
  s2.proc:stop(nil, true)
end

T['per-agent quota.file reads sibling agy.json when focused on agy and never shows claude.json'] = function()
  local claude_file = dir .. '/claude.json'
  local agy_file = dir .. '/agy.json'
  local now = 1797450300
  vim.fn.writefile({ vim.json.encode({
    id = 'claude', name = 'Claude Code', updatedAt = '2026-12-16T19:43:25+00:00',
    limits = { { label = 'Session (5-hour)', percent = 0.05 }, { label = 'Weekly (7-day)', percent = 0.39 } },
  }) }, claude_file)
  vim.fn.writefile({ vim.json.encode({
    id = 'agy', name = 'Gemini', updatedAt = '2026-12-16T19:43:27+00:00',
    limits = { { label = 'Session (5-hour)', percent = 0.7148 }, { label = 'Weekly (7-day)', percent = 0.1787 } },
  }) }, agy_file)
  config.setup({ quota = { file = claude_file } })
  eq(status._quota_file_path('claude'), claude_file)
  eq(status._quota_file_path('agy'), agy_file)

  local s_claude = session.open({ cwd = dir, agent = 'claude' })
  local s_agy = session.open({ cwd = dir, agent = 'agy' })
  status._src.now = function() return now end

  -- Focused on Claude: shows 5% / 39%
  status._src.current = function() return s_claude end
  status.statusline()
  assert(wait(function() return status.statusline():find('5%%', 1, true) ~= nil end, 3000))
  eq(status.statusline():find('39%%', 1, true) ~= nil, true)

  -- Switch focus to Agy: shows 71% / 18% from agy.json, NOT Claude's 5%
  status._src.current = function() return s_agy end
  status.statusline()
  assert(wait(function() return status.statusline():find('71%%', 1, true) ~= nil end, 3000))
  eq(status.statusline():find('18%%', 1, true) ~= nil, true)
  eq(status.statusline():find('39%%', 1, true), nil)
end

return T
