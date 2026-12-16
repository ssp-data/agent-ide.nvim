## What has changed?

This release is about finding your way: through what a session did, and between sessions and folders. The queue panel now has a timeline of every prompt you sent and what each one produced, and new keys jump between active sessions of any project, back to the last one, or into a folder no session has run in yet.

![The queue panel's timeline: each prompt with its time, the files it changed, and the first line of its answer](https://github.com/ssp-data/agent-ide.nvim/releases/download/v0.3.1/timeline.png)

**Highlights**

- **Timeline in the queue panel.** `Q` lists every prompt you sent with its time, how long its turn took, and what it produced: files changed with lines added and removed, Markdown files and the plan, commits, failed commands, pages looked up, and the first line of the last answer. `<CR>` or `gd` on a row goes to the file, the commit's full diff or the place in the transcript; `gx` opens a file or page with the system's opener, `p` previews the transcript spot without leaving the panel. The 5 newest prompts are open (`queue.open_prompts`); `za`, `zR`, `zM`, `]]` and `[[` fold and step through them.
- **The queue panel opens with the chat.** It opens alongside every chat that leaves the transcript at least 80 columns (`queue.open`), and stays closed once you close it with `Q`. The timeline sits below the running and queued prompts.
- **Jump across projects.** `]a` / `[a` in the drawer and the chat open the next or previous active session of any project, in the drawer's order. `<leader>a;` returns to the session you were in last from anywhere in Neovim; pressed again in a chat, it toggles between the two.
- **New session in any folder.** `A` in the drawer offers your zoxide folders through `vim.ui.select` and starts a session there, even where no session has run before; a symlinked folder joins the project it points to. `drawer.folders` sets the listing command, or `false` to type a path.
- **See a row's folder.** `K` in the drawer shows the git root or folder a row stands for, and a session's own folder when it is a sub-folder or worktree, in a float you can enter to yank a path.

**Fixes**

- No user-facing bug fixes in this release.

Events now keep the time of their transcript record, so after updating run `make helper`; the helper rebuilds its search index once.
