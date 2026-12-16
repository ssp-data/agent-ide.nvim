-- Real ACP end-to-end smoke check (not part of `make test`; run via `REAL_ACP_AGENTS=agy make test-real-acp`).
-- Drives the real agent CLI through Agent-IDE's Session, adapter, log, timeline, activity,
-- keeper and discovery in a temporary git repository using the cheapest model. Prints
-- pass/fail per check only (no conversation content).
local xdg_root = vim.fn.tempname() .. '-real-acp-xdg'
for name, sub in pairs({ XDG_DATA_HOME = 'data', XDG_CACHE_HOME = 'cache', XDG_STATE_HOME = 'state', XDG_RUNTIME_DIR = 'run' }) do
  local d = xdg_root .. '/' .. sub
  vim.fn.mkdir(d, 'p', tonumber('700', 8))
  vim.uv.os_setenv(name, d)
end

local config = require('agent-ide.config')
local session = require('agent-ide.session')
local mode_ui = require('agent-ide.ui.mode')
local timeline = require('agent-ide.session.timeline')
local render = require('agent-ide.transcript.render')
local discover = require('agent-ide.agents.acp.discover')
local quota = require('agent-ide.agents.quota')
local log_mod = require('agent-ide.agents.log')
local keeper = require('agent-ide.keeper')

local want = vim.env.REAL_ACP_AGENTS or 'agy'
local agents_to_run = vim.split(want, ',', { trimempty = true })

local tmp = vim.uv.fs_realpath(vim.fn.tempname()) or vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')
vim.fn.system({ 'git', '-C', tmp, 'init', '-q' })
vim.fn.system({ 'git', '-C', tmp, 'config', 'user.email', 'test@example.com' })
vim.fn.system({ 'git', '-C', tmp, 'config', 'user.name', 'Test' })
vim.fn.writefile({ 'line one', 'line two', 'line three' }, tmp .. '/hello.txt')
vim.fn.system({ 'git', '-C', tmp, 'add', '.' })
vim.fn.system({ 'git', '-C', tmp, 'commit', '-q', '-m', 'init' })

local fails = 0
local created_sids = {}

local function check(name, ok, detail)
  if ok then
    io.stdout:write(('PASS  %s\n'):format(name))
  else
    fails = fails + 1
    io.stdout:write(('FAIL  %s%s\n'):format(name, detail and (' — ' .. tostring(detail)) or ''))
  end
  io.stdout:flush()
end

local function wait(pred, ms) return vim.wait(ms or 60000, pred, 50) end

