## 1.7.0 - 2026-12-22

**Every agent and local model uses the latest `vidact-core`, with valid configs and real verification.**

### Fixed
- **OpenCode v2 tool visibility**: `vidact-core` is wired with `codemode: false`
  and `protocol: "legacy"`, so OpenCode sends the 13 MCP tools directly instead
  of hiding them behind its built-in `execute` tool (which made models reply in
  plain text and never act).
- **Kilo CLI/Desktop config and context**: only `vidact-core` is wired (tool
  bloat from 11 legacy servers exceeded small local models' context); V2
  `permissions` arrays are removed in favor of valid V1 `permission` maps;
  `OLLAMA_CONTEXT_LENGTH` defaults to 40960 and the 4B Kilo limit to 49152/2048
  so compaction no longer aborts before sending.
- **`vidact-core.ps1 -Connect`** now upserts the latest `vidact-core` entry in
  OpenCode, Kilo CLI, Kilo Desktop and `~/.agents/mcp.json`, prunes legacy
  `vidact` / `hands` / `filesystem` servers, migrates permission maps, validates
  output and writes timestamped backups plus diffs.
- **`full-access.ps1`** writes the valid V1 permission map (no `permissions`
  array), supports OpenCode `providers` and Kilo `provider`, wires latest
  `vidact-core`, and records backups/diffs.
- **`setup-local-models.ps1`** stops adding legacy servers, keeps only
  `vidact-core`, defaults context to 40960, and covers Kilo CLI, Kilo Desktop,
  OpenCode and Freebuff MCP.

### Changed
- **`fix-agents.ps1`** diagnoses bloated/legacy MCP entries, missing
  `codemode`/`protocol`, invalid V2 permissions and small context, and runs
  clean-vs-live OpenCode tasks checking exact `hello` on disk.
- **`verify-agents.ps1`** verifies configs and runs real random tasks for
  OpenCode CLI, Kilo CLI and Freebuff CLI, passing only on exact `hello` files
  on accepted desktop/workspace paths, with logs in `agent-debug`.
- **`install-skills.ps1`** refreshes outdated skills (with backups) and adds a
  `vidact-core` skill; **`install.ps1`** copies `vidact-core.ps1` and the root
  helper scripts and uses `vidact-core.ps1 -Connect` for `-Register`.
- **`docs/vidact-rules.md`** now names the `vidact-core` server and its 13
  tools.
- **`vidact-core.ps1 -Release`** stages all repo changes, guards against staged
  secrets and publishes the latest GitHub release after self-tests.

# Changelog

## 1.6.1 - 2026-12-22

**`vidact.ps1`: one front door for every Vidact command, installed everywhere.**

### Added
- **`win/vidact.ps1`** — the single entry point for Vidact. Every existing
  `win.ps1` verb and `agent.ps1` / `jobs.ps1` command passes straight through
  unchanged (`vidact.ps1 see notepad`, `vidact.ps1 agent run "..." --bg`).
  On top of that it adds:
  - **Open / inventory**: `open <app|folder|url>` uses the task brain's app
    resolution and remembers ambiguous choices; `inventory` records the
    installed apps and command-line tools for later tasks.
  - **Brain**: `do "task"` plans (reviewed once), acts, verifies expected text,
    and stops with proof; `-Model`, `-Planner`, `-Vision`, `-Dry`, `-Trust`,
    `-SaveAs`, `-Rewind`, `-Panel`, `-MaxSteps`, `-MaxMinutes`; `resume`
    continues the last unfinished task. `Ctrl+Alt+Q` stops, `Ctrl+Alt+P` pauses
    so you can correct it.
  - **Skills**: `skills`, `skill name key=value`, `chain a b c`, `record name`,
    `teach "app" "note"` with skill retirement after three failures.
  - **Files**: `find`, `index [folder]`, `ask "meaning"` (local embeddings),
    `sort [go]` (preview / move Downloads by type with one-step undo),
    `undo`, `protect [path or word]`.
  - **Daily**: `care` (disk/startup/big downloads/duplicates/failed updates),
    `brief`, `daily HH:mm "task"`, `watch <folder> "task with {file}"`.
  - **Hands-free**: `voice`, `hotkey`, `remote` (Telegram).
  - **Proof**: `score [model]` and `stats`.
  - Safety: risky actions ask first, existing files are backed up before `run`,
    protected paths/words are refused, and every action is written to an audit
    log in `%LOCALAPPDATA%\Vidact\plus`.
- `install.ps1` copies `vidact.ps1`; `full-access.ps1` and
  `docs/vidact-rules.md` point every client at the front door.
- **Release refresh**: installed copies (`%USERPROFILE%\.agents\win`,
  `.agents\mcp`, `.agents\vidact`, `.agents\VIDACT.md`,
  `%LOCALAPPDATA%\Programs\AgentHands\hands-mcp.js`, Freebuff skill) are
  refreshed so OpenCode, Kilo Desktop, Freebuff and every local model use the
  latest version.

---

## 1.6.0 - 2026-12-22

**A task brain for every agent, and `brain.ps1` to plan, verify and learn.**

### Added
- **Task brain in `win/agent.ps1`**: deterministic argument inference
  (`launch.text`, `window.title`, `type.text`, `find/click/uia.word`, `file.*`)
  and app-name resolution (`Resolve-AppTarget`): aliases (`notepad`,
  `calculator`, `settings`, browsers), Start Menu shortcuts and packaged-app
  AppIDs. An ambiguous name such as `open my vpn` fails with the installed
  candidate list instead of guessing or launching nothing.
- **Deterministic single-step file tasks**: `read`, `list`, `search`, `write`,
  `copy`, `move` and `delete` run the `file` action directly from the task text
  and answer from the verified result; `read` gets one model summary turn and
  falls back to the verified excerpt if the model does not answer.
- **Save-as verification against disk**: `open Notepad, type '...', save as
  file.txt in C:\folder` runs a deterministic save pipeline (`^s` -> full path
  -> `{ENTER}`) and finishes only when the file exists.
- **`win/brain.ps1`**: higher-level agent that profiles the PC (OS, GPU, drives,
  apps), plans tasks, verifies expected text after each GUI step, keeps notes
  between tasks, confirms risky actions (`-Trust` skips), and saves successful
  runs as replayable skills (`-SaveAs` / `-Replay`). Single-step file tasks and
  `open <app>` reuse the task brain and run deterministically.
- `install.ps1` copies `brain.ps1`; `full-access.ps1` refreshes the Freebuff
  `vidact` skill to the current version and mentions `brain.ps1`.

### Fixed
- `keys` action now converts friendly combos (`ctrl+s`, `enter`, `ctrl+shift+s`,
  `alt+f4`, `f5`) to the SendKeys syntax `win.ps1` expects (`^s`, `{ENTER}`,
  `^+s`, `%{F4}`, `{F5}`); previously `ctrl+s` was typed literally into the
  window.
- File results are kept in agent context (`LAST RESULT:` plus a 700-char history
  line) so the model answers from actual content instead of a first-line
  truncation.
- A `launch` step in a GUI task that also contains a save path no longer takes
  the path as the app name; the opening clause (`open Notepad`) wins.
- Launch binding handles `shell:AppsFolder\<AppID>` and argument launches.
- `full-access.ps1` writes the Freebuff `AGENTS.md` block and `vidact` skill
  with single-quoted here-strings, so Markdown backticks and code fences are
  no longer eaten as PowerShell escapes, and it deduplicates the rules path
  across slash directions so each client loads `docs/vidact-rules.md` once.

---

## 1.5.1 — 2026-12-14

**Full access is one command, and the Kilo tuning claim is corrected.**

### Added
- `win/full-access.ps1`: makes OpenCode, Kilo Desktop and Freebuff full-PC
  agents in one idempotent pass. It adds an allow-all `permissions` ruleset,
  loads `docs/vidact-rules.md` as instructions, marks every configured Ollama
  model as tool-capable, and writes a managed `AGENTS.md` block plus a
  `skills\vidact\SKILL.md` skill into the Freebuff workspace. Every changed
  file is backed up; `-Verify` reports without writing.
- `docs/vidact-rules.md` now opens with an **Access** section: the user grants
  the whole machine, there is no sandbox, and a model must never invent one.
  It also documents the `win.ps1` CLI fallback for clients without the MCP.

### Fixed
- The README's Kilo section claimed a hand-written preset is permanent. Kilo
  rewrites `runtime\models.ini` from `models.json` on every launch, so a preset
  lasts one session. The section now states that, records Kilo's own measured
  defaults (63.7 tok/s 4B, 40.4 tok/s 8B, four parallel slots), and warns that
  making the file read-only makes Kilo's temp-file rename fail with `EPERM`,
  which stops the local model server from starting.
- `kilo-tune.ps1` describes itself honestly: session tuning with a warning,
  not a permanent change, and `-RestartKilo` says it discards the preset.
- `docs/PROMPT.md` brought to 1.5.1: new section **6.4 Kilo owns models.ini**
  (rewritten every launch; read-only breaks startup with `EPERM`), corrected
  **6.5 Measured effect** (Kilo defaults 63.7 tok/s 4B / 40.4 tok/s 8B with four
  slots), **6.7 Wiring the models into the clients**, two new traps (stale DNS,
  an invented sandbox), and a new **section 10 Full access for every local
  model** describing exactly what `full-access.ps1` writes and why.
- `install.ps1` now copies `setup-local-models.ps1` and `full-access.ps1`, and
  its closing steps cover full access, model wiring and measurement.

### Verified
- `full-access.ps1` run twice: the second pass reports "already full access"
  for OpenCode, Kilo and Freebuff. OpenCode reloaded the instructions live
  (this session started following `vidact-rules.md` without a restart).
- Kilo restarted with the allow-all permissions; the router came up with three
  models and `agent.ps1 run` answered in one step on the 4B.
- Freebuff: the main window was hidden at `-32000,-32000` (minimized) and the
  sign-in screen timed out on a stale DNS answer for `freebuff.com`. Restoring
  the window and flushing the DNS cache brought the signed-in app back.

---

## 1.5.0 — 2026-12-14

**Faster, safer MCP hands, and a loop that stops re-reading.**

### Added
- `win/setup-local-models.ps1`: discovers every model Ollama serves and wires
  it into Kilo, OpenCode and Freebuff - a context-sized model entry, the
  filesystem MCP server rooted at `C:/` and `D:/`, the Vidact MCP server, and
  allow permissions. Idempotent, dry-run available, backs up every file it
  touches, and never modifies Freebuff's BYOK settings.
- The MCP server now keeps one persistent PowerShell session instead of
  spawning a process per call. Calls after the first take ~30 ms instead of
  seconds. Each call is delivered as a single base64 scriptblock line, so
  multi-line snippets, early `return`, and thrown errors all behave
  correctly in stdin mode; a timeout kills and respawns the session.

### Fixed
- Agent loop: a model that alternates `see` / `uia-text` reads defeated the
  repeated-action guard and could burn every step re-reading a window it
  already had the answer from. Consecutive reads of any kind now count
  together, and the third in a row forces a finish turn instead of failing
  the job.

### Safety
- MCP `type` with a `title`/`hwnd` target now verifies the target really is
  the foreground window before pasting; on mismatch nothing is typed.
  `send_keys_to` got the same verification.
- MCP `kill_process` now requires `confirm=true`, always refuses critical
  system processes (csrss, wininit, services, lsass, ...), and refuses to
  end the MCP server or its own PowerShell session.

### Verified
- Self-test: 19/19 checks pass.
- MCP session + guards exercised end to end: repeat calls ~30 ms, a thrown
  error (`unknown key`) surfaces as an error and the session recovers,
  `kill_process` refusals hold, and verified typing into a disposable
  window reads back correctly.
- Agent loop: background and foreground type tasks pass; the launch-a-file
  task now finishes in 5 steps via the consecutive-read guard.

---

## 1.4.9 — 2026-12-13

**The `keys` verb no longer rejects a window it just focused.**

### Fixed
- `keys` read the focused control before bringing the window to the
  foreground, so a background window could report
  `reason=no_focus_control` even though the focus calls right after it
  worked. The focus is now re-read after the foreground switch and
  retried while it settles.

### Verified
- Self-test: 19/19 checks pass, including `type, verify, save and close`
  and the foreground jobs check that previously failed on this path.

---

## 1.4.8 — 2026-12-13

**No hangs, less context, and a real readback.**

### Fixed
- A verb could hang the whole job forever: `Invoke-Win` read the session's
  output with no deadline, and UI Automation can block on a window that stopped
  pumping messages. Every verb now has a deadline; on expiry the session is
  killed and the action returns `timed out after Ns` instead of wedging the job.
  Session start has the same guard.
- If the working window is closed or replaced, its dead handle is dropped and
  the next look reads the desktop instead of repeating an impossible read.
- History entries stored whole screen dumps, inflating every prompt. A read now
  contributes one line and every entry is capped at 240 characters; the current
  screen is already fresh in context.
- The per-turn screen cap went from 45 to 60 lines, so content lower on the
  screen is not silently cut.

### Changed
- The system prompt tells the model to copy exact text character for character
  and never "correct" a version, name or filename from memory.

### Verified
- Background Notepad task: done in 4 steps, with a real `see` readback of the
  bound handle showing the typed line and a `*… - Notepad` title.
- Read-only task: done in 1 step from the ACTIVE WINDOW line.

---

## 1.4.7 — 2026-12-13

**Input lands in the window you read — proven with Notepad.**

### Fixed
- Actions were bound to a title, not a window. Every Notepad is called
  "Untitled - Notepad", so after reading window A and typing into it, the next
  read could land on window B and show an empty document. `type`, `keys`,
  `uia`, `uia-text`, `close` and `see` now target the exact handle once it is
  known, and the per-turn screen read uses that handle too.
- `launch` now binds the new window: it diffs the visible-window list before and
  after (and falls back to the launcher pid), because `Start-Process` can return
  an app-alias process that owns no window. The first `type` therefore lands in
  the app that was just opened.
- The "stuck: model repeated action …" error printed a hashtable and the literal
  text `.action` instead of the verb, because `"$d.action"` does not interpolate
  a property. It reports the verb now.

### Verified
- `run "Open Notepad and type exactly: Vidact works. Then verify…" --bg`:
  done in 3 steps, bound `0xF41A34`, and the window itself reads
  `*Vidact works. - Notepad` with the line `Vidact works.` on screen.
- Read-only subagents still finish in 1 step; parallel pair still passes.

---

## 1.4.6 — 2026-12-13

**Capability fixes found by running subagents in parallel.**

### Added
- The per-turn context now starts with `ACTIVE WINDOW:` — the real foreground
  window title, read from Win32. "Which window is in front" is answered from
  that line instead of guessed from OCR.
- Read-only questions (read/say/list/which/what/…) get one nudge to put the
  result in `answer`; if it is still only in `thought`, that sentence is the
  result. No more five empty `none` turns and a failed job.

### Fixed
- Two subagents starting together on Kilo failed with *model limit reached*:
  the router runs one model, and the second load raced the first. A failed load
  is now retried while polling until the model reports `loaded`; a chat that
  still hits *model limit* retries twice after re-checking.
- A title matching several windows (Windows Terminal exposes one per tab) made
  every read fail. Ambiguous reads now take the first match (`--first`); the
  readback proves which window it was.

### Verified
- `sub "…" "…" --parallel --bg` with no flags: both subagents `done` in 1 step
  each, correct active-window answer, Kilo 4B.
- Single ambiguous task: `done` in 2 steps with the correct window name.

---

## 1.4.5 — 2026-12-13

**Fresh installs get the job tools and the tuner.**

### Fixed
- `install.ps1` copied `agent.ps1` but not `jobs.ps1`, so on a fresh install the
  MCP `job_run`/`job_status`/`job_log`/`job_wait`/`job_stop` tools pointed at a
  file that was not there. It now copies `jobs.ps1` and `kilo-tune.ps1` too, and
  prints the tuning command at the end.
- Verified by installing to a clean temporary folder: all nine files present,
  MCP resolved beside the toolkit, installer output correct.

---

## 1.4.4 — 2026-12-13

**Docs match the shipped server.**

### Fixed
- `docs/PROMPT.md` still said the MCP server had 31 tools. It has 37, in four
  groups (seeing, acting, agents, jobs) — verified with a `tools/list`
  handshake, not by counting lines.
- The MCP server's `serverInfo.version` now tracks the release.

---

## 1.4.3 — 2026-12-13

**Fastest model by default, and the 8B measured through Kilo.**

### Added
- With no `--model` and no `VIDACT_MODEL`, the agent now picks the fastest
  model already reachable: a Kilo 4B if the router is up, otherwise a loaded
  Kilo model, otherwise the Ollama 8B. No per-task setup, no flag to remember.

### Verified
- Kilo router, tuned preset: 4B **59.8–62 tok/s**, 8B **38.9 tok/s** (both fit
  on the 8 GB card with the preset; `37/37` layers on GPU).
- Default resolution tested end to end: `agent.ps1 run "…"` with no flags chose
  `engine=kilo model=qwen3-abliterated-4b-318285` on its own.

### Fixed
- OpenCode agent prompts pointed at `C:\Users\offic\.agents\win\win.ps1`; they
  now point at the repo's `win\win.ps1`, the single source of truth.

---

## 1.4.2 — 2026-12-13

**One agent loop, two local engines — Kilo or Ollama, your choice per task.**

### Added
- `--engine auto|ollama|kilo` on `run`, `sub` and `check`. `auto` picks Kilo
  when its router is running and treats a name with `:` or `/` as an Ollama
  tag. Kilo's random port and API key are discovered at run time; the model is
  loaded through `POST /models/load` and waited for, because the router starts
  with `--no-models-autoload`.
- `agent.ps1 models` now lists both servers: every Ollama tag plus every Kilo
  model with its `loaded`/`unloaded` state.
- `check --engine kilo` drives every model on Kilo's router, not just Ollama tags.
- `VIDACT_ENGINE` sets the default engine.

### Fixed
- Kilo's MCP advertised `--engine kilo` while the runner ignored it. The flag
  is now implemented end to end.
- Requests failed with *ill-formed UTF-8 byte* when OCR produced an unpaired
  surrogate or control byte. Screen text is repaired and bodies are sent as
  UTF-8 bytes.
- The per-job log line printed `engine=` and `max-steps=` before those values
  were read.
- A correct read-only answer placed in `thought` (with `answer` empty) looped
  until the step cap. After a successful read, that thought is accepted as the
  result.

### Verified
- Kilo 4B: foreground task finished in 2 steps / 24.9 s; background job finished
  in 2 steps and reported `done` with its answer.
- Ollama 4B: same task finished in 1 step / 18.5 s.
- README had mojibake (`â€”`, `Â·`) in every dash and bullet; repaired.

---

## 1.4.1 — 2026-12-13

**Stable model IDs and a clean restart.**

### Fixed
- The Kilo tuner's `-RestartKilo` now stops every Kilo `llama-server` before
  relaunching. Routers outlive the app window; a surviving router kept serving
  from the old preset and an old API key (401s) and held VRAM.
- Restored the model IDs Kilo already knew (`qwen3-abliterated-8b-1bf41ba3`,
  `qwen3-abliterated-4b-318285`) instead of renaming them during the store
  rebuild. The provider list, the store and `models.ini` now agree, so the model
  picker keeps working.

### Verified
- In the running app: three models listed, 4B loaded in 8 s, **59.8 tok/s**
  (62 tok/s predicted), 6.2 GB VRAM used.

---

## 1.4.0 — 2026-12-13

**Fast native local models, wired into every client by default.**

### Added
- `win/kilo-tune.ps1` — writes a tuned preset for Kilo Desktop's bundled
  llama.cpp router, removes orphan routers, optionally restarts Kilo, and
  verifies the model list through the router API. Writes BOM-free, puts hardware
  keys in `[*]`, and gives each model a context that fits.
- `docs/PROMPT.md` — the complete build specification: every request, decision,
  tool, trap, measurement and command in one place.
- Every distinct local GGUF is registered natively in Kilo (no Ollama routing):
  `qwen3-abliterated-4b`, `qwen3-abliterated-8b`, `qwen3-8b`. All Ollama tags map
  to one of these three weight files, hardlinked so they cost no extra disk.
- Kilo's agent config now carries the `vidact` MCP server and the shared
  instructions file, so local models use Vidact by default.
- OpenCode's `hands` server points at the repo copy of the MCP server (single
  source of truth), so `agent_task`, `agent_subagents` and the job tools are
  actually exposed.

