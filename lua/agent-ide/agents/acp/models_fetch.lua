-- Ask an ACP agent for its model/mode/thinking-level metadata without starting a chat session:
-- a one-off child in a temp folder that runs `initialize` + `session/new`, records the result
-- into `agents/acp/cache.lua`, and closes cleanly. At most one fetch per agent runs at a time.
local client_mod = require('agent-ide.agents.acp.client')
local cache = require('agent-ide.agents.acp.cache')

local M = {}

M._timeout_ms = 12000

local running = {} -- agent -> { client, dir, cbs, done }
local augroup

local function child_env(extra)
  if type(extra) ~= 'table' or next(extra) == nil then return nil end
  local env = vim.fn.environ()
  for k, v in pairs(extra) do env[k] = v end
  return env
end

---Fetch models, modes, and thinking levels for ACP `agent`; `cb(entry|nil)` on the main loop.
---Joins a fetch already in flight for the same agent.
---@param agent string
---@param cb? fun(entry: table|nil)
function M.fetch(agent, cb)
  if type(agent) ~= 'string' or agent == '' or agent == 'claude' then
    if cb then vim.schedule(function() cb(nil) end) end
    return
  end
  if running[agent] then
    if cb then table.insert(running[agent].cbs, cb) end
    return
  end
  local agents = require('agent-ide.agents')
  local adapter = agents.get(agent)
  local cfg = adapter and adapter.cfg
  if not adapter or type(cfg) ~= 'table' or type(cfg.cmd) ~= 'table' or vim.fn.executable(cfg.cmd[1]) ~= 1 then
    if cb then vim.schedule(function() cb(nil) end) end
    return
  end

  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p', 448)
  local run = { dir = dir, cbs = cb and { cb } or {}, done = false }
  running[agent] = run

  local function finish(entry)
    if run.done then return end
    run.done = true
    if running[agent] == run then running[agent] = nil end
    if run.client then pcall(run.client.stop, run.client, nil, false) end
    pcall(vim.fn.delete, dir, 'rf')
    for _, f in ipairs(run.cbs) do pcall(f, entry) end
  end

  local c = client_mod.start(cfg.cmd, {
    cwd = dir,
    env = child_env(cfg.env),
    timeout_ms = M._timeout_ms,
    on_exit = function() finish(cache.get(agent)) end,
  })
  if not c then return vim.schedule(function() finish(nil) end) end
  run.client = c

  if not augroup then
    augroup = vim.api.nvim_create_augroup('agent-ide.acp.models_fetch', { clear = true })
    vim.api.nvim_create_autocmd('VimLeavePre', { group = augroup, callback = function()
      for _, r in pairs(running) do
        if r.client then pcall(r.client.stop, r.client, nil, true) end
        pcall(vim.fn.delete, r.dir, 'rf')
      end
    end })
  end

  c:request('initialize', {
    protocolVersion = 1,
    clientCapabilities = { fs = { readTextFile = false, writeTextFile = false }, terminal = false },
    clientInfo = { name = 'agent-ide.nvim', version = '0' },
  }, function(err)
    if err or run.done then return finish(nil) end
    c:request('session/new', { cwd = dir, mcpServers = {} }, function(nerr, r)
      if nerr or run.done or type(r) ~= 'table' then return finish(nil) end
      local parsed = require('agent-ide.agents.acp.adapter')._parse_settings(r, adapter.plugin_mode)
      cache.record(agent, {
        models = parsed.models,
        modes = parsed.modes,
        model = parsed.model,
        thought_levels = parsed.thought_levels,
      })
      finish(cache.get(agent))
    end, M._timeout_ms)
  end, M._timeout_ms)

  vim.defer_fn(function() finish(cache.get(agent)) end, M._timeout_ms)
end

---Whether a fetch is in flight for `agent`.
---@param agent string
---@return boolean
function M.busy(agent) return running[agent] ~= nil end

---Test only.
function M._reset()
  for _, r in pairs(running) do
    if r.client then pcall(r.client.stop, r.client, nil, true) end
    pcall(vim.fn.delete, r.dir, 'rf')
  end
  running = {}
end

return M
