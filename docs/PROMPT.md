# Vidact — complete build specification

This document is the full, unabridged record of what Vidact is, what was asked
for, what was decided, what was built, what was measured, and how every part is
used. It is written as a specification so the whole system can be rebuilt or
handed to another agent without losing anything.

Last updated: 2026-12-13 · target release: 1.4.0

---

## 1. The request, in full

1. **Give Vidact agents and subagents** that can complete multiple tasks.
2. **Run tasks in the background** so Vidact does not interrupt the user while
   they are doing other things.
3. **Let the user choose foreground or background** for every task.
4. **Make all local models use Vidact by default** — no routing through another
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
| Agent | `win/agent.ps1` | The decision loop: read screen → one JSON action → execute → verify → repeat. Foreground or hidden background worker. Subagents. |
| MCP server | `mcp/hands-mcp.js` | Makes the hands and the agent available as MCP tools to OpenCode, Kilo Desktop, Claude, or any MCP client. |
| Kilo native models | `%APPDATA%\Kilo Desktop\plugins\kilo.local-inference\` | GGUFs registered in Kilo's own llama.cpp router — no Ollama, no second app. |

Runtime state: `%LOCALAPPDATA%\Vidact\jobs\<id>\`
(`meta.json`, `log.txt`, `result.json`, `exit.code`).

---

## 3. The hands (`win.ps1`) — verbs and behaviour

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
- `win.ps1` ends with its own command-line dispatch (`$argv = @()` …
  `Invoke-Verb`), which throws when dot-sourced with no arguments. The loader
  cuts that tail and caches the result beside `win.ps1`
  (`.vidact-winlib-<len>.ps1`), because `win.ps1` resolves its helper files
  (`WindowCtl.cs`) from its own folder — the cache must live there, not in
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

- Missing required field → not executed, one retry, then hard failure.
- Same action + same arguments 3× → stuck, fail.
- Same text typed twice → blocked; a readback that does not contain it is the
  only legitimate reason to retype.
- `done=true` with no answer → rejected and re-asked.
- A reply that is not usable JSON → one short nudge, then fail. Never treated
  as success.

### 4.2 Model request

Two engines, one loop. `--engine auto` (default) uses Kilo when its router is
running, and treats a model name containing `:` or `/` as an Ollama tag.

Ollama — `/api/chat`:

```
stream=false, think=false, keep_alive=-1
format = <JSON schema for the action object>
options = { temperature: 0, num_ctx: 8192, num_predict: 512 }
```

Kilo — `/v1/chat/completions` on the bundled llama.cpp router:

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
thought string · answer string · done boolean
action enum: see|window|find|click|type|keys|wait|uia|uia-text|launch|close|none
text string · word string · key string · title string · ms integer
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

- `--fg` (default) — visible, real input, the user can watch.
- `--bg` — hidden worker; input via `--bg`, windows never focus.
- `--parallel` with `sub` — start every subagent at once, each its own job.
- `models` lists both servers and each Kilo model's `loaded`/`unloaded` state.
- No `--model` and no `VIDACT_MODEL`: pick the fastest reachable model — a Kilo
  4B when the router runs, else a loaded Kilo model, else the Ollama 8B.
- `check --engine kilo` drives every Kilo model in turn; without `--model` it
  enumerates the router's model list instead of Ollama's tags.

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

OpenCode — `%USERPROFILE%\.config\opencode\opencode.json`:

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

Kilo Desktop — `%APPDATA%\Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc`:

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
load through the API, and it appears in Settings → Local Model Server.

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

### 6.4 The preset format that actually works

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

Hard rules learned by testing:

1. **No BOM.** `Set-Content -Encoding UTF8` in PowerShell 5.1 writes a BOM and
   the router fails with `failed to parse server config file`. Write with
   `[IO.File]::WriteAllText($path,$text,(New-Object Text.UTF8Encoding($false)))`.
2. **Put hardware keys in `[*]`.** Per-model hardware keys are not reliably
   inherited by the child process; a global `[*]` section is.
3. **Keys are CLI names without dashes.** `--n-gpu-layers` → `n-gpu-layers`,
   `--ctx-size` → `ctx-size` (also accepted as `c`).
4. **Give every model an explicit `ctx-size`.** Without it the model's native
   context is used; for Qwen3 that is 40 960 tokens, which does not fit on an
   8 GB laptop GPU and silently spills to CPU.

### 6.5 Measured effect

| Configuration | Context | Generation |
|---|---|---|
| Kilo native, no preset tuning (4B) | 40 960 | 12.0 tok/s |
| Kilo native, tuned preset (4B) | 8 192, FA on, Q8 KV | 62.4 tok/s |
| Kilo native, tuned preset (4B, with Ollama co-resident) | 8 192 | 21.9 tok/s |
| Kilo native, tuned preset (8B, VRAM crowded) | 8 192 | 5.1 tok/s |

The 4B improves 5.2×. The 8B result is not a preset failure: the GPU had only
about 2.3 GB free because Ollama had reloaded `qwen3:8b` at 40 960 context
(~3.8 GB) alongside the desktop. With the variant cleared, an 8B at 8 192
(Q4 weights 4.68 GB + Q8 KV ~0.59 GB) fits in the remaining ~6 GB.

### 6.6 VRAM discipline on 8 GB

- One model resident at a time (`--models-max 1`, already passed by Kilo).
- Before loading a Kilo model, free Ollama: `ollama ps` then `ollama stop <name>`.
- Ollama's default Qwen3 context is 40 960; that model alone can occupy ~6 GB.
  A dedicated Ollama model with `num_ctx 24576` is safer (`qwen3-agent:8b` did
  this and ran 100% GPU at 7.0 GB).
- Suggested context: 4B → 16 384; 8B → 8 192.
- Check with `nvidia-smi --query-gpu=memory.used,memory.total --format=csv`.

---

## 7. Git and release policy

- Every substantial change bumps the version, updates `README.md` and the
  relevant `docs/`, is committed, tagged `vX.Y.Z`, and pushed.
- Release notes name the new features, not just "fixes".
- Current history: `v1.0.0` eyes and hands, `v1.1.0` admin windows and agents,
  `v1.3.0` background-safe input and deterministic jobs, next `v1.4.0` fast
  local models and the Kilo tuner.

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

# Kilo native model speed
# (load, then time a fixed completion; expect 50-65 tok/s for the 4B at 8k)
```

Success means the model's claim matches the independent readback. If they
disagree, the model is narrating: lower temperature, tighten the prompt, prefer
the 8B over the 4B for reasoning-heavy tasks.

---

## 9. Known traps, in one list

1. BOM in `models.ini` → router refuses to start.
2. No `ctx-size` → 40 960 native context → CPU spill → 12 tok/s.
3. Hardware keys only in the model section → not applied → CPU inference.
4. Multiple stale routers with an old API key → 401s and wasted VRAM.
5. Ollama keep-alive reloading a 40 k-context model → Kilo cannot fit.
6. MCP pointed at the stale `AgentHands` copy → no agent tools at all.
7. `win.ps1` dot-sourced from the wrong folder → `WindowCtl.cs` not found.
8. Agent `type` folding the window title into the text → wrong text typed.
9. `done` without a readback → false success; the loop must verify.
10. Editing client JSON without re-parsing → a broken config; always back up and
    validate, revert on failure.
