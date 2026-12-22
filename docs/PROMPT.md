# Vidact â€” complete build specification

This document is the full, unabridged record of what Vidact is, what was asked
for, what was decided, what was built, what was measured, and how every part is
used. It is written as a specification so the whole system can be rebuilt or
handed to another agent without losing anything.

Last updated: 2026-12-22 Â· target release: 1.6.1

---

## 1. The request, in full

1. **Give Vidact agents and subagents** that can complete multiple tasks.
2. **Run tasks in the background** so Vidact does not interrupt the user while
   they are doing other things.
3. **Let the user choose foreground or background** for every task.
4. **Make all local models use Vidact by default** â€” no routing through another
   app, no per-task setup.
5. **Import the local GGUF models directly into Kilo Desktop**, using Kilo's own
   native local-model option rather than Ollama.
6. **Make the local models work as fast and as effectively as a cloud agent**
   ("the way you work"), and make that permanent.
7. **Every big change to Vidact is published to GitHub as a newer version**,
   with the new features listed for that version, without being asked.
8. **Capture the entire prompt/specification** of everything done here, in
   detail, without leaving anything out (this file).

Secondary requirements carried from earlier work:

- Vidact must see and read the screen and act like a human, in both CLI and
  desktop apps.
- Admin access after a single user grant, with no hidden persistence.
- Agents must be able to run several tasks at once and report independently.

---

## 2. What Vidact is

Four layers, each usable on its own:

