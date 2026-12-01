-- ui/jump.lua: the active sessions across projects and the recent-session history (pure parts).
local eq = MiniTest.expect.equality
local jump = require('agent-ide.ui.jump')

local T = MiniTest.new_set({ hooks = { pre_case = function() jump._reset() end } })

local function ids(list)
  local out = {}
  for i, e in ipairs(list) do out[i] = e.m.id end
  return out
end

local PROJECTS = {
  { key = '/p1', sessions = { { id = 'a' }, { id = 'b' }, { id = 'c' } } },
  { key = '/p2', sessions = { { id = 'd' }, { id = 'e' } } },
}
local STATES = { a = 'busy', b = 'parked', c = 'idle', d = 'waiting', e = 'done' }
local function state_of(id) return STATES[id] or 'parked' end

T['active: every project in order, parked and hidden skipped'] = function()
  eq(ids(jump.active(PROJECTS, state_of)), { 'a', 'c', 'd', 'e' })
  eq(ids(jump.active(PROJECTS, state_of, function(id) return id == 'd' end)), { 'a', 'c', 'e' })
  eq(jump.active(PROJECTS, function() return 'parked' end), {})
  eq(jump.active({ { key = '/p3' } }, state_of), {}) -- a project without a session list
  local list = jump.active(PROJECTS, state_of)
  eq(list[3].p.key, '/p2')
end

T['step: next and previous across projects, wrapping'] = function()
  local list = jump.active(PROJECTS, state_of)
  eq(jump.step(list, 'c', 1).m.id, 'd') -- into the next project
  eq(jump.step(list, 'd', -1).m.id, 'c')
  eq(jump.step(list, 'e', 1).m.id, 'a') -- wraps
  eq(jump.step(list, 'a', -1).m.id, 'e')
  -- from a session not in the list (parked, or none): the first or the last
  eq(jump.step(list, 'b', 1).m.id, 'a')
  eq(jump.step(list, nil, -1).m.id, 'e')
  -- nowhere else to go
  eq(jump.step({ list[1] }, 'a', 1), nil)
  eq(jump.step({}, nil, 1), nil)
  eq(jump.step({ list[1] }, 'x', 1).m.id, 'a') -- from elsewhere to the only active one
end

T['recent: the last other session; toggles between two like tmux'] = function()
  local valid = function() return true end
  eq(jump.recent(nil, valid), nil)
  jump.touch('a')
  eq(jump.recent(nil, valid), 'a') -- from a file: the last one
  eq(jump.recent('a', valid), nil) -- in it already, nothing before it
  jump.touch('b')
  eq(jump.recent('b', valid), 'a')
  jump.touch('a') -- went back
  eq(jump.recent('a', valid), 'b')
  eq(jump._history(), { 'a', 'b' }) -- no duplicates
  eq(jump.recent(nil, valid), 'a')
  -- a session that is gone is skipped
  jump.touch('c')
  eq(jump.recent('c', function(id) return id ~= 'a' end), 'b')
end

T['touch keeps a bounded history'] = function()
  for i = 1, 30 do jump.touch('s' .. i) end
  eq(#jump._history(), 20)
  eq(jump._history()[1], 's30')
end

return T
