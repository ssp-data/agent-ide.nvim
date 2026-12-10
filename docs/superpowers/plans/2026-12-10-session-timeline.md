# Session timeline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** a Timeline section in the queue panel: each sent prompt with its time and what it produced (files, docs, plan, commits, failures, web, outcome), foldable with `za`, with `gd`/`gx`/`<CR>` jumps.

**Architecture:** events get `ts` from the transcript record (both parsers); live events get an arrival time in a weak side table on the session. A pure `session/timeline.lua` turns events into entries; a pure `ui/queue_timeline.lua` renders entries into the panel's lines; `ui/queue_keys.lua` holds the new keys and jumps.

**Tech Stack:** Lua (Neovim 0.12, mini.test), Rust helper (serde_json).

**Spec:** `docs/superpowers/specs/2026-12-10-session-timeline-design.md`

## Global Constraints

- Lua parser and Rust parser produce the same events; `RULES_VERSION` 3 → 4 in both; parity tests green.
- Pure modules tested without a window; keys through `util/keys.lua`; added to `g?` and README.
- Timeline is built once per events change (cached), never per clock tick.
- No new files written except the `timeline` key in `prefs.json`.
- Synthetic test data only.

## Review Focus

- A session with no timestamps (old transcripts, fixtures): no time column, nothing breaks.
- A prompt range with only sidechain events, or a turn interrupted before any answer: no crash, no `→` row.
- Edits that failed (`is_error`): no file row.
- Paths outside the session's cwd: shown absolute (with `~`), not as `../../..`.
- A narrow panel (width 20): every line within the width.

---

### Task 1: `ts` on parsed events (Lua + Rust)

**Files:** `lua/agent-ide/transcript/parse.lua`, `lua/agent-ide/index/lua_scan.lua`, `helper/src/events.rs`, `helper/src/events/tests.rs`, `tests/test_parse.lua`, `tests/fixtures/edge/edge-cases.jsonl` (not changed: the helper parity test gets its own records)

**Interfaces:** Produces `parse.parse_timestamp(s) -> integer|nil` (moved from `lua_scan`, which aliases it); every event of a decoded record whose `timestamp` parses has `ts` (integer UNIX seconds).

- [ ] Test (Lua, `test_parse.lua`): a `user` record with `"timestamp":"2026-01-02T03:04:05.678Z"` gives `{ kind='prompt', text='x', ts=1767323045 }`; an `assistant` record with two blocks gives `ts` on both; a malformed timestamp and a missing one give no `ts`; a `system` record gets `ts`; a bookkeeping record still gives nothing.
- [ ] Test (Rust, `events/tests.rs`): the same four cases.
- [ ] Test (`test_helper_client.lua`): helper history equals Lua history on a synthetic file with timestamped records.
- [ ] Implement: Lua applies `ts` after `events` are built in `parse_record` (before `sidechain`); Rust the same using `crate::scan::parse_timestamp`. Bump both versions.
- [ ] Run `TEST_FILE=tests/test_parse.lua make test`, `make test-helper`, `TEST_FILE=tests/test_helper_client.lua make test` → pass.

### Task 2: arrival times of live events

**Files:** `lua/agent-ide/session/object.lua`, `tests/test_session.lua`

**Interfaces:** Produces `Session:time_of(ev) -> integer|nil` = `ev.ts` or the arrival time recorded in `self.arrival` (a weak-keyed table) by `_append`.

- [ ] Test: after `_append(ev)`, `s:time_of(ev)` is within 1 s of `os.time()`, `ev` has no `ts` field; an event with `ts` returns it.
- [ ] Implement; `M.new` creates `arrival = setmetatable({}, { __mode = 'k' })`.

### Task 3: `session/timeline.lua` (pure)

**Files:** create `lua/agent-ide/session/timeline.lua`, `tests/test_timeline.lua`

