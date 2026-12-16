-- Agent-IDE.nvim entry point.
local config = require('agent-ide.config')
local M = {}

local mapped = {} -- global keys this module mapped last: name -> lhs list

---@param opts? table
function M.setup(opts)
  local cfg = config.setup(opts)
  require('agent-ide.ui.highlights').setup()
  require('agent-ide.status').setup()
  require('agent-ide.hidden').load()
  require('agent-ide.names').load()
  require('agent-ide.session.commands').load()
  require('agent-ide.claude.models').load()
  require('agent-ide.prefs').load()
  local keep = type(cfg.trash) == 'table' and tonumber(cfg.trash.keep_days)
  if keep then require('agent-ide.trash').purge_older(keep) end
  require('agent-ide.ui.quit_guard').setup()
  require('agent-ide.sound').setup()
  require('agent-ide.keeper').refresh() -- Claude processes earlier Neovims left running
  require('agent-ide.ui.prompt_sections').register() -- before git: Saved prompts follow Sessions
  require('agent-ide.ui.git_sections').register()
  for name, list in pairs(mapped) do
    for _, lhs in ipairs(list) do pcall(vim.keymap.del, 'n', lhs) end
    mapped[name] = nil
  end
  local keys = type(cfg.keys) == 'table' and cfg.keys or {}
  local globals = {
    toggle = { M.toggle, 'toggle Agents tab' },
    next_waiting = { M.next_waiting, 'next session that needs you' },
    search = { function() M.search() end, 'search all sessions' },
    prompt_history = { function() M.prompt_history() end, 'prompt history' },
    toggle_review = { function() M.toggle_review() end, 'jump between the review and its session' },
    recent = { function() M.recent() end, 'back to the session you were in last' },
  }
  for name, g in pairs(globals) do
    local list = require('agent-ide.util.keys').list(keys[name])
    for _, lhs in ipairs(list) do vim.keymap.set('n', lhs, g[1], { desc = 'Agent-IDE: ' .. g[2] }) end
    mapped[name] = #list > 0 and list or nil
  end
end

function M.toggle()
  require('agent-ide.ui.highlights').setup()
  require('agent-ide.ui.drawer').toggle()
end

---Start a new session with `agent` (or pick an agent when omitted) in the current project.
---@param agent? string
function M.new_session(agent)
  require('agent-ide.ui.highlights').setup()
  require('agent-ide.ui.drawer').new_with_agent(agent ~= '' and agent or nil)
end

---Switch the scope: 'project' (the git repository of the working directory, resolved again on
---every call) or 'all'; opens the drawer when it is not on screen.
---@param kind 'all'|'project'
function M.scope(kind)
  if kind ~= 'all' and kind ~= 'project' then
    return vim.notify('Agent-IDE: scope is "project" or "all"', vim.log.levels.WARN)
  end
  require('agent-ide.ui.highlights').setup()
  local drawer = require('agent-ide.ui.drawer')
  drawer.set_scope(kind)
  local st = drawer.state()
  if not st.tab or vim.api.nvim_get_current_tabpage() ~= st.tab or not st.win then drawer.toggle() end
end

---Open the next session that needs you: waiting for an answer (oldest ask first), then a
---failed, then a finished turn you have not seen. Notifies when there is none.
function M.next_waiting()
  require('agent-ide.ui.highlights').setup()
  require('agent-ide.ui.waiting').next_waiting()
end

---Back to the session you were in last: from a chat the one before it (pressed again, back),
---from anywhere else the last one; its chat opens in the Agents tab.
function M.recent()
  require('agent-ide.ui.highlights').setup()
  require('agent-ide.ui.jump').back()
end

---Pick a prompt (saved prompts of the chat's project, the library, Claude's commands and
---skills) and put it into the current chat's prompt buffer.
function M.prompts() require('agent-ide.prompts.actions').pick() end

---Search titles, prompts and answers of every session (fuzzy with the helper).
---@param opts? { query?: string, kinds?: string[], scope?: 'all'|'project'|'session', project?: table, title?: string }
function M.search(opts) require('agent-ide.ui.search').open(opts) end

---Every prompt you sent, newest first; type to filter.
---@param opts? table as for `search`
function M.prompt_history(opts)
  M.search(vim.tbl_extend('force', { kinds = { 'prompt' }, title = 'Prompt history' }, opts or {}))
end

---Commit graph of the repository of the current context (the chat, diff, drawer row, file or
---working directory); `opts.root` / `opts.dir` pick one.
---@param opts? { root?: string, dir?: string, project?: table }
function M.graph(opts)
  local graph = require('agent-ide.ui.graph')
  if opts and (opts.root or opts.dir) then return graph.open(opts) end
  graph.open_context()
end

---Full diff (every change of the branch in one buffer) of the repository of the current
---context, as `M.graph` finds it; `opts.root` / `opts.dir` pick one, `opts.scope` another scope.
---@param opts? { root?: string, dir?: string, project?: table, scope?: table }
function M.full_diff(opts)
  local fulldiff = require('agent-ide.ui.fulldiff')
  if opts and (opts.root or opts.dir) then
    return fulldiff.open(vim.tbl_extend('keep', opts, { scope = { kind = 'branch' } }))
  end
  fulldiff.open_context()
end

-- The repository of the current context (the one `:AgentsDiff` would open); `cb(root, project)`.
local function review_context(cb)
  local graph = package.loaded['agent-ide.ui.graph']
  local target = require('agent-ide.ui.graph_context').target(graph and graph.state() or nil)
  local dir = target.root or target.dir
  local function notify(msg) vim.notify('Agent-IDE: ' .. msg, vim.log.levels.INFO) end
  if not dir or vim.fn.isdirectory(dir) ~= 1 then return notify('not a git repository: ' .. tostring(dir)) end
  require('agent-ide.git').toplevel(dir, function(top)
    if not top then return notify('not a git repository: ' .. vim.fn.fnamemodify(dir, ':~')) end
    local root = target.root or top
    cb(root, target.project or { key = root, root = root, name = vim.fs.basename(root), is_git = true, sessions = {} })
  end)
end

---`:AgentsReview`: finish the review of the current context's repository: its pending comments
---into the prompt of a session, asked how.
function M.review()
  review_context(function(root, project) require('agent-ide.ui.review_send').done(root, project) end)
end

---`<leader>ar`: from the full diff, to the chat of the review's session (the prompt focused);
---from anywhere else, back to the review of the current context's repository: the full diff of
---the scope of its newest comment, the cursor on it.
function M.toggle_review()
  review_context(function(root, project) require('agent-ide.ui.review_send').toggle(root, project) end)
end

---@return string text for a statusline (percent signs doubled)
function M.statusline() return require('agent-ide.status').statusline() end

---@return string highlight group `AgentIdeLevel1..4`
function M.statusline_hl() return require('agent-ide.status').statusline_hl() end

---@return table lualine component
function M.lualine() return require('agent-ide.status').lualine() end

return M