| Layer | Path | Role |
|---|---|---|
| Hands | `win/win.ps1`, `win/WindowCtl.cs` | Deterministic control of Windows: OCR, click, type, UIA, windows, clipboard, launch, elevate. No model involved. |
| Agent | `win/agent.ps1` | The decision loop: read screen â†’ one JSON action â†’ execute â†’ verify â†’ repeat. Foreground or hidden background worker. Subagents. |
| Front door | `win/vidact.ps1` | One command for everything: existing `win.ps1`/`agent.ps1`/`jobs.ps1` commands pass through, plus `open`, `inventory`, `do`, `resume`, skills, file index/search, sort/undo, care/brief, daily, watch, voice/hotkey/remote, score/stats. |
| MCP server | `mcp/hands-mcp.js` | Makes the hands and the agent available as MCP tools to OpenCode, Kilo Desktop, Claude, or any MCP client. |
| Kilo native models | `%APPDATA%\Kilo Desktop\plugins\kilo.local-inference\` | GGUFs registered in Kilo's own llama.cpp router â€” no Ollama, no second app. |

Runtime state: `%LOCALAPPDATA%\Vidact\jobs\<id>\`
(`meta.json`, `log.txt`, `result.json`, `exit.code`).

---

## 3. The hands (`win.ps1`) â€” verbs and behaviour

Deterministic, scriptable, no model:

- **Read**: `see` (whole screen or one window, OCR with `[x,y]` prefixes),
  `findtext`, `uia`, `uia-text`, `active`, `list`, `screen`, `clip-get`.
- **Act**: `click`, `clickword`, `type`, `keys`, `hotkey`, `focus`, `close`,
  `minimize`, `maximize`, `restore`, `move`, `scroll`, `drag`, `clip-set`,
  `clip-restore`, `launch`, `kill`.
- **Background-safe input**: every act verb accepts `--bg`, which posts window
  messages instead of moving the real cursor or stealing focus. This is what
  makes background agents invisible to the user.
- **Elevation**: `elevate-setup.ps1` grants the toolkit a one-time admin path;
  `elevated-run.ps1` performs a single elevated action. Nothing is installed as
  a hidden service or scheduled task.

Toolkit loading (performance):

- `agent.ps1` dot-sources the verbs **once per process**, not once per action.
- `win.ps1` ends with its own command-line dispatch (`$argv = @()` â€¦
  `Invoke-Verb`), which throws when dot-sourced with no arguments. The loader
  cuts that tail and caches the result beside `win.ps1`
  (`.vidact-winlib-<len>.ps1`), because `win.ps1` resolves its helper files
  (`WindowCtl.cs`) from its own folder â€” the cache must live there, not in
  `%LOCALAPPDATA%`.

---

## 4. The agent (`agent.ps1`)

### 4.1 Loop

For each step, up to `--max-steps` (default 12):

1. Read the working window (or the screen) as OCR text, capped at 45 lines.
2. Build a prompt: task + screen + the last 5 action results + state notes.
3. Ask the model for exactly one JSON action, constrained by a JSON schema.
4. Validate it (required fields per action, duplicate guard, repeat guard).
5. Execute it through the hands.
6. Record the result in history and the job log.
7. Verify: after a `type`, a later read of the same window must contain the
   text before `done` is accepted.

Safety guards that exist because small models repeat mistakes:

- Missing required field â†’ not executed, one retry, then hard failure.
- Same action + same arguments 3Ã— â†’ stuck, fail.
- Same text typed twice â†’ blocked; a readback that does not contain it is the
  only legitimate reason to retype.
- `done=true` with no answer â†’ rejected and re-asked.
- A reply that is not usable JSON â†’ one short nudge, then fail. Never treated
  as success.

### 4.2 Model request

Two engines, one loop. `--engine auto` (default) uses Kilo when its router is
running, and treats a model name containing `:` or `/` as an Ollama tag.

Ollama â€” `/api/chat`:

```
stream=false, think=false, keep_alive=-1
format = <JSON schema for the action object>
options = { temperature: 0, num_ctx: 8192, num_predict: 512 }
```

Kilo â€” `/v1/chat/completions` on the bundled llama.cpp router:

```
stream=false, temperature=0, max_tokens=512
response_format = { type: json_schema, json_schema: { name, strict:true, schema } }
Authorization: Bearer <runtime\api-key>
```

The router port and key are discovered every run: the port from the newest
`llama-server` process whose command line contains `--models-preset`, the key
from `runtime\api-key`. With `--no-models-autoload`, the agent calls
`POST /models/load` and polls `/v1/models` until `status.value == loaded`.

Schema (shared by all actions):

```
thought string Â· answer string Â· done boolean
action enum: see|window|find|click|type|keys|wait|uia|uia-text|launch|close|none
text string Â· word string Â· key string Â· title string Â· ms integer
required: thought, done, action
```

Before any request the screen text is repaired: unpaired surrogates and control
bytes are dropped, and the body is sent as UTF-8 bytes (PowerShell 5.1 would
otherwise ASCII-encode it), so llama.cpp cannot reject a request with
*ill-formed UTF-8 byte*.

### 4.3 Commands

```
agent.ps1 run  "<task>" [--bg|--fg] [--model M] [--engine auto|ollama|kilo] [--max-steps N] [--name X]
agent.ps1 sub  "<t1>" "<t2>" ... [--parallel] [--bg|--fg] [--model M] [--engine E]
agent.ps1 list | status <id> | logs <id> [--tail N] | wait <id> [--timeout S] | stop <id>
agent.ps1 models
agent.ps1 check [--model M] [--engine E] [--task T] [--max-steps N]
agent.ps1 _worker <id>            (internal)
```

- `--fg` (default) â€” visible, real input, the user can watch.
- `--bg` â€” hidden worker; input via `--bg`, windows never focus.
- `--parallel` with `sub` â€” start every subagent at once, each its own job.
- `models` lists both servers and each Kilo model's `loaded`/`unloaded` state.
- No `--model` and no `VIDACT_MODEL`: pick the fastest reachable model â€” a Kilo
  4B when the router runs, else a loaded Kilo model, else the Ollama 8B.
- `check --engine kilo` drives every Kilo model in turn; without `--model` it
  enumerates the router's model list instead of Ollama's tags.

### 4.5 The task brain and `brain.ps1` (1.6.0)

Before a model sees a task, deterministic helpers in `agent.ps1` understand it:

- **Argument inference** (`Resolve-ActionArgs`): fills a missing required field
  from the model's own neighbouring fields or from the task text (`launch.text`,
  `window.title`, `type.text`, `find/click/uia.word`, `file.*`). Friendly keys
  (`ctrl+s`, `enter`) are converted to SendKeys syntax (`^s`, `{ENTER}`).
- **App resolution** (`Resolve-AppTarget`): alias map (`notepad` ->
  `notepad.exe`, `calculator` -> `calc.exe`, `settings` -> `ms-settings:`,
  browsers), Start Menu `.lnk` discovery, and packaged-app AppIDs via
  `explorer.exe shell:AppsFolder\<AppID>`. Exact/unique matches launch; a name
  that matches several installed apps (`open my vpn`) is refused with the
  candidate list, never guessed.
- **File plans** (`Get-TaskFilePlan` / `Invoke-FileAction`): a single-step file
  task (`read`, `list`, `search`, `write`, `copy`, `move`, `delete`) runs the
  `file` action directly from the task text and answers from the verified result
  (`Get-FileAnswer`); `read` gets one model summary turn and falls back to the
  verified excerpt. GUI tasks that merely mention a path are excluded.
- **Save pipeline**: `Get-TaskSavePath` extracts `save as <name> in <folder>`
  (Documents/Downloads/Desktop mapped to real paths) or an absolute path. If the
  model tries to finish before that file exists, the loop runs `^s` -> type the
  full path -> `{ENTER}`, binding the Save As dialog when it appears, and only
  finishes when the file is on disk.
- **Context**: file results stay in context (`LAST RESULT:` up to 1500 chars,
  history up to 700 chars); the screen is skipped for pure plan turns.

`win/brain.ps1` is a higher-level agent built on the same helpers: it profiles
the PC (OS, GPU, drives, apps), plans the task, verifies expected text after GUI
steps, keeps notes between tasks, asks before risky actions (`-Trust` skips
prompts), learns replayable skills (`-SaveAs name` / `-Replay name`), and runs
single-step file tasks and `open <app>` deterministically.

Every client (OpenCode, Kilo Desktop, Freebuff) receives this through
`docs/vidact-rules.md`, the Vidact MCP server, `install.ps1`, `full-access.ps1`
and `setup-local-models.ps1`.

### 4.6 The front door: `vidact.ps1` (1.6.1)

`win/vidact.ps1` is one entry point for every Vidact command. It reads flags by
hand so `win.ps1` and `agent.ps1`/`jobs.ps1` arguments pass straight through:
`vidact.ps1 see notepad`, `vidact.ps1 agent run "..." --bg`,
`vidact.ps1 jobs -ListJobs`. It dot-sources `agent.ps1` for the same session,
model, window and task-brain helpers, then adds:

- **Open/inventory**: `open <app|folder|url>` (uses `Resolve-AppTarget`,
  remembers choices in `choices.csv`), `inventory` writes installed apps and
  CLI tools to `%LOCALAPPDATA%\Vidact\plus\tools.txt`.
- **Brain**: `do "<task>"` plans (a second review pass), acts, verifies expected
  text, and requires proof before `done`; options `-Model`, `-Planner`,
  `-Vision`, `-Dry`, `-Trust`, `-SaveAs`, `-Rewind`, `-Panel`, `-MaxSteps`,
  `-MaxMinutes`; `resume` reloads `state.json`. `Ctrl+Alt+Q` stops,
  `Ctrl+Alt+P` pauses for a typed correction (saved to notes).
- **Skills**: `skills`, `skill name key=value`, `chain a b c`, `record name`
  (records clicks by control name only, never typing), `teach "app" "note"`;
  a skill fails three times and is retired as `.broken`.
- **Files**: `find`, `index [folder]` (nomic-embed-text vectors), `ask`, `sort`
  (preview) / `sort go` (move Downloads by type, undo log), `undo`,
  `protect [path or word]` (default protected words include password managers,
  banking, wallets, `.ssh`, `%windir%`).
- **Daily**: `care`, `brief`, `daily HH:mm "task"` (Scheduled Task), `watch
  <folder> "task with {file}"` (never trusts file names; force `-Trust` off).
- **Hands-free**: `voice` (System.Speech dictation), `hotkey` (Ctrl+Alt+V / T),
  `remote` (Telegram with `VIDACT_TG_TOKEN`/`VIDACT_TG_CHAT`; risky steps
  refused).
- **Proof**: `score [model]` runs `tests.json` and records verified passes;
  `stats` summarizes scores and run failures.
- **Safety**: `Save-Backup` copies existing files a `run` command names (limit
  200 files / 500 MB) and logs undo rows; `Test-Risky` asks for confirmation
  unless `-Trust`; `Test-Protected` blocks protected items; `audit.log` records
  every action.
- **Release refresh**: `install.ps1` copies `vidact.ps1`; installed copies
  (`.agents\win`, `.agents\mcp`, `.agents\vidact`, `.agents\VIDACT.md`,
  `%LOCALAPPDATA%\Programs\AgentHands\hands-mcp.js`, Freebuff AGENTS.md and
  skill) are refreshed so every client and local model stays on the latest
  GitHub version.

### 4.4 Job files

`meta.json` (id, status, mode, pid, task, model, steps, result, error, times),
`log.txt` (every step, thought, action, and returned screen text),
`result.json` (final status), `exit.code`.

---

## 5. MCP server (`mcp/hands-mcp.js`)

Dependency-free stdio JSON-RPC 2.0 server. 37 tools in four groups (seeing, acting, agents, jobs).

### 5.1 Seeing

| Tool | Purpose |
|---|---|
| `screen_size` | Resolution and virtual desktop bounds. |
| `see` | Desktop or one window as OCR text with `[x,y]` clickable coordinates. |
| `screenshot` | PNG, optional region and scale. |
| `find_text` | Locate a phrase, optional click, exact coordinates. |
| `inspect_window` | UI Automation controls in a window. |
| `list_windows` | Visible windows with PID and geometry. |

### 5.2 Acting

`focus_window`, `window_action`, `move_mouse`, `click`, `double_click`, `drag`,
`scroll`, `type`, `send_keys_to`, `press_key`, `hotkey`, `clipboard_get`,
`clipboard_set`, `launch`, `processes`, `kill_process`, `wait`.

### 5.3 Agents

| Tool | Purpose |
|---|---|
| `agent_task` | Whole task; `background:true` = hidden worker, returns job id. |
| `agent_subagents` | One job per task; `parallel:true`, `background:true`. |
| `agent_jobs` | List jobs with status, steps, task. |
| `agent_status` | One job's status and result. |
| `agent_logs` | Tail a job's decision log. |
| `agent_wait` | Wait for a job, with timeout. |
| `agent_stop` | Stop a job. |
| `agent_models` | Local models and loaded state, from every engine. |
| `job_run`, `job_status`, `job_log`, `job_wait`, `job_stop` | Same jobs, lower level. |

### 5.4 Registration

OpenCode â€” `%USERPROFILE%\.config\opencode\opencode.json`:

```json
"mcp": {
  "servers": {
    "vidact": {
      "type": "local",
      "command": ["node", "C:\\Users\\offic\\vidact\\mcp\\hands-mcp.js"],
      "enabled": true
    }
  }
}
```

Kilo Desktop â€” `%APPDATA%\Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc`:

```jsonc
{
  "mcp": {
    "vidact": { "type": "local", "command": ["node", "C:\\Users\\offic\\vidact\\mcp\\hands-mcp.js"], "enabled": true }
  },
  "instructions": ["C:\\Users\\offic\\vidact\\docs\\vidact-rules.md"]
}
```

`install.ps1 -Register` writes both, keeps a `.bak-vidact` copy, re-parses the
JSON afterwards, and reverts the file if the edit would break the client.

`docs/vidact-rules.md` is the instruction file that tells any model: use
`see` before acting, never invent coordinates, verify after acting, prefer
`agent_task` for anything longer than two or three steps, use `background:true`
when the user is busy, and never claim an action that did not happen.

**The live-install trap:** `%LOCALAPPDATA%\Programs\AgentHands\hands-mcp.js`
was a stale 27 KB copy with none of the agent tools, and OpenCode/Kilo were
pointed at it. The repo copy is 42 KB and has all 37 tools. The fix is to point
the clients at the repo file (single source of truth) and to refresh the
AgentHands copy so older references also work.

---

## 6. Kilo Desktop native local models

### 6.1 Where the state lives

```
%APPDATA%\Kilo Desktop\plugins\kilo.local-inference\
  models.json          the store Kilo lists (id, name, path, available, addedAt)
  runtime\models.ini   per-model launch preset for the bundled llama-server
  runtime\api-key      32-char bearer token for Kilo's OpenAI-compatible API
