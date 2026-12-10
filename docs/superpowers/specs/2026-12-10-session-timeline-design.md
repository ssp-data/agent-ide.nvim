# Session timeline in the queue panel

Status: draft for the owner's approval.

## Intent

The queue panel (`Q`) shows how a turn is going (prompts, size, requests, todos, agents, shells) but not what the session *did* or *produced*. When you come back to a session, or watch one, you want to see at a glance, in order and with times: what you asked, which files changed, which docs and commits came out, what failed, what was looked up, and how each prompt ended. And you want to jump from any of those straight to the thing itself.

The inspiration was a GUI agent app's session history. This is the same idea in a terminal: a column of short rows with marks, folds and Vim keys.

## Goals

- A **Timeline** section in the queue panel. It replaces the `✓` sent-prompt rows: each sent prompt becomes a timeline entry with its time and, below it, the things it produced.
- Only rows that explain what was done or produced. No reads, greps, globs or successful ad-hoc shell calls.
- Folding: the whole section toggles with `za` on its header (collapsed to one line, so the Session, Todos, Agents and Shells sections come into view), and each prompt toggles with `za` on its row.
- Jumps: `gd` to the thing in Neovim, `gx` to open it outside, `<CR>` the panel's primary action.
- One summary line of the session's artifacts above the entries.

## Non-goals

- No new data sources: everything comes from the session's events (`s.events`) and the activity already kept. No git queries for the timeline itself; nothing asks the model.
- No cross-session timeline (the drawer stays the place for that).
- No timeline in the drawer or a new right-hand window. The panel stays on the left of the transcript.
- No editing of history, no export.

## Anti-goals

- A timeline that is a second transcript. If it lists every tool call, it has failed.
- Anything that makes a long session's panel slow to redraw (the panel ticks once a second while a turn runs).
- A summary that hides that something is missing. The timeline is an index into the transcript, which keeps everything (rule 1).

## What it looks like

Panel width is 36 columns (`queue.lua` `M.WIDTH`).

```
Queue · 1 waiting
◐ add retry to fetch_models
1. update the README
──────────────────────────────────
Timeline · 14:02–15:40 · 6 prompts
✎9 +140 −38 · ▤1 · ●2 · ✗1 · ⌕2
14:02 ✓ fix the drawer flicker  ✎2 ▸1
14:31 ✓ write a spec for timeline  ▤1
14:55 ✓ commit it                  ●1
15:20 ✓ why does test X fail    ✗1 ⌕1
        ✗ make test
        ⌕ neovim docs: nvim_win…
        → The fixture lost its …
──────────────────────────────────
Session  ~84k
  turn 2m10s · 14 requests
…Todos, Agents, Shells as today
```

Collapsed section:

```
▸ Timeline · 6 prompts · ✎9 ●2 ✗1
```

