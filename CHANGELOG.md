# Changelog

All notable changes to Agent-IDE.nvim are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses [semantic versioning](https://semver.org/).

## [Unreleased]

### Changed

- The model picker still opens at once with the known models, and now looks for new ones in the background each time (at most once an hour), so a model that came with a Claude Code update is there the next time you open it, also in a parked session. A running session keeps the list of its own Claude.

### Fixed

- Neovim could abort (`grid_line_flush` assertion in Neovim 0.12) when the terminal shrank, for example on a new tmux pane, while the drawer's legend or the search picker was open: both now move or reopen after Neovim's resize instead of during it.
- Antigravity (`agy`) `auto` mode no longer prompts on safe shell commands redirecting to `/dev/null` (`2>/dev/null`, `>/dev/null`, etc.; writes to raw devices like `/dev/sda` still ask), tools reported with `kind = "other"` or a namespaced tool name, resumed sessions where `agy` resets `session/resume` back to `default`, or keeper reattaches with an already-waiting safe ask (keepers now also track the session's active mode across log rollover).

## [0.4.0] - 2026-12-16

### Added

- **Antigravity CLI (`agy`) and ACP agents**: full-parity support for Antigravity CLI (`agy acp`) alongside Claude Code, using the same drawer, chat, prompt buffer, `ask_float` permission and `ask_question` flow, Edit diff folds, Queue panel (Timeline, Activity, Todos via `update_steps`, subagents), inline git review comments, search, native tmux hand-off (`gT` → `agy --resume`), ACP keepers (surviving Neovim quit and reattaching), external session discovery (`session/list` + `session/load` with `session/resume` thereafter), and per-agent footer quota (`quota.file` / `quota.files` with automatic sibling `<agent>.json` lookup beside `claude.json`, falling back to `agy usage --json`).
  - `<leader>A` in the drawer (`keys.drawer.new_agent`) and `:AgentsNew [agent]` pick an agent and remember it in `prefs.json` across folders and restarts (`+ New session` shows `· agy` when active; `default_agent = 'claude'` or `'agy'` pins it).
  - `<leader>M` / `<leader>aM` in an ACP chat runs a two-step picker (pre-fetching available models automatically on new uncached sessions): choose the model first, then the thinking level (`low` / `medium` / `high` / `xhigh`) when the chosen model supports one (models without, such as Orchestrator, finish in one step).
  - Switching mode (`<S-Tab>`) to `accept-edits` or `auto` works before starting a session (chained sequentially before the first prompt), mid-turn, and after keeper reattach (auto-approving safe commands and edits while still asking on destructive commands).
  - Non-Claude session rows show a short tag (`agy · <title>`, `AgentIdeAgent`), and answers are headed `## Antigravity` (`ir` / `ar` text objects follow). Per-agent last model and thinking level are remembered in `prefs.json`, and command lists per `(agent, project)` in `commands.json`.
  - Sessions `agy` lists whose folder no longer exists (temporary folders) are not shown in the drawer. An existing Claude session always opens as Claude, also when Antigravity is the agent new sessions start with.
  - Known limits: no "running elsewhere" detection or `X` for `agy` (it has no `claude agents --json`), `D` trashes only the plugin's log, and search over Antigravity sessions is exact-word only. See the README's "Antigravity (agy)" section.
  - Antigravity ACP v1.5.32 does not send a JSON-RPC response for `/compact`, so `<leader>aC` shows a notice pointing to `gT` for native `/compact` rather than hanging the session.

## [0.3.1] - 2026-12-10

### Added

- `K` in the drawer shows which folder a row stands for, in a float at the cursor (`K` again: into it, to yank a path): its project's git root (or folder without git), and a session's own folder when it is a sub-folder or worktree (`keys.drawer.folder`).
- `A` in the drawer starts a new session in a folder Claude has never run in: it offers your zoxide folders in `vim.ui.select` (fuzzy with a picker such as snacks or fzf-lua) and shows the folder's project at once; a symlinked folder joins the project of the folder it points to, where Claude files the session (`keys.drawer.add_folder`). `drawer.folders` sets the command that lists the folders; `false`, or no zoxide, asks for a path.
- `]a` / `[a` in the drawer and the chat open the next or previous active session (anything not parked: working, waiting, idle, done, failed) of any project, in the drawer's order, also in project scope (`keys.chat.next_active`, `keys.drawer.next_active`). `]s` / `[s` still stay within the project.
- `<leader>a;` goes back to the session you were in last, from anywhere in Neovim (a file, another tab); from a chat it goes to the one before, so pressing it again jumps between the two, like tmux's last-session (`keys.recent`).
- **Timeline** in the queue panel (`Q`): every prompt you sent, with its time and what it produced: the files it changed (`✎`, lines added and removed), the Markdown files and the plan it wrote (`▤`), its commits (`●`), the commands that failed (`✗`), the pages it looked up (`⌕`) and the first line of its last answer (`→`), with a line that counts it all for the session. Each prompt row shows how long its turn took. The 5 newest prompts are open (`queue.open_prompts`); `za` folds a prompt or, on the `Timeline` header, the whole section (remembered in `prefs.json`), `zR` / `zM` all prompts, `]]` / `[[` step prompts. `<CR>` or `gd` on a row goes to it (a file in an editor window at the changed line, a commit's full diff, a call in the transcript), `<leader>gd` opens the branch's full diff on a file, `gx` opens a file or a page with the system's opener, `p` shows the row's place in the transcript while the cursor stays in the panel. Keys under `keys.queue`. The prompt Claude works on shows what it produced so far below it.

### Changed

- The queue panel lists the prompts sent in the timeline, below the running and queued ones, instead of above them.
- The queue panel opens with every chat where the transcript keeps at least 80 columns beside it (`queue.open`; closed with `Q`, it stays closed until `Q` again).
- Events keep the time of their transcript record; the helper's rules version is 4, so after updating, the helper's search index is rebuilt once (`make helper` after pulling).

## [0.3.0] - 2026-11-15

### Added

- **Review comments** in the full diff: `c` on any line opens a small window for a comment to Claude, typed as `BUG: …`, `ISSUE: …`, `NOTE: …`, `DESIGN: …`, `SUGGESTION: …` or `QUESTION: …` (your own kinds under `review.kinds`). Comments show under their line, coloured by kind, in every scope (the uncommitted changes, the branch, its commits, one commit from `Recent commits`), and are kept per work tree in the plugin's state folder across reloads and restarts, never in the repository. `c` on a commented line edits it, `dd` deletes it, `]r` / `[r` step commented lines. The first comment of a review asks which session it is for (the chat under the diff or the project's most recent, a new one, or one from a list). `gs` in the full diff, `gs` or the `review (n)` row in the drawer's `Commits` section, or `:AgentsReview` finishes the review: every pending comment, grouped by commit or scope and each with its path, line and the line's text, goes into the session's prompt above the draft or replacing it (the prompt opens below the diff), or to the clipboard; the comments stay in the diff, marked `↑ in prompt`, until that prompt is sent, so more can be added and `gs` rebuilds the text. `<C-CR>` inside the comment window sends that one comment at once, queued behind a running turn or starting the session. Keys under `keys.full_diff` (`comment`, `delete_comment`, `next_comment`, `prev_comment`, `review`), `keys.review` and `keys.drawer.review`; highlight groups `AgentIdeReview*`. The workflow and a comparison with tuicr, hunk and lumen: `docs/review.md`.

### Changed

- The full diff's winbar names the file under the cursor first, in bold green (`AgentIdeFullDiffFile`), and follows the cursor; a winbar wider than the window is cut after the file name, and the review's session name in it is shortened.
- `<CR>` on the drawer's `review (n)` row goes back to the review (the full diff of the newest comment's scope, the cursor on it), as does `<leader>ar` (`keys.toggle_review`) from anywhere in the project, which in the full diff goes the other way, to the chat of the review's session; `gs` on the row finishes it. The finish dialog has `Discard all comments` (asks first). A review that went out (the prompt sent, or copied) forgets its session, so the next comment asks which session again.
- The `full diff · gd` row of the `Commits` section is a fold: `<CR>` lists the files of the branch's committed changes (the commits scope, which no other row listed), `<CR>` on a file opens the full diff of that scope with the cursor on the file; `gd` on the row opens the full diff as before.
- Full diff from the `Commits` section (its header, the `full diff · gd` row or the `commit graph` row) opens the uncommitted changes first when there are any, else the commits; `gd` on a commit row still opens that commit. The `full diff · gd` row now sits above `commit graph · G`.
- A branch with no commit of its own yet (HEAD still at its fork point) lists `Recent commits` (the last 20) instead of an empty `Commits on branch (0)`; `Changes vs <base>` stays against the base. The full diff's commits scope and the side-by-side view follow the same list.

## [0.2.0] - 2026-11-12

### Added

- Queue panel, more of what a turn does: a `⚠ cache written again` line when a request had to write the conversation to the cache anew (the expensive moment after a pause, a resume or a model switch; not the first request of a new session), the tokens the turn read, wrote and produced, `thinking ~8k` while the model thinks, and after the turn what it weighed at API prices and per model. Claude's todo list (`Todos · 2/5 done`, the item it works on in its own words) and the shells it runs in the background (`Shells`, with their time; stopped when the process ends). Still nothing asks the model.
- Queue panel: below the prompts, what the session weighs and what its turn does: the size of the conversation (`▲ large` from `context.large` tokens on, 200 000 by default; `false` turns the mark off), how long the turn runs and how many requests it made to the model (each one reads the whole conversation again), and every subagent with its type, task, its own context, its tool uses and the tool it runs now, or how long it took. `<CR>` on an agent goes to its call in the transcript. All of it comes from what Claude already sends; nothing asks the model. For a session not run in this Neovim, the agents of its last turn are listed without sizes (`AgentIdeLarge`).
- Queue panel: `e` on a queued prompt opens it in a buffer, and `:w` puts the edited text back in its place in the queue (an empty save takes it out); `dd` deletes a queued prompt (into the unnamed register), `J` / `K` move one down or up.
- A **full diff** view: every change of a branch in one read-only buffer, file by file with a header, the hunks with three lines of context and a fold per file, the way lazygit shows a branch. Four scopes: the branch against your working tree (what `Changes vs <base>` lists), its commits only (`Commits on branch`), one commit, and the uncommitted changes. `gd` on any git row in the drawer opens the scope of that row (a file row puts the cursor on the file), two dimmed `full diff · gd` rows sit in the `Changes` and `Commits` sections, `gd` in the commit graph opens a commit's (and `q` returns to the graph), and `:AgentsDiff` opens the branch of the current context. `<CR>` on a line jumps into the side-by-side diff of that file on that line and `q` there comes back; `]f` / `[f` and `]c` / `[c` step files and hunks, `za`, `z0`, `z9` fold. It reloads with the project's git data, keeping the cursor and your folds (`keys.full_diff`, `keys.drawer.full_diff`, `keys.graph.full_diff`; highlight groups `AgentIdeDiffHunk`, `AgentIdeDiffNote`).
- `Q` (`keys.chat.queue`) also works in the drawer, on any row, and in the queue panel itself: show or hide the panel of the chat; on a session row while no chat is open it opens that session with its panel. The drawer's `?` lists it.
- `r` on a drawer session row names the session: the drawer, the chat's winbar, the buffer names, search results and the footer show your name instead of Claude's title. Kept in the plugin's own `names.json` (`keys.drawer.rename`); Claude's files are not touched. An empty answer brings the title back.
- A **full diff** view: every change of a branch in one read-only buffer, file by file with a header, the hunks with three lines of context and a fold per file, the way lazygit shows a branch. Four scopes: the branch against your working tree (what `Changes vs <base>` lists), its commits only (`Commits on branch`), one commit, and the uncommitted changes. `gd` on any git row in the drawer opens the scope of that row (a file row puts the cursor on the file), two dimmed `full diff · gd` rows sit in the `Changes` and `Commits` sections, `gd` in the commit graph opens a commit's (and `q` returns to the graph), and `:AgentsDiff` opens the branch of the current context. `<CR>` on a line jumps into the side-by-side diff of that file on that line and `q` there comes back; `]f` / `[f` and `]c` / `[c` step files and hunks, `za`, `z0`, `z9` fold. It reloads with the project's git data, keeping the cursor and your folds (`keys.full_diff`, `keys.drawer.full_diff`, `keys.graph.full_diff`; highlight groups `AgentIdeDiffHunk`, `AgentIdeDiffNote`). With [delta](https://github.com/dandavison/delta) installed the patch is coloured by it (syntax colours, a background per changed line, the changed words stronger, your own delta configuration; `git = { delta = 'auto' | false | { command } }`); without it, whole lines take Neovim's `DiffAdd` / `DiffDelete` colours and the changed text inside a modified line its `DiffText` (`AgentIdeFullDiffAdd`, `AgentIdeFullDiffDel`, `AgentIdeFullDiffText`). Colours are drawn for the lines on screen only.
- The chat's winbar shows the size of the conversation beside the model (`~123k`: the input tokens of the session's last request, what the next prompt reads again), live while Claude runs and from the transcript for a parked session (`AgentIdeContext`).
- A send that resumes a parked session with a large conversation asks first: Send, Compact first (`/compact` goes first, the prompt after it) or Cancel. From `context.threshold` tokens on (50 000); `context.confirm_resume = false` turns the question off.
- `<leader>aC` in the chat sends `/compact` (`keys.chat.compact`); behind a running turn it is queued, a parked session is resumed for it.
- Parking a session between turns with a large conversation offers to compact it first, so the next resume reads less (`context.compact_before_park`).
- A compaction in the live stream shows as a `system: compact_boundary` fold, as the history does, instead of an `unknown` fold.
- `]s` / `[s` in the drawer and the chat (transcript and prompt) open the next or previous session of the same project, in the drawer's order, and the drawer's cursor follows (`keys.drawer.next_session` and `keys.chat.next_session`, `prev_session`; focus stays in the pane you pressed it in).
- Omarchy bar widget: clicking a session also switches to the workspace of, and focuses, the terminal window that shows tmux, and switches that tmux client to the session's exact session, window and pane.

- The removed and added lines of an `Edit` fold in a transcript are red and green (`AgentIdeDiffDel`, `AgentIdeDiffAdd`), also inside a subagent fold and in the search preview. `gd` on the fold opens the file's branch diff, as before.
- An `Edit` fold shows the edit as a diff instead of the whole old and new text: unchanged lines stay as context (three around each change, the rest counted), only the changes are `-` and `+`, and inside a changed line the text that differs is marked with its colour as the background (`AgentIdeDiffDelText`, `AgentIdeDiffAddText`). `Edit` folds start open in the chat and the search preview, so the changes are seen as they come; the other tool folds stay closed.
- The command in a `Bash` fold has its own colour (`AgentIdeCommand`, linked to `Special`), so it stands apart from its output.
- Colour codes in tool output (`make test`, `git`, `cargo`) are shown as colours and bold, as a terminal shows them, instead of `^[[1m` noise. The colours follow the colorscheme's terminal palette; the raw view (`gr`) keeps the exact bytes.
- Background tasks (an async subagent, a shell run in the background) show as `task started: <description>` and `task completed: <description>` folds with the summary, tokens, tool uses and duration, instead of `unknown: system/task_started` folds of raw JSON. Foreground tasks no longer add a fold: their tool call already shows them.
- The prompt window names the session it sends to: a dim `↑ <title> · <model>` on its winbar (`AgentIdePromptLabel`; `chat.prompt_label = false` turns it off). When another session's transcript is put into the window above (`:b`, a jump), the prompt below follows it; while you type it stays and the label warns in `AgentIdePromptOther`.

### Changed

- Claude's asks (permissions, questions, plans) open in a window of their own: the question on its own rows at the top (`Allow Bash?`, Claude's description of the call, the whole command or the diff, wrapped, up to 12 lines and the rest counted), a rule, then the numbered choices. `j`/`k` and `<CR>`, or `1`-`9`, pick; `q` or `<Esc>` cancels. Pickers such as Snacks showed the question only as a cut title. `chat.ask_picker = 'select'` keeps your `vim.ui.select`, with the question as its prompt (`Allow Bash: npm test? Run the tests`, cuts marked `(+2 lines)` or `…`), repeated on the message line (`AgentIdeAskQuestion`, `AgentIdeAskBody`, `AgentIdeAskMore`, `AgentIdeAskRule`, `AgentIdeAskNumber`).
- A failed turn's error line adds the API status in words and why the turn ended (`API error 529: Anthropic is overloaded; ended: api_error`), after Claude's own text.
- The queue panel lists every prompt sent, the first one too, instead of the last five, and opens at the end.
- The footer no longer shows the model: the chat's winbar and the prompt window's label name it.
- Plan mode has its own key: `<leader>am` turns it on, and off again back to the mode you had before (`keys.chat.plan`). `<S-Tab>` now cycles manual, acceptEdits and auto (`claude.modes`; add `'plan'` to have it there again), and in plan mode it leaves plan.

