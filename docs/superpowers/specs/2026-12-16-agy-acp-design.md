# Antigravity CLI (`agy`) Full-Parity Support via ACP — Design Spec

Status: **ready for implementation** (all owner decisions locked in; live protocol capture completed against `Antigravity ACP Server v1.5.32`).

---

## 1. Intent & Owner Decisions

Make `agent-ide.nvim` usable with Antigravity CLI (`agy`) with full day-to-day parity alongside Claude Code — without regressing Claude Code behavior, without faking unsupported features, and keeping the ACP architecture generic so other ACP agents (`gemini`, `opencode`, `codex-acp`) benefit too.

### Locked-in decisions

1. **Branch strategy:** Create a fresh branch `feat/agy-acp` from latest `dev` (`003559c`) and port the 26 standalone `acp` files over in clean commits, rather than merging 90 commits of `dev` into stale `acp`.
2. **Drawer key:** `<leader>A` (`keys.drawer.new_agent = '<leader>A'`) picks an agent to start a new session in the row's project. `A` remains `add_folder` (`ui/drawer_folder.lua`, starting with `default_agent`). Verified: zero `<leader>A` conflicts anywhere in `lua/`.
3. **Full scope (Phase 1 + Phase 2):** Build complete parity — core chat, modes/plan, two-step model/thinking picker, `/` commands, `ask_float` permissions & `ask_question`, `~ctx` gauge, Timeline, Activity/Todos, inline git Review, `gT` tmux handoff, **plus** external terminal `agy` sessions (`session/list` + `session/load`), ACP Keepers (survive Neovim quit & reattach), Search over ACP logs, and optional `agy usage --json` footer quota.
4. **Model + Thinking Level picker (`<leader>M` / `<leader>aM`):** Same shortcut, two-step flow:
   - Step 1: pick base model from `configOptions.model` (e.g. `Gemini 4 Neon`, `Gemini 4 Carbon`, `Gemini 4 Hydrogen`, `Orchestrator (Neon)`, `Claude Opus 5.5`, …).
   - Step 2: send `session/set_config_option { configId = "model", value = chosen }`; if the returned `configOptions` includes `thought_level` (with options such as `low`, `medium`, `high`, `xhigh`), immediately prompt **"Thinking level"** in the same flow and send `session/set_config_option { configId = "thought_level", value = level }`. Models without thinking levels (verified: `Orchestrator`) omit `thought_level` in the response and finish after step 1.

---

## 2. Observed `agy acp` Protocol (Live Capture, v1.5.32)

All shapes below were verified live against `Antigravity ACP Server v1.5.32` in a temporary synthetic git repo using `gemini-4-hydrogen-low` (recorded field names only; full table will go into `docs/protocol-acp.md`).

### 2.1 Handshake & Capabilities

- **`initialize`** (`protocolVersion: 1`):
  - `agentCapabilities.loadSession = true`
  - `agentCapabilities.sessionCapabilities`: `load`, `resume`, `list`, `close`, `fork`, `additionalDirectories`
  - `agentCapabilities.promptCapabilities`: `image`, `audio`, `embeddedContext`
  - `agentCapabilities._meta.antigravity`: `{ tier: true, systemPrompt: { append: true }, autoReview: true, turnUsage: true }`
  - `authMethods`: `oauth-personal` (uses cached CLI login automatically), `gemini-api-key`, `agent-platform`.
- **`session/new`** (`{ cwd, mcpServers: [] }`):
  - Returns `{ sessionId, models, modes, configOptions }`:
    - `modes.availableModes`: `default`, `accept-edits`, `auto`, `plan`
    - `configOptions[]`:
      - `id = "model"` (8 base models)
      - `id = "thought_level"` (`low`, `medium`, `high`, `xhigh`) — **dynamically present only for models that support thinking levels** (absent for `gemini-pro-orchestrator*`)
      - `id = "mode"` (mirrors `modes.availableModes`)
  - Immediately pushes `session/update`:
    - `available_commands_update` (53 commands incl. `/plan`, `/goal`, `/schedule`, `/browser`, skills)
    - `usage_update` (`{ used, size }`)

### 2.2 Settings & Live Updates