```

Kilo launches a router:

```
llama-server --host 127.0.0.1 --port <random> --api-key-file <api-key>
             --models-preset <models.ini> --models-max 1
             --no-models-autoload --jinja
```

and spawns one child per model it loads.

### 6.2 Registering a GGUF natively

Hardlink the weights from Ollama's content-addressed store (no extra disk), then
add the entry to `models.json`:

```powershell
$blobs = "$env:USERPROFILE\.ollama\models\blobs"
New-Item -ItemType Directory -Force "$env:USERPROFILE\KiloModels" | Out-Null
New-Item -ItemType HardLink -Path "$env:USERPROFILE\KiloModels\qwen3-abliterated-8b.gguf" `
  -Target "$blobs\sha256-<model blob>" | Out-Null
```

Verify the bytes are a GGUF (`GGUF` magic) before registering. Restart Kilo, or
load through the API, and it appears in Settings â†’ Local Model Server.

### 6.3 Loading and unloading

```powershell
$rt  = "$env:APPDATA\Kilo Desktop\plugins\kilo.local-inference\runtime"
$key = (Get-Content "$rt\api-key" -Raw).Trim()
$h   = @{ Authorization = "Bearer $key" }
$port = <router port from the process command line>

(Invoke-RestMethod "http://127.0.0.1:$port/v1/models" -Headers $h).data |
  ForEach-Object { "$($_.id) [$($_.status.value)]" }

Invoke-RestMethod -Method Post "http://127.0.0.1:$port/models/load"   -Headers $h `
  -ContentType 'application/json' -Body '{"model":"<id>"}'
