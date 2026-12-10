-- The queue panel's timeline (session/timeline.lua rendered): a header that folds the section,
-- a line of what the session produced, then each prompt you sent with its time and, when open,
-- what it produced: `✎` files, `▤` docs and the plan, `●` commits, `✗` failed commands, `⌕` web,
-- `→` the first line of its last answer. The latest prompt is open; `za` opens and closes the
-- others. Past half of the panel's height, older prompts wait under `… N earlier prompts`. Pure.
local M = {}

M.MARKS = { file = '✎', doc = '▤', plan = '▤', commit = '●', failed = '✗', web = '⌕', outcome = '→' }

local function dw(s) return vim.fn.strdisplaywidth(s) end

local function hhmm(ts) return os.date('%H:%M', ts) end

-- `Tue 8 Dec`
local function day_label(ts) return os.date('%a ', ts) .. tonumber(os.date('%d', ts)) .. os.date(' %b', ts) end

local function plural(n, one, many) return ('%d %s'):format(n, n == 1 and one or many) end

---How long a turn took, short: `40s`, `3m`, `1h05`.
---@param secs integer
---@return string
function M.duration(secs)
  if secs < 60 then return secs .. 's' end
  if secs < 3600 then return math.floor(secs / 60) .. 'm' end
  return ('%dh%02d'):format(math.floor(secs / 3600), math.floor(secs % 3600 / 60))
end