### Fixed

- Picking a model in one session no longer changes another one: a session that has answered before shows, and resumes with, the model of its own last answer (read from its transcript) instead of the model last used anywhere. The last used model is now only what new sessions start with.
- `<leader>ay` opens a permission, question or plan again after its picker went away without an answer (closed by a focus change, say). Before, the ask stayed blocked until you left the chat and came back.
- `<S-Tab>` no longer gets stuck on a mode Claude refuses, for example leaving plan mode while a turn runs. The cycle skips the refused mode and asks for the next one; it stops when it is back at the mode in effect.
- Opening a session whose Claude another Neovim drives shows the "another Neovim drives this session" warning once and then the transcript from disk. Before, it kept trying to attach, so the warnings piled up and covered the screen.
- Hand-off to native Claude (`gT`): a bare `claude` in the configured command is resolved through Neovim's own `$PATH` before the tmux pane runs it. The pane used to inherit the tmux server's environment, where `claude` can resolve to a different binary (a version manager's wrapper, say) that never starts.

## [0.1.0] - 2026-11-10

First public version.

### Added

- **Drawer** (`:Agents`, `<leader>aa`): every Claude Code session on the machine, grouped by git repository (sub-folders and worktrees fold into one project), with title, age and live state: input required, running, done, failed, idle, parked. Right-aligned state words such as `permission: Bash`, `done, unread`, `tmux 2.1`. Works for folders without git too.
- **Chat in native buffers**: a prompt buffer to write with your own Vim setup and a read-only markdown transcript; streaming answers; tool calls, thinking and subagents as folds; an answer text object (`ir` / `ar`); prompt history; attach files with `@`; send with `<C-CR>` or `<leader><CR>`.
- **Command menu** on `/` in the prompt: Claude's commands and skills, narrowed fuzzily as you type, plus the plugin's own `/model` and `/copy`.
- **Permissions** inside Neovim: allow, deny, and Claude's own suggestions; questions and plans are answered the same way. Requests never open while you type; `<leader>an` jumps to the next session that needs you.
- **Model and permission mode** switching (`<leader>aM`, `<S-Tab>`), interrupt (`<C-c>`), park a session, and hand a session over to the native Claude screen in a tmux pane and back (`gT`, `<leader>aT`).
- **Chat header**: state in the drawer's colours, project, title, the model in italic and the permission mode as a badge.
- **Raw view** (`gr`): the exact JSON lines sent and received for a session.
- **Git review**: per project, the changes against the branch base and the commits on the branch; a side-by-side diff view on the real file with next/previous file and "this commit only"; `gd` on an edit in the transcript opens its diff; `glg` opens lazygit.
- **Commit graph** (`G` in the drawer, `:AgentsGraph`): branches and merges drawn with coloured lanes and badges for branches, tags and `HEAD`; `<CR>` on a commit lists its files, `<CR>` on a file opens that commit's diff.
- **Search** (`<leader>as`, `s` in the drawer): fuzzy search over titles, prompts, answers and tool calls of all sessions, and a history of every prompt you sent; a preview that highlights every query word and steps through matches with `]n` / `[n`; opening a hit lands on the match in the transcript.
- **Reusable prompts**: a Prompts node with skills and commands and a prompt library (a folder of markdown files, with groups); saved prompts per project (`:w` / `ZZ` in the prompt buffer); save to the library with `<leader>W`.
- **Footer**: a statusline component (lualine or any statusline) with the overall state in four levels, the model, and quota used in the 5-hour and weekly windows; an optional `quota.file` to show the limits another tool wrote.
- **Omarchy bar widget** showing the same four levels with a count, including sessions running in terminals.
- **Rust helper** (`make helper`) for fast scanning, fuzzy search and file watching, with a Lua fallback when it is not built.
- Help in every view with `g?` (also `?` in the drawer), searchable with `/`.
- Icons: a minimal look with a Nerd Font by default, `icons_style = 'plain'` otherwise.
- **Hide a session** with `H` on its row: it moves into a collapsed, dimmed `Hidden (n)` group of its project; `H` there shows it again. A hidden session that needs you (waiting, working, done unread, failed) is listed with the others while that lasts. Kept in `hidden.json`, shared by several Neovims.
- **Delete an inactive session** with `D` (after a confirm): what Claude keeps of it moves into the plugin's trash. `:AgentsTrash` restores a session or deletes it for good, `:AgentsTrash empty` deletes everything in the trash for good. The trash keeps the whole session, prompts and answers included, until you empty it; `trash = { keep_days = 30 }` purges older entries at setup, by default nothing is purged.
- **Collapse and expand all** in the drawer with `z0` and `z9`.
- **Project scope** (`scope = 'project'` in `setup()`, `:Agents project`, `:Agents all`, `<S-Tab>` in the drawer): the drawer, search, `<leader>an` and the footer show one repository; a dimmed last line says when a session of another project needs you.
- **Legend** of the state marks at the bottom of the drawer; `gL` shows or hides it, `drawer = { legend = false }` starts with it hidden.
- **Session keys on a drawer row**: `<leader>aM`, `<C-c>` (asks first), `gT` and `gr` act on that session as in its chat, without opening it.
- **Close terminal sessions**: `X` on a row of a Claude running in a tmux pane types Claude's own exit (Ctrl-C twice) into that pane after a confirm and a fresh check that this Claude is the pane's foreground program; `:AgentsCloseIdle` does it for every idle one (in project scope for that project, `:AgentsCloseIdle!` for all).
- **Buffer names**: the chat's buffers are named after the session (`agents://<project>/<title>`, `… · prompt`), so a tabline, a bufferline and `:ls` show them instead of `[No Name]`; they follow the title.
- **Help you can filter**: `?` / `g?` open the keys of a view as a palette with a query line; typing narrows the list fuzzily, `<CR>` presses the selected key in the window you came from.
- **Drafts kept on disk**: the text of a prompt buffer is written to `stdpath('state')/agent-ide/drafts/<session id>.md` as you type and when you leave; it comes back when the session's prompt opens again (also after a crash), and `+ New session` takes over a draft left for an unsent new session of the project. A send, `:q!` and a deleted session remove it.
- **The model before the first prompt**: the winbar and the footer name the model a session will start with (picked for it, else `claude.model`, else the model last used here, kept in `prefs.json`, else Claude's default); new and resumed sessions start with it.
- **Commit graph row**: an expanded `Commits` section starts with a dimmed `commit graph` row; `<CR>` opens the graph.
- **Uncommitted row**: right below it, `uncommitted (n)` lists what is not committed yet (working tree and index against `HEAD`, untracked files included); `<CR>` on a file diffs it against `HEAD`.
- `y` on a session row in the drawer yanks the last prompt sent in it.
- Every drawer key is configurable under `keys.drawer` (a key, a list of keys, or `false`).
- The legend toggle (`gL`, `<leader>aL`) is remembered across restarts (`prefs.json`).
- The prompt window wraps long lines (`wrap`, `linebreak`).
- The idle mark is a filled `●` in mid grey instead of green (green read as running); parked stays the hollow `○` in the dim comment colour.
- **Background sessions**: every Claude the plugin starts runs under a keeper, a small detached headless Neovim that owns its pipes, so quitting Neovim (or a crash) leaves it running; queued prompts are handed over and sent at the end of each turn. A new Neovim lists such sessions as `background` (or `input` when one waits for you) and reattaches when you open or send to one: the transcript, the text that was streaming, open asks, model, mode and state come back as they were. An idle Claude with no Neovim attached is closed after `keeper.idle_minutes` (30). The quit guard no longer asks. `keeper = { enabled = false }` keeps Claude a child of Neovim.
- **Queue panel** (`Q` in the chat): the session's prompts as a timeline, sent, running and queued; `x` takes a queued prompt back into the prompt buffer, `<CR>` jumps to a sent one in the transcript.
- A soft chime when a session needs you (`sound = { waiting = true, chime = 'two', cmd = nil }`; five to choose from: two, soft, bell, rising, pop; `:AgentsChime <name>` plays one; played through pw-play, paplay, aplay or afplay).
- Claude's own text in a transcript starts with a `●` (`AgentIdeAnswerMark`, virtual text), so what it tells you stands out from the tool folds, also while it streams and in the search preview.

### Changed

- The `/` menu lists Claude's commands and your skills from the first keystroke in a new session (the last list seen for the project, kept in `commands.json`).
- `+ New session` pressed again while the new session has sent nothing brings it back with its draft instead of starting another (`2<CR>` starts a separate one).
- `@` puts the file reference where you typed it (mid-line as `@<path>`, on an empty line as an `[attach]` line), types a plain `@` inside a fenced code block, and keeps up with fast typing.
- `<Up>` on the first line and `<Down>` on the last step through the prompt history in insert mode too.
- The model picker lists every model Claude Code offers, with names and descriptions (`Fable 5.2 — … (claude-fable-5-2)`), and marks the current one; the winbar and the footer name the model the same way (`fable 5.1`). `claude.models` now defaults to Claude's own list (kept in `models.json`); a list you set is used as given.
- New default keys in the drawer: `z0` / `z9` collapse and expand all (were `zM` / `zR`); `gT` or `<leader>aT` goes to tmux (jumps to the pane of a session running elsewhere, else continues the session in native Claude in a tmux pane; were `gp` and `<leader>at`); `S`, `<leader>ff` or `<leader>S` search the project (was `s`); `sP` parks (was `x`); `D` also deletes a prompt file (was `d`); `G` opens the commit graph (was `gG`); `<S-Tab>` flips the scope (was `gs`; on a session row it no longer cycles the permission mode, which stays the chat's `<S-Tab>`); `sL` copies a saved prompt into the library (was `L`); `gL` or `<leader>aL` toggle the legend. In the chat, `<leader>M` also picks the model and `gT` / `<leader>aT` continue in native Claude (`gT` in the transcript only). In the search picker `<C-f>` picks what to search (was `<C-t>`, a common tmux prefix).
- A prompt row key (edit, rename, delete, yank, to library) acts on its rows even when a drawer key has the same lhs; elsewhere the drawer key acts.

### Fixed

- `/` typed in a burst (fast typing, a macro, `.`) after other text no longer prepares the command menu; it opens only on an empty line.
- Moving into a long transcript no longer freezes Neovim for minutes when a markdown render plugin sets `conceallevel` (treesitter checked every line of the buffer one by one; a 20 000-line session took minutes, now milliseconds).
- `X` right after a Claude restarted in its pane no longer says it cannot reach the session: it asks and then checks the pane itself.

### Notes

- Claude runs through the Claude Code CLI on your subscription; an `ANTHROPIC_API_KEY` in the environment is not passed on.
- The plugin sends nothing over the network and reads no credentials.
- Other agents (Codex, Gemini, opencode) are planned and not included yet.