Invoke-RestMethod -Method Post "http://127.0.0.1:$port/models/unload" -Headers $h `
  -ContentType 'application/json' -Body '{"model":"<id>"}'
```

`--no-models-autoload` means a registered model is not resident until it is
loaded. The app does that on the first message with that model; the API does the
same thing.

### 6.4 Kilo owns `models.ini`

Kilo Desktop rewrites `plugins\kilo.local-inference\runtime\models.ini` from
`models.json` on **every launch** (write to `models.ini.<guid>.tmp`, then
rename over the original) and starts the router from it. A hand-written preset
therefore applies to the current session only; it is replaced at the next start.

Rules that are not optional:

1. **No BOM.** `Set-Content -Encoding UTF8` in PowerShell 5.1 writes a BOM and
   the router fails with `failed to parse server config file`. Write with
   `[IO.File]::WriteAllText($path,$text,(New-Object Text.UTF8Encoding($false)))`.
2. **Put hardware keys in `[*]`.** Per-model hardware keys are not reliably
   inherited by the child process; a global `[*]` section is.
3. **Never make the file read-only.** Kilo's rename then fails with
   `EPERM: operation not permitted, rename '...models.ini.<guid>.tmp' ->
   '...models.ini'`, and the local model server never starts. Measured: Kilo
   fails to boot its router at all with the read-only attribute set.