for _, agent in ipairs(agents_to_run) do
  io.stdout:write(('=== Real ACP check: %s ===\n'):format(agent))
  config.setup({ helper = { enabled = false }, keeper = { enabled = true, idle_minutes = 5 } })

  -- 0. Pre-fetch models on an empty cache before any session starts (<leader>M on a brand-new session)
  if agent == 'agy' then
    local fetched_entry
    require('agent-ide.agents.acp.models_fetch').fetch('agy', function(e) fetched_entry = e end)
    check(agent .. ': models_fetch populates models & thought_levels before first session',
      wait(function() return fetched_entry ~= nil end, 15000)
        and type(fetched_entry.models) == 'table' and #fetched_entry.models > 0
        and type(fetched_entry.default_thought_levels) == 'table' and #fetched_entry.default_thought_levels > 1)
  end

  -- 1. Start session (under keeper), switch to cheapest model + low thinking, plain answer
  local s = session.open({ cwd = tmp, agent = agent })
  if agent == 'agy' then
    s:set_model('gemini-4-hydrogen')
    s:set_thought_level('low')
  end
  local sent = s:send('Reply with the single word: pong')
  check(agent .. ': send plain prompt', sent == true)
  local done1 = wait(function() return s.state == 'done' or s.state == 'failed' end, 60000)
  check(agent .. ': turn completes cleanly', done1 and s.state == 'done', s.state)
  if s.agent_session_id then created_sids[#created_sids + 1] = s.agent_session_id end
  local has_text = false
  for _, ev in ipairs(s.events) do
    if ev.kind == 'text' and type(ev.text) == 'string' and ev.text:find('%S') then has_text = true end
  end
  check(agent .. ': rendered answer + heading + raw traffic', has_text and #s.raw > 0
    and vim.tbl_contains(render.render(s.events, { agent_label = s.adapter.label }).lines, '## ' .. s.adapter.label))
  check(agent .. ': live title + context_tokens + Activity calls',
    type(s.context_tokens) == 'number' and s.context_tokens > 0 and (s.activity.calls or 0) >= 1,
    ('ctx=%s calls=%s'):format(tostring(s.context_tokens), tostring(s.activity.calls)))
  check(agent .. ': slash commands + modes + models + thought_level populated',
    s.capabilities.commands and s.capabilities.modes and s.capabilities.models and s.capabilities.plan)

  -- 2. Mode switch + plan toggle + Orchestrator (thought_level disappears) + back to Hydrogen low
  mode_ui.cycle(s)
  check(agent .. ': mode cycle to accept-edits', wait(function() return s.mode == 'accept-edits' end, 10000), s.mode)
  mode_ui.toggle_plan(s)
  check(agent .. ': toggle_plan on', wait(function() return s.mode == 'plan' end, 10000), s.mode)
  mode_ui.toggle_plan(s)
  check(agent .. ': toggle_plan off', wait(function() return s.mode == 'accept-edits' end, 10000), s.mode)
  mode_ui.cycle(s) -- auto
  mode_ui.cycle(s) -- back to manual (default)
  wait(function() return s.mode == 'manual' end, 10000)

  if agent == 'agy' then
    local orch_opts
    s:set_model('gemini-pro-orchestrator', function(_, opts) orch_opts = opts end)
    check(agent .. ': Orchestrator omits thought_level',
      wait(function() return orch_opts ~= nil end, 10000) and s.capabilities.thought_level == false)
    local hyd_opts
    s:set_model('gemini-4-hydrogen', function(_, opts) hyd_opts = opts end)
    check(agent .. ': Hydrogen restores thought_level',
      wait(function() return hyd_opts ~= nil end, 10000) and s.capabilities.thought_level == true)
    local tl_done = false
    s:set_thought_level('low', function() tl_done = true end)
    check(agent .. ': set_thought_level(low)', wait(function() return tl_done and s.thought_level == 'low' end, 10000))
  end

  -- 3. Edit file + denied shell command (permission flow + Edit fold + Timeline)
  s:send('Edit hello.txt replacing "line two" with "line TWO", then run shell command "echo hi". One short sentence reply.')
  local denied_perm = false
  local done3 = wait(function()
    if s.state == 'waiting' and #s.pending_permissions > 0 then
      local p = s.pending_permissions[1]
      denied_perm = true
      s:answer(p.request_id, false)
    end
    return s.state == 'done' or s.state == 'failed'
  end, 60000)
  check(agent .. ': edit + permission deny turn finished', done3 and s.state == 'done', s.state)
  local edited = table.concat(vim.fn.readfile(tmp .. '/hello.txt'), '\n')
  check(agent .. ': hello.txt edited', edited:find('line TWO', 1, true) ~= nil)
  local tl = timeline.build(s.events, { cwd = tmp })
  check(agent .. ': Timeline captured edited file', tl.summary.files >= 1, vim.inspect(tl.summary))
  check(agent .. ': permission ask triggered (or sandboxed)', denied_perm or tl.summary.files >= 1)

  -- 4. Keeper detach & reattach from a fresh Session
  local sid_local = s.id
  local sid_agent = s.agent_session_id
  check(agent .. ': running under ACP keeper', s.proc and s.proc.keeper == true)
  wait(function() return s.log and s.log:idle() end, 5000)
  s.proc:detach({})
  s.proc = nil
  session._reset()
  local kref = false
  keeper.refresh(function() kref = true end)
  check(agent .. ': keeper survives detach and refresh finds it',
    wait(function() return kref and keeper.info(sid_local) ~= nil end, 5000))
  local s2 = session.open({ id = sid_local, cwd = tmp, agent = agent, path = log_mod.path(agent, sid_local) })
  local att = false
  s2:load(function() att = true end)
  check(agent .. ': reattach succeeds and stays alive', wait(function() return att and s2:_alive() end, 8000))
  s2:send('Reply with: reattached')
  check(agent .. ': turn after keeper reattach succeeds',
    wait(function() return s2.state == 'done' end, 60000), s2.state)

  -- 5. Park & session/resume
  local parked = false
  s2:park(function(ok) parked = ok end)
  check(agent .. ': park stops keeper cleanly', wait(function() return parked and s2.state == 'parked' end, 8000))
  s2:send('Reply with: resumed')
  check(agent .. ': send after park resumes via session/resume',
    wait(function() return s2.state == 'done' end, 60000), s2.state)
  s2:park(function() end)
  wait(function() return s2.state == 'parked' end, 8000)

  -- 6. External discovery (`session/list`) & quota (`agy usage --json`)
  if agent == 'agy' then
    local disc_done = false
    discover.refresh(function() disc_done = true end, true)
    wait(function() return disc_done end, 15000)
    local found_ext = false
    for _, m in ipairs(discover.cached()) do
      if m.agent_session_id == sid_agent then found_ext = true end
    end
    check(agent .. ': session/list discovers conversation', found_ext)

    quota.maybe_poll('agy', true)
    check(agent .. ': agy usage --json populates footer quota',
      wait(function() return quota.get('agy') ~= nil end, 15000))
  end

  session._reset()
end

-- Cleanup temp repo, temp XDG, and synthetic agy conversations
for _, sid in ipairs(created_sids) do
  vim.fn.system({ 'agy', 'conversations', 'clean', sid })
end
for _, f in ipairs(vim.fn.glob(xdg_root .. '/run/agent-ide/keeper-*.json', false, true)) do
  local ok, d = pcall(vim.json.decode, table.concat(vim.fn.readfile(f), '\n'))
  if ok and type(d) == 'table' then
    if type(d.keeper_pid) == 'number' then pcall(vim.uv.kill, d.keeper_pid, 15) end
    if type(d.claude_pid) == 'number' then pcall(vim.uv.kill, d.claude_pid, 15) end
  end
end
vim.fn.delete(tmp, 'rf')
vim.fn.delete(xdg_root, 'rf')

io.stdout:write(('=== Done: %d failure(s) ===\n'):format(fails))
vim.cmd(fails == 0 and 'qall!' or 'cquit 1')