---The counts after a prompt's text: `✎2 ▤1 ●1 ✗1 ⌕1` (zeros left out; docs and the plan together).
---@param c table entry counts
---@return string
function M.counts(c)
  local parts = {}
  local function put(mark, n) if n > 0 then parts[#parts + 1] = mark .. n end end
  put('✎', c.file); put('▤', c.doc + c.plan); put('●', c.commit); put('✗', c.failed); put('⌕', c.web)
  return table.concat(parts, ' ')
end

---The session's line: `✎9 +140 −38 · ▤1 · ●2 · ✗1 · ⌕2`, nil when there is nothing.
---@param sum table timeline summary
---@return string|nil
function M.summary(sum)
  local parts = {}
  if sum.files > 0 then parts[#parts + 1] = ('✎%d +%d −%d'):format(sum.files, sum.add, sum.del) end
  if sum.docs > 0 then parts[#parts + 1] = '▤' .. sum.docs end
  if sum.commits > 0 then parts[#parts + 1] = '●' .. sum.commits end
  if sum.failed > 0 then parts[#parts + 1] = '✗' .. sum.failed end
  if sum.web > 0 then parts[#parts + 1] = '⌕' .. sum.web end
  return #parts > 0 and table.concat(parts, ' · ') or nil
end

---Rows a prompt produced, appended to `out` with `indent`; targets `{ kind = 'tl', row, entry }`.
---@param add fun(text: string, group: string|nil, row: table|nil, spans: table[]|nil)
function M.rows(add, entry, indent, width)
  local truncate = require('agent-ide.ui.layout').truncate
  for _, r in ipairs(entry.rows) do
    local mark = M.MARKS[r.kind] or '·'
    local tail = r.kind == 'file' and ('  +%d −%d'):format(r.add, r.del) or ''
    local head = indent .. mark .. ' '
    local label = truncate(r.label, math.max(4, width - 1 - dw(head) - dw(tail)))
    local text = head .. label .. tail
    local target = { kind = 'tl', row = r, entry = entry.event }
    local mark_group = (r.kind == 'failed' and 'AgentIdeFailed') or (r.kind == 'commit' and 'AgentIdeSection') or 'AgentIdeAge'
    local spans = { { #indent, #indent + #mark, mark_group } }
    if r.kind == 'outcome' then
      spans[#spans + 1] = { #head, #text, 'AgentIdeAge' }
    elseif tail ~= '' then
      local plus = #head + #label + 2
      local minus = text:find('−', plus, true)
      spans[#spans + 1] = { plus, minus - 1, 'AgentIdeDiffAdd' }
      spans[#spans + 1] = { minus - 1, #text, 'AgentIdeDiffDel' }
    end
    add(text, nil, target, spans)
  end
end

---Lines of the timeline section for timeline `tl`, appended to `out` through `add`.
---@param add fun(text: string, group: string|nil, row: table|nil, spans: table[]|nil)
---@param tl table session/timeline.lua's build
---@param width integer
---@param opts { running?: integer, folds: { open: boolean, prompts: table<integer, boolean>, all?: boolean }, height?: integer, clock: integer }
function M.append(add, tl, width, opts)
  local truncate = require('agent-ide.ui.layout').truncate
  local entries = {}
  for _, e in ipairs(tl.entries) do
    if e.event ~= opts.running then entries[#entries + 1] = e end
  end
  if #entries == 0 then return end
  local folds = opts.folds
  local qk = require('agent-ide.ui.queue_keys')
  local newest = qk.newest(folds, tl, opts.running)
  local function is_open(e) return qk.is_open(folds, tl, opts.running, e.event, newest) end

  add(('─'):rep(math.max(4, width - 1)), 'AgentIdeAge')
  local n = plural(#entries, 'prompt', 'prompts')
  if not folds.open then
    local c = M.summary(tl.summary)
    local counts = ''
    if c then
      c = c:gsub(' %+%d+ −%d+', '')
      counts = ' · ' .. c:gsub(' · ', ' ')
    end
    add('▸ Timeline · ' .. n .. counts, nil, { kind = 'tl_header' }, { { 0, #'▸ Timeline', 'AgentIdeSection' } })
    return
  end
  local span = (tl.first_ts and tl.last_ts) and (hhmm(tl.first_ts) .. '–' .. hhmm(tl.last_ts) .. ' · ') or '· '
  add('▾ Timeline ' .. span .. n, nil, { kind = 'tl_header' }, { { 0, #'▾ Timeline', 'AgentIdeSection' } })
  local sum = M.summary(tl.summary)
  if sum then add(sum, 'AgentIdeAge') end

  -- the newest prompts that fit in half of the panel; the rest under one row
  local first = 1
  if opts.height and not folds.all then
    local budget, used = math.max(3, math.floor(opts.height / 2)), 0
    for k = #entries, 1, -1 do
      local cost = 1 + (is_open(entries[k]) and #entries[k].rows or 0)
      if used + cost > budget and k < #entries then first = k + 1; break end
      used = used + cost
    end
  end
  if first > 1 then
    add('… ' .. plural(first - 1, 'earlier prompt', 'earlier prompts'), 'AgentIdeAge', { kind = 'tl_earlier' })
  end

  local timed = false
  for _, e in ipairs(entries) do timed = timed or e.ts ~= nil end
  local indent = timed and (' '):rep(8) or '  '
  local prev_day = os.date('%Y-%m-%d', opts.clock)
  for k = first, #entries do
    local e = entries[k]
    if e.ts then
      local day = os.date('%Y-%m-%d', e.ts)
      if day ~= prev_day then add(day_label(e.ts), 'AgentIdeAge') end
      prev_day = day
    end
    local time = timed and ((e.ts and hhmm(e.ts) or '     ') .. ' ') or ''
    local head = time .. '✓ '
    local counts = M.counts(e.counts)
    local dur = (e.ts and e.ended and e.ended > e.ts) and M.duration(e.ended - e.ts) or nil
    local tail = counts
    if dur then tail = counts ~= '' and (counts .. ' · ' .. dur) or dur end
    tail = tail ~= '' and ('  ' .. tail) or ''
    -- the duration is the first to go when the prompt's text would get too short
    if dur and width - 1 - dw(head) - dw(tail) < 8 then tail = counts ~= '' and ('  ' .. counts) or '' end
    counts = tail
    local textline = tostring(e.text):match('^%s*([^\r\n]*)')
    local label = truncate(textline ~= '' and textline or '(empty)', math.max(4, width - 1 - dw(head) - dw(counts)))
    local spans = { { 0, #head, 'AgentIdeAge' } }
    if counts ~= '' then
      local at = #head + #label
      spans[#spans + 1] = { at, at + #counts, 'AgentIdeAge' }
      local x = counts:find('✗%d+')
      if x then
        local _, xe = counts:find('✗%d+')
        spans[#spans + 1] = { at + x - 1, at + xe, 'AgentIdeFailed' }
      end
    end
    add(head .. label .. counts, nil, { kind = 'sent', event = e.event }, spans)
    if is_open(e) then M.rows(add, e, indent, width) end
  end
end

return M