4. **Keys are CLI names without dashes.** `--n-gpu-layers` -> `n-gpu-layers`,
   `--ctx-size` -> `ctx-size` (also accepted as `c`).
5. **Give every model an explicit `ctx-size`** if you write a preset at all.
   Without one the model's native context is used (Qwen3: 40 960).

The optional session preset (what `kilo-tune.ps1` writes):

```ini
version = 1

[*]
n-gpu-layers = 99
flash-attn = on
cache-type-k = q8_0
cache-type-v = q8_0
batch-size = 2048
ubatch-size = 512
parallel = 1
temp = 0.2
reasoning = off

[qwen3-abliterated-8b-1bf41ba3]
model = C:\Users\offic\KiloModels\qwen3-abliterated-8b.gguf
ctx-size = 8192

[qwen3-abliterated-4b-318285]
model = C:\Users\offic\KiloModels\qwen3-abliterated-4b.gguf
ctx-size = 16384
```

### 6.5 Measured effect

Measured on an RTX 4070 Laptop (8 GB), same models, same prompts:

| Configuration | Context | Generation |
|---|---|---|
| Kilo **own defaults**, 4B | 25 344 total, 4 slots | **63.7 tok/s** |
| Kilo own defaults, 8B | 10 240 total, 4 slots | **40.4 tok/s** |
| Session preset above, 4B | 16 384, 1 slot | 62.4 tok/s |
| Tuned preset, 4B, with Ollama co-resident | 16 384 | 21.9 tok/s |
| Tuned preset, 8B, VRAM crowded | 8 192 | 5.1 tok/s |
| Early setup, no `ctx-size` (4B) | 40 960 native | 12.0 tok/s |

