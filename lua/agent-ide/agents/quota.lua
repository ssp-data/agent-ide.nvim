-- Quota polling for ACP agents that expose a CLI usage command (e.g. `agy usage --json`).
-- Strictly CLI-only (Rule 5): never reads credentials or calls the network directly.
-- Throttled asynchronously to at most once every POLL_SECONDS.
local status = require('agent-ide.status')

local M = {}

M.POLL_SECONDS = 300

local data = {} -- agent -> { windows = table, updated = epoch }
local polled_at = {} -- agent -> epoch
local inflight = {} -- agent -> boolean

---Parse `agy usage --json` stdout into `{ five_hour = { utilization, resets_at }, seven_day = ... }`.
---@param text string
---@return table|nil windows
function M.parse_agy(text)
  local ok, obj = pcall(vim.json.decode, text or '', { luanil = { object = true, array = true } })
  if not ok or type(obj) ~= 'table' then return nil end
  local cmd = type(obj.command) == 'table' and obj.command or nil
  local d = cmd and type(cmd.data) == 'table' and cmd.data or nil
  local groups = d and type(d.groups) == 'table' and d.groups or nil
  if not groups then return nil end
  local windows = {}
  for i, g in ipairs(groups) do
    if type(g) == 'table' and type(g.buckets) == 'table' then
      local is_primary = i == 1 or (type(g.name) == 'string' and g.name:lower():find('gemini', 1, true) ~= nil)
      for _, b in ipairs(g.buckets) do
        if type(b) == 'table' and type(b.remaining_fraction) == 'number' then
          local used = math.max(0, math.min(1, 1 - b.remaining_fraction))
          local reset = status._parse_time(b.reset_time)
          local base = b.window == '5h' and 'five_hour' or (b.window == 'weekly' and 'seven_day' or nil)
          if base then
            if is_primary then
              windows[base] = { utilization = used, resets_at = reset }
            elseif used > 0.005 then
              -- show 3P group window too when it has non-zero usage
              windows[base .. '_3p'] = { utilization = used, resets_at = reset }
            end
          end
        end
      end
    end
  end
  return next(windows) and windows or nil
end

---Latest cached quota windows and timestamp for `agent`.
---@param agent string
---@return table|nil windows, integer|nil updated
function M.get(agent)
  local e = data[agent]
  if not e then return nil, nil end
  return e.windows, e.updated
end

---Trigger an async quota poll for `agent` if its config defines `quota_cmd` and the throttle passed.
---@param agent string
---@param force? boolean
function M.maybe_poll(agent, force)
  if vim.env.AGENT_IDE_TESTING == '1' and not force then return end
  if not agent or agent == 'claude' or inflight[agent] then return end
  local all = require('agent-ide.config').get().agents
  local cfg = type(all) == 'table' and all[agent]
  local cmd = type(cfg) == 'table' and cfg.quota_cmd
  if type(cmd) ~= 'table' or type(cmd[1]) ~= 'string' or vim.fn.executable(cmd[1]) ~= 1 then return end
  local now = os.time()
  if not force and polled_at[agent] and now - polled_at[agent] < M.POLL_SECONDS then return end
  inflight[agent] = true
  polled_at[agent] = now
  local ok = pcall(vim.system, cmd, { text = true, timeout = 15000 }, function(res)
    vim.schedule(function()
      inflight[agent] = false
      if res.code ~= 0 or type(res.stdout) ~= 'string' then return end
      local windows = M.parse_agy(res.stdout)
      if windows then
        data[agent] = { windows = windows, updated = os.time() }
        status.refresh()
      end
    end)
  end)
  if not ok then inflight[agent] = false end
end

---Test only.
function M._reset() data, polled_at, inflight = {}, {}, {} end
function M._set(agent, windows, updated) data[agent] = { windows = windows, updated = updated or os.time() } end

return M