### Fixed
- Kilo local models ran at 12 tok/s. Cause: the child llama-server was started
  with no `ctx-size`, so llama.cpp used the model's native 40 960 tokens; the KV
  cache overflowed 8 GB and the model spilled to CPU. Tuned preset: **61 tok/s**
  for the 4B at 16 k, **27 tok/s** for the 8B at 8 k with 37/37 layers on GPU.
- A UTF-8 BOM in `models.ini` made the router fail with *failed to parse server
  config file*. All writers now use `UTF8Encoding($false)`.
- Hardware keys set only in a per-model section were not applied to the child
  process. They now live in the global `[*]` section.
- Stale Kilo routers (old API key, 401s) and idle Ollama runners held VRAM and
  forced CPU inference. The tuner and the docs give the cleanup steps.

### Changed
- The MCP server is 37 tools, including the full agent group, and the stale
  `AgentHands` copy was replaced.

---

## 1.3.0 — 2026-12-13

**Background-safe input and deterministic jobs.**

### Added
- `--bg` on every action verb: input is delivered as window messages, so a
  background agent never moves the cursor or steals focus.
- `win/jobs.ps1`: deterministic verb-step jobs — an exact JSON program of
  `win.ps1` verbs, run foreground or background, in parallel.
- MCP job tools: `job_run`, `job_status`, `job_log`, `job_wait`, `job_stop`.
- Job evidence in `%LOCALAPPDATA%\Vidact\jobs\<id>\`: `meta.json`, `log.txt`,
  `result.json`, `exit.code`.

### Fixed
- Background worker quoting when a task contained quotes.
- Agent loop validates required fields, blocks repeated actions and duplicate
  typing, and refuses `done` without a verified readback.

---

## 1.1.0 — 2026-12-13

**Admin windows and agents.**

### Added
- `agent.ps1` with `run`, `sub`, `list`, `status`, `logs`, `wait`, `stop`,
  `models`, `check`.
- Subagents, foreground and background modes, JSON-schema-constrained model
  output, per-step decision logs.
- `elevate-setup.ps1` / `elevated-run.ps1`: one-time admin grant, single elevated
  actions, no hidden persistence.
- MCP server `mcp/hands-mcp.js` exposing screen reading, input and agents.

---

## 1.0.0 — 2026-12-13

**Eyes and hands for AI agents on Windows.**

### Added
- `win.ps1` verbs: `list`, `active`, `find`, `focus`, `type`, `keys`, `click`,
  `rect`, `see`, `findtext`, `uia`, `uia-text`, `uia-click`, `clip-*`, `launch`,
  `wait`, `close`, `minimize`, `maximize`, `restore`, `move`, `scroll`, `drag`.
- `WindowCtl.cs`: Win32 window control, OCR capture, UI Automation.
- Status words instead of booleans; the toolkit reports what it actually did.
- `selftest.ps1` and the test suites.