Two conclusions changed the documentation:

- Kilo's generated preset is already fast on this card. It gives ~6 336 tokens
  per request for the 4B and ~2 560 for the 8B, with **four parallel slots**, so
  concurrent subagents share one loaded model instead of queueing. The
  hand-written preset buys a larger single-request context and nothing else.
- The 5-12 tok/s numbers were never a preset problem; they were VRAM crowding
  (Ollama holding a 40 k-context model, or an 8B loaded with ~2.3 GB free).

### 6.6 VRAM discipline on 8 GB

- One model resident at a time (`--models-max 1`, already passed by Kilo).
- Before loading a Kilo model, free Ollama: `ollama ps` then `ollama stop <name>`.
- Ollama's default Qwen3 context is 40 960; that model alone can occupy ~6 GB.
  A dedicated Ollama model with `num_ctx 24576` is safer (`qwen3-agent:8b` did
  this and ran 100% GPU at 7.0 GB).
- Check with `nvidia-smi --query-gpu=memory.used,memory.total --format=csv`.
  Idle desktop is ~2.2 GB; a loaded 4B router takes the total to ~7.9 GB.

### 6.7 Wiring the models into the clients

`win\setup-local-models.ps1` discovers every model Ollama serves and adds a
sized entry to Kilo, OpenCode and Freebuff, with the Vidact MCP and the
filesystem MCP rooted at `C:/` and `D:/`. New models are added; existing
entries are left alone; every changed file is backed up as
`<file>.bak-yyyyMMdd-HHmmss`. `-DryRun` reports without writing.
## 7. Git and release policy

- Every substantial change bumps the version, updates `README.md` and the
  relevant `docs/`, is committed, tagged `vX.Y.Z`, and pushed.
- Release notes name the new features, not just "fixes".
- Current history: `v1.6.1` `vidact.ps1` front door; `v1.6.0` task brain and brain.ps1; `v1.0.0` eyes and hands; `v1.1.0` admin windows and agents;
`v1.3.0` background-safe input and deterministic jobs; `v1.4.0` fast local
models and the Kilo tuner; `v1.4.6` truthful active window and parallel
subagents; `v1.4.7` handle-bound actions; `v1.4.8` verb timeouts and compact
context; `v1.4.9` focus re-read after a foreground switch; `v1.5.0` persistent
MCP session, safety guards, `setup-local-models.ps1`; `v1.5.1` one-command full
access, corrected Kilo tuning claims.

---

## 8. Verification recipes

```powershell
# Is the MCP server the current one, with agent tools?
'{...initialize...}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}' | node C:\Users\offic\vidact\mcp\hands-mcp.js
# expect 37 tools including agent_task, agent_subagents, agent_models

# Can a model actually finish a verifiable task?
powershell -File C:\Users\offic\vidact\win\agent.ps1 run `
  "Open Notepad, type VIDACT WORKS, read the window back and quote the character count" `
  --model "huihui_ai/qwen3-abliterated:8b" --max-steps 8

# Independent check, outside the model
$w = "C:\Users\offic\vidact\win\win.ps1"
$hwnd = (& $w list Notepad | Select-String '^0x') -replace '\s.*',''
& $w uia-text $hwnd

# The brain, on both engines: one question, one step, grounded answer
powershell -File C:\Users\offic\vidact\win\agent.ps1 run `
  "Say in one sentence which window is in front right now." --max-steps 3
# expect: engine=kilo, step 1: none (done), ~10 s, and the answer matches:
powershell -File C:\Users\offic\vidact\win\win.ps1 active