| Method / Notification | Verified behavior on `agy acp` v1.5.32 |
|---|---|
| `session/set_mode { sessionId, modeId }` | Returns `{}`; emits `current_mode_update` + `config_option_update` |
| `session/set_model { sessionId, modelId }` | Returns `{}`; emits `config_option_update` + `available_commands_update` |
| `session/set_config_option { sessionId, configId, value }` | Returns `{ configOptions: [...] }` (with updated `thought_level` availability!); emits `config_option_update` |
| `session_info_update { title }` | Live auto-generated session title pushed on first turn (and on `session/load` / `session/resume`)! |
| `usage_update` | Emitted after **every model request** in a turn: `{ used, size, _meta: { antigravity: { turnUsage: { inputTokens, outputTokens, cachedReadTokens, cachedWriteTokens, thoughtTokens, totalTokens } } } }` |
| `session/prompt` result | `{ stopReason: "end_turn" \| "cancelled", usage: { inputTokens, outputTokens, cachedReadTokens, cachedWriteTokens, thoughtTokens, totalTokens } }` |
| `session/cancel` | Cleanly cancels streaming turn; `session/prompt` resolves with `stopReason: "cancelled"` |

### 2.3 Tool Calls, Permissions, Todos & Questions (Critical Findings!)

1. **Tool call shapes (`tool_call` / `tool_call_update`):**
   - `read_file`: `kind = "read"`, `locations = [{ path }]`, `rawInput = { Path }`, `content = [{ type = "content", content = { type = "text", text } }]`.
   - `edit_file`: `kind = "edit"`, `locations = [{ path }]`, `rawInput = { Path, Target, Replacement }` (or `Edits`), `tool_call_update` on `completed` carries **`content = [{ type = "diff", path, oldText, newText }]`**.
   - `run_command`: `kind = "execute"`, `title = "<command>"`, `rawInput = { CommandLine, WaitMsBeforeAsync, toolSummary }`.
   - **Important catch #1 (`rawOutput` fallback):** When `run_command` fails or is denied, `tool_call_update` (`status = "failed"`) puts the error text in **`rawOutput`** with **no `content` array**. `translate.lua` MUST fall back to `rawOutput` when `content` is empty!
   - **Important catch #2 (path resolution):** `title` on `read_file`/`edit_file` can be a relative traversal string (`File ../../../../../...`), while `locations[1].path` and `rawInput.Path` hold the clean absolute path. Always prefer `locations[1].path` / `rawInput.Path` for `file_path`!

2. **Permissions (`session/request_permission`):**
   - Triggered for privileged commands (e.g. unsandboxed `run_command` in `default` mode):
     `params = { sessionId, toolCall = { toolCallId, name, args, status, kind, title, rawInput }, options = [{ optionId: "allow", name: "Allow", kind: "allow_once" }, { optionId: "deny", name: "Deny", kind: "reject_once" }] }`.
   - Client responds `{ outcome: { outcome: "selected", optionId } }`. Deny produces `tool_call_update` with `status = "failed"` and denial text in `rawOutput`; the turn finishes normally.

3. **Todos (`update_steps`):**
   - Sent as a regular `tool_call` / `tool_call_update` (`name = "update_steps"`, `rawInput = { steps: [{ title, status }] }` where `status` is `done` | `in_progress` | `pending` | `skipped` | `failed`).
   - Maps directly into `session/activity.lua`'s `act.todos` alongside Claude's `TodoWrite` and ACP's `plan` update (`done` → `completed`).

