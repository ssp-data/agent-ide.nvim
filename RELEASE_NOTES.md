## What has changed?

This release adds a second agent: Antigravity CLI (`agy`) runs next to Claude Code in the same drawer, chat, queue panel, git review and search. You pick the agent when you start a session, and everything you already use for Claude sessions works the same way for Antigravity ones, side by side in the same projects.

**Highlights**

- **Antigravity sessions in every view.** Sessions run through `agy acp` and use the same prompt buffer, permission and question windows, edit diffs, queue panel (timeline, activity, todos, subagents), review comments and footer as Claude's. Rows carry a small `agy` tag and answers are headed `## Antigravity`. Sessions survive quitting Neovim through keepers and reattach, sessions started outside Neovim appear in the drawer, and `gT` continues one in a tmux pane with `agy --resume`.
- **Pick the agent for a new session.** `<leader>A` in the drawer or `:AgentsNew [agent]` chooses the agent and remembers it across folders and restarts; `+ New session` shows `· agy` while Antigravity is the choice. Set `default_agent = 'claude'` or `'agy'` to pin it. An existing Claude session always opens as Claude.
- **Model and thinking level.** `<leader>M` in an Antigravity chat picks the model, then the thinking level (`low` to `xhigh`) when the model has one. The last model and level are remembered per agent.
- **Modes before and during a turn.** `<S-Tab>` switches between `default`, `accept-edits` and `auto` before the first prompt, mid-turn and after a reattach. In `auto`, edits and safe commands go through while destructive commands such as `rm -rf` or `git push` still ask.
- **Quota per agent.** The footer shows each agent's quota: `quota.file` ending in `claude.json` also reads `agy.json` beside it, `quota.files` sets one file per agent, and without a file the plugin falls back to `agy usage --json`.
- **Known limits.** Antigravity sessions have no "running elsewhere" detection and no `X`, `D` trashes only the plugin's own log, search over them matches exact words only, and `/compact` (`<leader>aC`) shows a notice pointing to `gT` because `agy` 1.5.32 never answers it. Other ACP agents (Gemini CLI, opencode, codex-acp) can be configured under `agents` but are less tested.

**Fixes**

- No fixes to behaviour that was in 0.3.1. Agents started by a keeper no longer inherit the keeper's own environment variables, so a Neovim or agent started from inside such a session behaves as one started from a normal shell.

Antigravity is optional: without `agy` on `PATH` the plugin stays Claude only. See the README's "Antigravity (agy)" section for setup and what differs.