# Kilo native model speed
# (load, then time a fixed completion; expect ~64 tok/s for the 4B on Kilo's
#  own defaults, ~40 tok/s for the 8B)
```

Success means the model's claim matches the independent readback. If they
disagree, the model is narrating: lower temperature, tighten the prompt, prefer
the 8B over the 4B for reasoning-heavy tasks.

---

## 9. Known traps, in one list

1. BOM in `models.ini` -> router refuses to start.
2. `models.ini` made read-only -> Kilo's rename fails with `EPERM` -> the local
   model server never starts.
3. No `ctx-size` -> 40 960 native context -> CPU spill -> 12 tok/s.
4. Hardware keys only in the model section -> not applied -> CPU inference.
5. Multiple stale routers with an old API key -> 401s and wasted VRAM.
6. Ollama keep-alive reloading a 40 k-context model -> Kilo cannot fit.
7. MCP pointed at the stale `AgentHands` copy -> no agent tools at all.
8. `win.ps1` dot-sourced from the wrong folder -> `WindowCtl.cs` not found.
9. Agent `type` folding the window title into the text -> wrong text typed.
10. `done` without a readback -> false success; the loop must verify.
11. Editing client JSON without re-parsing -> a broken config; always back up and
    validate, revert on failure.
12. Stale DNS on Windows -> a client reports "could not reach <site>" although
    the site is up. `ipconfig /flushdns` fixes it (Freebuff hit this).
13. A sandbox implied by a client that does not exist -> the model refuses work
    it could do. `full-access.ps1` removes the permission rules that cause it,
    and `docs/vidact-rules.md` forbids inventing restrictions.

---

## 10. Full access for every local model

The request behind this section: *"Let the entire local models in my PC, OpenCode,
Kilo and Freebuff have full access to my entire file system and use Vidact as
default when the task requires it."*

`win\full-access.ps1` implements it once, idempotently, with backups.

### 10.1 What it changes

| Client | File | Change |
|---|---|---|
| OpenCode | `~\.config\opencode\opencode.json` | `permissions` = allow every action on every resource; `instructions` includes `docs/vidact-rules.md`; `capabilities.tools = true` on every configured Ollama model |
| Kilo Desktop | `...\kilo.core\agent\runtime\config\kilo\kilo.jsonc` | same `permissions` allow-all ruleset; `instructions` includes the rules file |
| Freebuff | `~\FREEBUFF\AGENTS.md` | managed `<!-- vidact:begin -->` block: full access, no sandbox, Vidact is the default for desktop work |
| Freebuff | `~\FREEBUFF\skills\vidact\SKILL.md` | the same abilities as a skill, with the CLI verbs |

The permission model is V2: an ordered array of `{ action, resource, effect }`
objects, last match wins. One rule, `{"action":"*","resource":"*","effect":"allow"}`,
covers shell, read, edit, webfetch, subagents and every MCP tool.

The legacy V1 `permission` object (`"*": "allow"` per tool) is left untouched
where a client still writes it, so older builds keep working.

### 10.2 Why instructions matter as much as permissions

A model with permission can still refuse: "I can only work inside this folder."
`docs/vidact-rules.md` states the opposite in the first sections â€” the user
grants the whole machine, there is no sandbox, never invent one, and report the
exact error if a tool fails. It also makes Vidact the default for anything
about the screen or an app, and documents the `win.ps1` CLI fallback for
clients without the MCP server.

### 10.3 Verification

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\full-access.ps1 -Verify
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\full-access.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\full-access.ps1   # "already full access"
```

Measured: the real pass wrote OpenCode, Kilo and Freebuff; the second pass
reported `already full access` for all three. OpenCode picked up the new
`instructions` live, without a restart â€” this very session began following
`docs/vidact-rules.md` immediately after the write.

### 10.4 Freebuff specifics

Freebuff is a wrapper around a web app, and two of its failures looked like
permission problems but were not:

- Its only window sat at `-32000,-32000` (minimized) and could not be found.
  `win.ps1 focus` restores it; `win.ps1 move` puts it back on screen.
- "Could not reach freebuff.com: The operation timed out" was a **stale DNS
  cache** (`188.114.96.0`, `188.114.97.0`). `ipconfig /flushdns` returned
  `104.21.79.181` and `172.67.146.218`, and the signed-in UI loaded.

`~\.freebuff\mcp.json` uses a `configKey`/`launchHash`/`enabled` schema that is
not documented publicly. Freebuff therefore gets the abilities through
`AGENTS.md` and the `vidact` skill (the `win.ps1` CLI), not through a registered
MCP server. That is a deliberate, working choice, not an omission.