**Interfaces:**
```
M.build(events, { cwd: string, time_of?: fun(ev): integer|nil }) -> {
  entries = { { event: integer, text: string, ts: integer|nil,
                rows: Row[], counts: { file, doc, plan, commit, failed, web } } },
  summary = { files, add, del, docs, commits, failed, web },
  first_ts, last_ts }
Row = { kind = 'file'|'doc'|'plan'|'commit'|'failed'|'web'|'outcome', event: integer,
        label: string, path?: string (absolute), add?, del?, first_line?: string,
        hash?: string, url?: string }
M.cached(s) -> the build for session s, rebuilt only when #s.events or its last event changed
```
Rules (spec "Rows under a prompt"): entries start at non-sidechain `prompt` events; one file row per path per entry (counts summed, row order = first touch); `.md` written with `Write` → `doc` (label = file name); `ExitPlanMode` → `plan` (label `plan: <first non-empty line of input.plan>`); `Bash` with `git commit` in its command and a result matching `%[[^%]\n]- (%x%x%x%x%x%x%x+)%] ([^\n]*)` → `commit`; a `Bash` result with `is_error` → `failed` (label = `input.description` or the command's first line); `WebFetch` → `web` with `url`, label host+path; `WebSearch` → `web`, label = query; last non-sidechain `text` → `outcome` (first non-empty line), always the last row. Failed edits add nothing. Sidechain: only file/doc rows. Paths: relative to `cwd` when under it, else `~`-shortened.

- [ ] Tests: one per rule above plus the Review Focus cases (no prompts, interrupted turn, failed edit, outside path, summary counts files once across entries, `cached` returns the same table while events are unchanged and a new one after an append).
- [ ] Implement; run `TEST_FILE=tests/test_timeline.lua make test`.

### Task 4: rendering in the panel

**Files:** create `lua/agent-ide/ui/queue_timeline.lua`; modify `lua/agent-ide/ui/queue.lua` (`M.layout`), `tests/test_queue.lua`

**Interfaces:** `queue_timeline.append(out, s, width, { tl, folds, running, clock, height })` where `folds = { open: boolean, prompts = { [event]=boolean }, all: boolean }`. Row targets: `{ kind='sent', event }` for prompts (keeps `<CR>`), `{ kind='tl', row=Row }`, `{ kind='tl_header' }`, `{ kind='tl_earlier' }`. `queue.layout(s, width, icons, activity, view)` takes `view = { folds, height, clock }`.

- Queue part: header, the running row followed by its rows so far (indented, always shown), queued rows; `nothing sent yet` only when there is no prompt at all.
- Timeline: header `▾ Timeline · HH:MM–HH:MM · N prompts` (`▸ … · ✎9 ●2 ✗1` collapsed); summary line; date row when the day changes (and before the first entry when it is not today); prompt rows `HH:MM ✓ text  ✎2 ✗1` (no time column when no entry has a time); rows indented under the time column.
- Default open: the latest finished prompt; `folds.prompts[event]` overrides.
- Long timelines: when the entries would take more than half of `height`, only the newest that fit are listed, under a row `… N earlier prompts` (`tl_earlier`; `za`/`<CR>` sets `folds.all`).
- [ ] Update the existing layout test to the new sent rows; add tests: collapsed header, counts on prompt rows, date row, earlier row, width 20.

### Task 5: keys and jumps

**Files:** create `lua/agent-ide/ui/queue_keys.lua`; modify `queue.lua`, `config.lua` (`keys.queue = { fold='za', fold_open='zo', fold_close='zc', open_all='zR', close_all='zM', definition='gd', external='gx' }`), `prefs.lua` (`timeline` boolean), `tests/test_queue.lua`

- `za` header: toggle section, saved as `prefs.set('timeline', open)`; on an entry or its rows: toggle that entry; on `tl_earlier`: show all.
- `gd`/`<CR>`/`gx` per the spec's table. File `gd`: the last normal window of the tab that is not the plugin's (`buftype == ''`), else `aboveleft split` of the transcript window; then search `\V` + the first line of the change. Commit `<CR>`/`gd`: full diff of that commit (`fulldiff.open({ dir = cwd, scope = { kind='commit', commit=hash } })`). File `<CR>`: full diff branch scope with `focus_path` relative to the repository's top.
- [ ] Tests in a child Neovim: `za` on the header hides the entries and writes `prefs.json`; `gd` on a file row opens that file in a non-plugin window; `gx` calls `vim.ui.open` (stubbed) with the URL.

### Task 6: budget, docs

- [ ] `tests/test_budget.lua`: build of a 20 000-event synthetic session under 50 ms; `cached` on an unchanged session under 1 ms.
- [ ] CHANGELOG (Added; Changed: search index rebuilds once), README (queue panel, keys, `prefs.json`), AGENTS.md layout rows.
- [ ] Full `make test` (background) and `make test-helper` green.