4. **Interactive Questions (`ask_question`) — Critical catch #3:**
   - `agy` does **NOT** send `session/request_permission` for `ask_question`!
   - Instead, while the initial `session/prompt` request (`q_rid`) remains open, `agy` emits:
     1. `tool_call` (`name = "ask_question"`, `status = "in_progress"`, `rawInput = { questions: [{ question, options, is_multi_select }] }`)
     2. `tool_call_update` (`name = "ask_question"`, `status = "pending"`)
   - Answering requires sending a **new `session/prompt`** (`a_rid`) containing the user's answer text.
   - **Wire ordering verified:** `q_rid` resolves FIRST (`stopReason: "end_turn"`), `ask_question` transitions `pending → in_progress → completed`, the agent continues, and `a_rid` resolves at actual turn end!
   - **Adapter design:**
     - `translate.lua` detects `tool_call_update` with `name == "ask_question"` and `status == "pending"` and emits a `permission` action (`kind = 'ask_question'`, `tool_name = 'ask_question'`, `input = rawInput`).
     - `ui/permission.lua` presents `rawInput.questions` in `ui/ask_float.lua` (supporting single-select and `is_multi_select`, identical to Claude's `AskUserQuestion`!).
     - `acp/adapter.lua` tracks an `in_flight_prompts` counter; answering an `ask_question` sends `session/prompt` (incrementing `in_flight_prompts`), and `Translator:result` is only emitted when `in_flight_prompts` drops to `0`!
     - If the user types directly into the prompt buffer instead of using the float, sending the prompt also dismisses the pending `ask_question` and unblocks the agent cleanly!

5. **`session/list`, `session/load`, and `session/resume` — Critical catch #4:**
   - `session/list { cwd }` returns `{ sessions: [{ sessionId, cwd, title, updatedAt }] }` (filtered by `cwd`, or all sessions when `cwd` is omitted!).
   - **`session/resume`** attaches instantly **without replaying** history (returns `models`, `modes`, `configOptions` + sends `available_commands_update` and `session_info_update`). Use this whenever `agents/log.lua` already has the session on disk!
   - **`session/load`** replays the entire conversation (`user_message_chunk`, `agent_message_chunk`, `tool_call`, `usage_update`, `session_info_update`) AND returns `models`, `modes`, `configOptions`. Use this when opening an external `agy` session that has no local `agents/log.lua` yet, converting the replay into stored `Session` events!

6. **Client-side `fs/*` — Critical catch #5:**
   - `agy acp` **never called `fs/read_text_file` or `fs/write_text_file`** (it uses its own built-in tools). This makes **ACP Keepers clean and safe while detached** without needing detached filesystem RPCs. (The adapter still keeps `agents/acp/fs.lua` scoped to `cwd` for other ACP agents that may call `fs/*`.)

7. **`/compact` upstream bug on `agy acp` v1.5.32 — Critical catch #6:**
   - Sending `"/compact"` as `session/prompt` triggers a compaction LLM call (a `usage_update` arrives after ~2s), **but `agy acp` v1.5.32 never sends a JSON-RPC response for that `session/prompt` request** (verified twice with 30s and 45s waits).
   - **Honest handling (no faked features):** Set `capabilities.compact = false` for `agy` (with a clear notice on `<leader>aC`: `Antigravity ACP does not acknowledge /compact yet; use gT for native /compact`), and omit "Compact first" from `context_ask` when `not s.capabilities.compact`. Re-enable via capability/version check once fixed upstream.

---

## 3. Feature Parity Matrix (Full Build)

| Feature | Claude Code (`dev`) | `agy` (`feat/agy-acp`) | Implementation mechanism |
|---|---|---|---|
| Streaming chat, thinking, tool folds, raw view `gr` | Full | **Full** | `agents/acp/{client,adapter,translate}.lua` + `rawOutput` fallback |
| Coloured `Edit` diff folds (`AgentIdeDiffAdd`/`Del`) | Full | **Full** | Normalize ACP `content[{type="diff"}]` / `rawInput.{Target,Replacement}` in `transcript/render.lua` |
| Modes `<S-Tab>` + Plan toggle `<leader>am` | Full | **Full** | `default` ↔ `manual`, `accept-edits`, `auto`, `plan`; `current_mode_update` |
| Model + Thinking Level `<leader>M` / `<leader>aM` | Model picker | **Full (2-step)** | Step 1: `configOptions.model` → Step 2: `configOptions.thought_level` (if model offers it); per-agent `prefs.json` |
| Slash commands `/` + Skills in drawer | Full | **Full** | `available_commands_update` (53 cmds), per-`(agent, cwd)` `commands.json`, add `~/.agents/skills` & `~/.gemini/antigravity-cli/skills` |
| Permissions (`ask_float`, never-interrupt) | Full | **Full** | `session/request_permission` `options[]` rendered in `ui/ask_float.lua` |
| Interactive Questions (`ask_question`) | `AskUserQuestion` | **Full** | `tool_call_update(ask_question, pending)` → `ask_float.lua` → `session/prompt` answer |
| Context gauge (`~123k` winbar, `▲ large`, resume guard) | Full | **Full** | `usage_update.used` + `size` → `context` action + persisted in `agents/log.lua` header |
| Queue panel: Prompt queue (`Q`, `e`, `dd`, `J`, `K`) | Full | **Full** | Shared `Session` queue |
| Queue panel: Timeline (`✎`, `▤`, `●`, `✗`, `⌕`, `→`, jumps) | Full | **Full** | Normalize ACP tool kinds/names (`edit_file`, `write_file`, `run_command`, `search_web`, `diff`) + `ts` timestamps in `agents/log.lua` |
| Queue panel: Activity (duration, requests, tokens, Todos) | Full | **Full** | `usage_update` (`turnUsage` deltas & request count) + `update_steps` / `plan` → `act.todos` |
| Full diff (`gd`), Commit graph (`G`), Inline Review (`c`, `gs`, `<leader>ar`, `<C-CR>`) | Full | **Full** | Gate `chat_send.lua` `claude agents` check on `capabilities.live` |
| Auto session titles & user rename (`r`), hide (`H`), jumps (`]a`/`[a`, `<leader>a;`) | Full | **Full** | `session_info_update` updates `s.title` & `agents/log.lua`; `names.json` overrides |
| External sessions (started in terminal `agy`) | `~/.claude/projects` | **Full** | `session/list` merged in `index/` + `session/load` replay-to-log on first open |
| Keepers (survive Neovim quit + reattach) | Full | **Full** | Protocol-aware `keeper/state.lua` (`--protocol acp`) + `session/attach.lua` via adapter |
| Native tmux handoff (`gT` / `<leader>aT`) | `claude --resume` | **Full** | `agy --resume <agent_session_id>` via adapter `native_cmd(s)` |
| Search (`<leader>as`, `<leader>aP`) | Full | **Full** | Index `stdpath('state')/agent-ide/sessions/<agent>/*.jsonl` in Lua search & Rust `helper/` |
| Delete / Trash (`D`) | Moves transcript | **Trash plugin log** | Moves `agents/log.lua` file to trash; leaves `agy`'s own DB untouched unless user runs `agy conversations clean` (clearly stated in prompt) |
| Footer Quota & Omarchy bar widget | Full | **Full** | Status JSON gains `agent`; optional async `agy usage --json` poller (5-min cadence + turn end, CLI-only per Rule 5) |
| `/compact` (`<leader>aC`) | Full | **Disabled with notice** | Upstream `agy acp` v1.5.32 omits JSON-RPC response to `/compact`; honest notice directs to `gT` |
| Live tmux detection of sessions started elsewhere (`X`) | `claude agents --json` | **Claude-only** | `capabilities.live = false`; `agy` has no `claude agents --json` equivalent |

---

## 4. Detailed Architecture Changes

### 4.1 Config (`lua/agent-ide/config.lua`)

```lua
agents = {
  claude = {}, -- built-in Claude adapter (uses config.claude)
  agy = {
    kind = 'acp',
    cmd = { 'agy', 'acp' },
    label = 'Antigravity',
    tag = 'agy',
    fs = 'cwd',
    native_cmd = { 'agy', '--resume' },
    modes = { 'default', 'accept-edits', 'auto' },
    default_mode = 'default',
    compact = false,          -- upstream agy acp v1.5.32 does not answer /compact prompt
    discover = true,          -- list external sessions via `session/list`
    quota_cmd = { 'agy', 'usage', '--json' },
  },
},
default_agent = 'claude',
```

Keys addition:
- `keys.drawer.new_agent = '<leader>A'` (on any project, `+ New session`, or session row: pick configured agent and open a new session in that project).
- `keys.chat.model = { '<leader>aM', '<leader>M' }` (unchanged keys; now two-step model → thinking level when the agent supports `thought_level`).

Prompts addition:
- Add `~/.gemini/antigravity-cli/skills` and `~/.agents/skills` (if they exist) to `config.prompts.skill_dirs` (or per-agent skill dirs).

### 4.2 Per-Agent Persistence (`prefs.lua`, `session/commands.lua`, `agents/models_cache.lua`)

- **`prefs.json`**: add `models = { claude = ..., agy = ... }` and `thought_levels = { agy = "high" }`. Keep top-level `model` mirrored with `models.claude` for backward compatibility. `prefs.start_model(s)` only ever reads `s.agent`'s slot.
- **`commands.json`**: key by `agent .. ':' .. cwd` (keeping bare `cwd` readable as Claude fallback).
- **ACP config cache (`acp_models.json` in `stdpath('state')/agent-ide/`)**: cache each ACP agent's last known `configOptions` (`model` + `thought_level` map per model) and `modes` so `<leader>M` works even on a parked/new `agy` session before the process has started!

### 4.3 Two-Step Model + Thinking Level Picker (`ui/mode.lua`)

For an agent whose `configOptions` expose `model` (and optionally `thought_level`):
1. `<leader>M` opens `vim.ui.select` over `configOptions.model.options` (`● ` marks current model).
2. On pick:
   - If the process is alive: send `session/set_config_option { configId = "model", value = chosen }`. When the response returns `{ configOptions = ... }` (typically <50ms), inspect whether `thought_level` is present with >1 option. If yes (and the user has not left the window or started typing — never-interrupt rule!), immediately open a second `vim.ui.select` titled `Thinking level (<model name>)` with `● ` on `currentValue`, and send `session/set_config_option { configId = "thought_level", value = level }`.
   - If the process is parked/not started: record `s.model_requested` (and check the cached `thought_level` availability for that model to offer step 2 immediately, queueing both deferred `set_config_option` calls for when the process starts!).
3. Winbar shows `<model> (<level>)` concisely (e.g. `neon (high)` or `neon→carbon`), keeping winbar truncation rules intact.

### 4.4 ACP Translator & Normalization (`agents/acp/translate.lua`, `session/timeline.lua`, `session/activity.lua`, `transcript/render.lua`)

- **`usage_update`**:
  - Emit `{ type = 'context', tokens = u.used, limit = u.size }`.
  - When `u._meta.antigravity.turnUsage` is present, compute the per-step delta from the previous `turnUsage` in this turn and emit `{ type = 'call', id = 'acp-' .. step_n, tokens = u.used, input = delta_in, read = delta_cached_read, write = delta_cached_write, out = delta_out }` so `session/activity.lua` shows live request count & token breakdown!
- **`session_info_update`**:
  - Emit `{ type = 'title', title = u.title }` → updates `s.title` (when no user rename in `names.json`), emits `'meta'`, writes `{ title = ... }` to `agents/log.lua`.
- **`config_option_update`**:
  - Updates `s.config_options`, `s.model`, `s.thought_level`, `s.mode` silently (never an `unknown` fold).
- **`tool_call` / `tool_call_update` normalization** (strict fidelity: original `name` and `rawInput` preserved!):
  - Extract `file_path` from `locations[1].path` or `rawInput.Path` / `rawInput.file_path` / `rawInput.path` (never the relative `title`).
  - Extract `command` from `rawInput.CommandLine` / `rawInput.command` or `title` (when `kind == 'execute'`).
  - Extract `diff` metadata: if `content` contains `{ type = 'diff', path, oldText, newText }`, or `rawInput` has `{ Target, Replacement }` / `{ old_string, new_string }`, attach `diff = { path, old_string, new_string }` on the `tool_call` event (or update it on completion) so:
    - `transcript/render.lua` renders coloured green/red diff folds for `edit_file` just like Claude's `Edit`!
    - `session/timeline.lua` recognizes `edit_file` / `write_file` / `kind == 'edit'`, `run_command` / `kind == 'execute'`, `search_web` / `kind == 'search'` / `kind == 'fetch'`, and computes `+add −del` lines accurately!
  - Fall back to `rawOutput` (string, or JSON-encoded non-empty table) when `content` is missing/empty on `tool_call_update` (`completed` / `failed`).
  - Record `ts = os.time()` on every logged event in `agents/log.lua` so Timeline timestamps and durations persist across restarts.
- **`update_steps` & `plan` → Activity `Todos`**:
  - In `session/activity.lua`, extend `M.event` (and `M.replay`) to accept `update_steps` (`ev.input.steps[{ title, status }]`, normalizing `done` → `completed`) alongside `TodoWrite`, plus a `todos` action from ACP `plan` updates.
- **`ask_question` → `ui/ask_float.lua`**:
  - `translate.lua` emits `{ type = 'permission', kind = 'ask_question', request_id = 'q:' .. toolCallId, tool_name = 'ask_question', input = u.rawInput }` when `tool_call_update` has `name == 'ask_question'` and `status == 'pending'`.
  - `ui/permission.lua` handles both `AskUserQuestion` (Claude's `{ question, options: [{ label, description }], multiSelect }`) and `ask_question` (`agy`'s `{ question, options: string[], is_multi_select }`) through the exact same `ask_float.lua` multi-round UI.
  - `acp/adapter.lua` answers `q:*` by sending `session/prompt` with the formatted answer(s) while tracking `in_flight_prompts` so `q_rid`'s early `end_turn` does not settle the session before `a_rid` completes.

### 4.5 External `agy` Session Discovery (`session/list` + `session/load` / `session/resume`)

- **Discovery (`lua/agent-ide/agents/acp/discover.lua`):**
  - Asynchronous, non-blocking scan for configured ACP agents with `discover = true`.
  - Spawns one short-lived (or pooled idle-timeout) `agy acp` process, sends `initialize` + `session/list {}` (no `cwd` filter → gets all projects in one RPC!), parses `{ sessionId, cwd, title, updatedAt }`, and caches results with a sensible TTL (e.g. 15s, refreshed on drawer `R` refresh).
  - Never blocks the UI thread or cold-scan budget (merges into `index.scan` asynchronously, emitting a drawer re-render once ready if slower than Claude's scan!).
  - Deduplicates against `agents/log.lua` by `agent_session_id`: sessions already logged locally keep their local `id` and `path`; purely external `agy` sessions appear immediately in their git project with `agent = 'agy'`, `agent_session_id = sessionId`, `external = true`.
- **Opening & History:**
  - If a local `agents/log.lua` exists: read history instantly from disk; when sending a prompt, start `agy acp` and call **`session/resume`** (zero replay overhead!).
  - If external (no local log yet): opening the session calls `agy acp` **`session/load`**, translates the replayed `user_message_chunk` (as `prompt` events!), `agent_message_chunk`, `agent_thought_chunk`, `tool_call`, `usage_update`, and `session_info_update` into `Session` events, and writes them to `agents/log.lua`! Every subsequent open is instant from disk and resumes via `session/resume`.

### 4.6 ACP Keepers (`lua/agent-ide/keeper/`)

- Extend `keeper/main.lua` with an optional `--protocol claude|acp` flag (default `claude`, zero change to Claude keepers) and metadata `{ agent, protocol, agent_session_id }` in the keeper's `.json` file.
- Extend `keeper/state.lua` with `M.new(protocol)`:
  - For `protocol == 'acp'`:
    - `dir == 'in'`: `method == 'session/prompt'` records `st.prompt_ids[obj.id] = true`, sets `state = 'busy'`; a JSON-RPC response (`result`/`error` without `method`) clears `st.pending[obj.id]` (and moves `waiting → busy` when empty).
    - `dir == 'out'`: `method == 'session/request_permission'` records `st.pending[obj.id] = true`, sets `state = 'waiting'`; `method == 'session/update'` with `tool_call_update(ask_question, pending)` sets `state = 'waiting'`; a JSON-RPC response matching `st.prompt_ids[obj.id]` deletes it, and when `next(st.prompt_ids) == nil`, sets `state = 'idle'` and `ends_turn = true`!
  - `next_queued()` in `keeper/main.lua`: when `protocol == 'acp'`, wraps the next queued prompt as a JSON-RPC `session/prompt` request using the stored `agent_session_id` and a monotonic keeper-side request id (e.g. `k1`, `k2`, never colliding with client numeric ids!).
- `agents/acp/adapter.lua` starts `agy acp` through `keeper.start(...)` when `config.keeper.enabled` is true (same pattern as `claude/process.lua`), and `agents/acp/adapter.lua:attach(s, cb)` replays the keeper's NDJSON log through `translate.lua` to reconstruct live state, pending permissions, and in-flight turn state seamlessly across Neovim restarts!

### 4.7 Search & Footer Quota

- **Search (`lua/agent-ide/search/` & `helper/src/`):**
  - Extend Lua search and Rust `helper` (`search` / `prompts` commands) to accept an optional `agent_logs_dir` (`stdpath('state')/agent-ide/sessions`) alongside `projects_dir`.
  - Parse `agents/log.lua` JSONL headers + `prompt` / `text` events into the exact same search hit format (tagging hits with `agent`), keeping all search performance budgets green!
- **Footer Quota (`lua/agent-ide/agents/quota.lua`):**
  - For ACP agents with `quota_cmd` (e.g. `{ 'agy', 'usage', '--json' }`), run the command asynchronously at most once every 5 minutes (and lazily when an `agy` session is opened or finishes a turn).
  - Parse `command.data.groups[].buckets[]` (`window: "5h" | "weekly"`, `remaining_fraction`, `reset_time`) into the plugin's quota window format (`used = 1 - remaining_fraction`), keyed per agent so the footer shows Claude's quota on Claude sessions and Antigravity's quota on `agy` sessions (matching `quota.file` override priority).

---

## 5. Implementation Milestones (On Branch `feat/agy-acp` off `dev`)

Every milestone keeps `make test` and `make test-helper` green and ends with a focused commit:

1. **M0 — Branch & Protocol Doc:** Create `feat/agy-acp` from `dev`; commit this spec to `docs/superpowers/specs/2026-12-16-agy-acp-design.md` and the verified `agy acp` wire reference to `docs/protocol-acp.md`.
2. **M1 — Adapter Refactor on `dev` (zero Claude behavior change):** Port `agents/init.lua` and `agents/claude.lua`; route `session/{object,actions,attach,context}.lua`, `prefs.lua`, `session/commands.lua`, and `ui/chat_send.lua` through the adapter interface. Full existing suite green.
3. **M2 — ACP Core Stack & `agy` Preset:** Port `agents/acp/{client,adapter,translate,fs}.lua`, `agents/log.lua`, `tests/fake_acp.lua`, and unit tests; add `agy` config preset; upgrade `translate.lua` for `agy` (`usage_update` + `turnUsage`, `session_info_update`, `config_option_update`, `rawOutput` fallback, `diff` extraction, `ask_question` + `in_flight_prompts`, `session/resume` vs `session/load`, `ts` logging).
4. **M3 — Transcript, Timeline & Activity Parity:** Wire `diff` folds in `transcript/render.lua`, ACP tool recognition in `session/timeline.lua`, and `update_steps` / `plan` + `turnUsage` in `session/activity.lua`, with unit tests.
5. **M4 — Full Chat & Drawer UI Parity:**
   - Two-step `<leader>M` / `<leader>aM` model + thinking level picker + cached `configOptions` (`ui/mode.lua`)
   - `<S-Tab>` mode cycle + `<leader>am` plan toggle
   - `ui/permission.lua` + `ui/ask_float.lua` for ACP `options[]` and `ask_question`
   - Drawer `<leader>A` agent picker, agent tags, `D` trash for plugin logs, `ui/handoff.lua` (`agy --resume`), `status.lua` + Omarchy `agent` field, skills dirs
   - Full UI tests (`tests/test_agent_ui.lua`, never-interrupt tests with ACP)
6. **M5 — External `agy` Sessions (`session/list` + `session/load`):** Async `agents/acp/discover.lua` merged into `index/`, deduplication by `agent_session_id`, and `session/load` replay-to-log on first open, with fake-ACP tests and budget verification.
7. **M6 — ACP Keepers:** Protocol-aware `keeper/state.lua` + `keeper/main.lua` (`--protocol acp`) + `agents/acp/adapter.lua` attach/replay, with headless multi-Neovim keeper tests.
8. **M7 — Search & Footer Quota:** Index `agents/log.lua` in Lua search and Rust `helper/`; add async `agy usage --json` quota poller with tests.
9. **M8 — Real-Agent Verification & Docs:** Run `REAL_ACP_AGENTS=agy make test-real-acp` (plain prompt, tool call, allow/deny permission, `ask_question`, `update_steps`, cancel, model+thinking switch, park & `session/resume`, external `session/list` + `session/load`, keeper detach & reattach), fix any real-world discrepancies with fake-based regression tests, and update `README.md`, `CHANGELOG.md`, and `AGENTS.md`.
