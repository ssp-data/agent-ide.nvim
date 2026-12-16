if vim.g.loaded_agent_ide then return end
vim.g.loaded_agent_ide = true

vim.api.nvim_create_user_command('Agents', function(o)
  if o.args == '' then return require('agent-ide').toggle() end
  require('agent-ide').scope(o.args)
end, { nargs = '?', desc = 'Agent-IDE: toggle the Agents tab; `project` / `all` switch the scope',
  complete = function(lead)
    return vim.tbl_filter(function(w) return vim.startswith(w, lead) end, { 'project', 'all' })
  end })

vim.api.nvim_create_user_command('AgentsNew', function(o)
  require('agent-ide').new_session(o.args)
end, { nargs = '?', desc = 'Agent-IDE: start a new session with a chosen agent',
  complete = function(lead)
    return vim.tbl_filter(function(w) return vim.startswith(w, lead) end, require('agent-ide.agents').names())
  end })

vim.api.nvim_create_user_command('AgentsSearch', function(o)
  require('agent-ide').search({ query = o.args })
end, { nargs = '*', desc = 'Agent-IDE: search all sessions' })

vim.api.nvim_create_user_command('AgentsGraph', function() require('agent-ide').graph() end,
  { desc = 'Agent-IDE: commit graph of the current project' })

vim.api.nvim_create_user_command('AgentsDiff', function() require('agent-ide').full_diff() end,
  { desc = 'Agent-IDE: full diff of the current project\'s branch' })

vim.api.nvim_create_user_command('AgentsReview', function() require('agent-ide').review() end,
  { desc = 'Agent-IDE: finish the review of the current project: its comments into the prompt of a session' })

-- In project scope only that project's sessions; `!` means every project.
vim.api.nvim_create_user_command('AgentsCloseIdle', function(o) require('agent-ide.ui.tmux_close').command(o.bang) end,
  { bang = true, desc = 'Agent-IDE: close every Claude idle in a tmux pane (asks first; ! for all projects)' })

vim.api.nvim_create_user_command('AgentsTrash', function(o)
  require('agent-ide.ui.delete').command(o.args)
end, { nargs = '?', complete = function() return { 'empty' } end, desc = 'Agent-IDE: restore or purge deleted sessions' })

vim.api.nvim_create_user_command('AgentsChime', function(o) require('agent-ide.sound').command(o.args) end,
  { nargs = '?', desc = 'Agent-IDE: play a chime to hear it (two, soft, bell, rising, pop)',
    complete = function(lead)
      return vim.tbl_filter(function(w) return vim.startswith(w, lead) end, require('agent-ide.sound').NAMES)
    end })

-- AGENT_IDE_WATCHDOG=1 nvim: log where Lua is when Neovim freezes (util/watchdog.lua)
if vim.env.AGENT_IDE_WATCHDOG and vim.env.AGENT_IDE_WATCHDOG ~= '' and vim.env.AGENT_IDE_WATCHDOG ~= '0' then
  require('agent-ide.util.watchdog').start(tonumber(vim.env.AGENT_IDE_WATCHDOG) or 5)
end