Order: the queue part (running prompt, queued prompts) stays on top, as today. The timeline follows, oldest first, then the existing activity sections. The running prompt does not appear in the timeline until its turn has ended. What it produced so far is shown in the open entry under the running row. (Builder: putting the running turn's rows under `◐` in the queue part is acceptable too, if it reads better.)

### Rows under a prompt

| Mark | What | From | Label |
|---|---|---|---|
| `✎` | file changed | `Edit`, `MultiEdit`, `Write`, `NotebookEdit` tool calls | path relative to the session's cwd, `+a −r` lines |
| `▤` | doc or plan | a `Write` of a `.md` file; `ExitPlanMode` (the plan) | file name; `plan` |
| `●` | commit | a `Bash` call whose command runs `git commit` and whose result has `[<branch> <hash>] <subject>` | short hash, subject |
| `✗` | failed command | a `Bash` call whose result has `is_error` | the command's first line (or its `description`) |
| `⌕` | web | `WebFetch` (url), `WebSearch` (query) | host + path, or the query |
| `→` | outcome | the turn's last assistant `text` event | its first non-empty line |

- One row per file per prompt: several edits of one file add up (`+a −r` summed). `+a −r` counts lines of `new_string` / `old_string` (`content` for `Write`, which counts as all added). It is what Claude sent, not a git diff. A call whose result is an error adds no row (a failed edit changed nothing).
- A `.md` file that was written goes under `▤`, not `✎`, so specs and notes stand out.
- Subagent (`sidechain`) events: their file changes count for the prompt that started them. Their other rows are left out: the Agents section covers them.
- The prompt's own row carries the counts of its rows (`✎2 ▸1`). `✗` and `●` are always counted. Counts with zero are left out.
- A prompt with nothing to show (a question answered in text) shows only `→`.

### The summary line

`✎<files> +<a> −<r> · ▤<n> · ●<n> · ✗<n> · ⌕<n>` over the whole session. Files are counted once across prompts. Zero parts are left out. With nothing at all, there is no line.

### Times

`HH:MM` of the prompt (local time), and the header's span from the first prompt to the last event. A prompt on another day than the previous one gets a date row above it (`Tue 8 Dec`). A prompt without a time (see below) shows `     ` (blank, same width).

## Timestamps: the one change outside the panel

Events carry no time today. Claude writes an ISO 8601 `timestamp` on every transcript record, but both parsers drop it.

- `transcript/parse.lua` and `helper/src/events.rs`: every event of a record gets `ts` (integer seconds since the epoch, UTC) from the record's `timestamp` when it parses. Otherwise no `ts`. Both parsers behave the same. Bump `RULES_VERSION` in both (3 → 4) and extend the parity fixtures with records with, without and with a malformed timestamp. The version bump makes the helper rebuild its search store once, and the CHANGELOG says so.
- Live stream (`claude/stream.lua`, through `message_events`): stream messages have no timestamp. The session keeps the arrival time of each event in a weak-keyed side table (`Session:time_of(ev)`), so live events stay exactly what Claude sent. A reloaded transcript then carries Claude's own times.
- Fidelity: `ts` is added and nothing is changed. The raw view is unaffected.

## Folding

- The panel renders, it does not use Vim folds. `M.layout` takes a collapsed state: `{ section = bool, prompts = { [event index] = bool } }` and the panel height.
- `za` on the header toggles the section, and on a prompt row toggles that prompt. `zo` and `zc` open and close. `zR` and `zM` open and close all prompts. On any other row, `za` toggles the prompt the row belongs to.
- Defaults: the latest finished prompt is open, older ones are closed. A prompt you opened or closed yourself keeps your choice.
- Long sessions: when the prompt rows would take more than half the panel's height, only the newest that fit are listed, under a row `… N earlier prompts`; `za` or `<CR>` on it lists them all.
- The section's collapsed state is remembered in `prefs.json` (`timeline`, boolean, like `legend`). The per-prompt state lives per session in memory only.

## Keys

All of them go through `util/keys.lua` (a key, a list, or `false`) under the panel's keys in `config.lua`, appear in the panel's `g?` help and in the README key table.

| Row | `gd` | `gx` | `<CR>` |
|---|---|---|---|
| prompt | the prompt in the transcript (as `<CR>` does today) | — | same as `gd` |
| `✎` file | open the file in the editor window, at the first changed line when it can be found (`new_string`'s first line searched in the file, else the top) | `vim.ui.open(path)` | full diff (`gd` in the drawer, `:AgentsDiff`) scoped to the working tree, cursor on that file |
| `▤` doc | open the file | `vim.ui.open(path)` | open the file |
| `▤` plan | the `ExitPlanMode` call's fold in the transcript | — | same as `gd` |
| `●` commit | the commit's full diff (placing the graph's cursor on it is left for later) | — | same as `gd` |
| `✗` command | the call's fold in the transcript | — | same as `gd` |
| `⌕` web | the call's fold in the transcript | `vim.ui.open(url)` (WebFetch only) | same as `gd` |
| `→` outcome | that text in the transcript | — | same as `gd` |

"The editor window" is the last window that is not one of the plugin's (the one you came from). If there is none, open in a new split above the chat. Never take over the transcript or the prompt window. `gx` and `gd` on a row without a target do nothing, quietly. A path that no longer exists reports `file not found: <path>` once.

`gx` on a URL is the user opening a link in their browser. The plugin itself still makes no network calls (rule 5).

## Constraints

- **Pure logic, tested without a window**: `session/timeline.lua` (events → entries: prompts with time, their rows, counts, summary) and `ui/queue_timeline.lua` (entries + collapsed state + width + height → lines, highlights, row targets). `queue.lua` only wires keys and state.
- **Speed (rule 4)**: the timeline is built once per events change, not per clock tick. Cache it on the session, keyed by `#s.events` and the last event (the last turn may change in place). Add a budget test: a 20 000-event session's timeline is built in the same budget class as the existing panel tests, and a tick redraw does not rebuild it.
- **Files**: `queue.lua` is 283 lines. The new keys go into a `ui/queue_keys.lua` (or similar) rather than growing it past ~350.
- **Highlights**: reuse the existing groups (`AgentIdeAge` for times and dim rows, `AgentIdeSection`, `AgentIdeFailed` for `✗`, `AgentIdeBusy`). New groups only if needed, `default = true`, never italic for dim text.
- **Git read-only (rule 7)**: commits are read from the `Bash` result text. Jumping to one uses the existing graph and diff views.
- **Privacy**: tests use synthetic transcripts only.

## Approaches considered

1. **Timeline in the left queue panel, replacing the sent list** (chosen). It sits next to the transcript it indexes and gives one place to read top to bottom. The narrow width is handled by folding.
2. **Queue and Timeline as two views of the panel, `<Tab>` toggles.** Each gets the full width, but you can't see what's queued and what was done at once. Rejected for that.
3. **Session-wide artifact sections (Files, Commits, …) without time.** Compact, but it loses when and why. Kept as the one summary line over approach 1.
4. **A new tree on the right.** The right side is the drawer, which is cross-session. A per-session view belongs beside its transcript. Rejected.

## Decided with the owner

- Approach 1, with the summary line on top.
- The whole Timeline section toggles, and `za` is the key (Vim's fold key), along with per-prompt folding.
- `gd` and `gx` jump to artifacts, `<CR>` is the primary action.

## Calls made for the owner (to check)

- `+a −r` comes from the tool call's text, not git.
- `.md` writes are shown as docs (`▤`). Other written files are `✎`.
- Only failed shell commands are shown. Passing test runs are not.
- The section's collapsed state persists in `prefs.json`. Per-prompt folds do not persist.
- Past half the panel's height, older prompts move under a `… N earlier prompts` row.
- The live stream's events get their arrival time (kept beside the events, not in them).

## Left to the builder

- Exact glyphs if a font lacks one (follow `ui/icons.lua`).
- How the running turn's rows are placed (in the timeline's last entry or under `◐`).
- Recognising `git commit` in compound commands (`git add … && git commit -m …`). Parsing the result line is what counts.
- Docs: CHANGELOG (Added; plus "the search index rebuilds once"), README (queue panel section, keys table, `prefs.json` in the privacy list), AGENTS.md layout table (new files).

## Revisions after the first try (owner's feedback)

- The panel opens with every chat (`queue.open = true`) where the transcript keeps 80 columns beside it; closed with `Q` or `q` it stays closed until `Q` again in this Neovim.
- The newest 5 prompts are open by default (`queue.open_prompts`), not only the latest.
- `<CR>` and `gd` on a file or doc open the file (`gd` is Vim's go-to-definition); `<leader>gd` opens the full diff on the file or the commit, as in the chat. No winbar hints: too much noise.
- Each prompt row ends with its turn's duration (`· 3m`), dropped first when the row is too narrow.
- `]]` / `[[` step prompts; `p` previews the row's place in the transcript, the cursor staying in the panel.
