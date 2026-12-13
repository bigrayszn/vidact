# Wiring local, abliterated and routed models

Vidact is model-agnostic. What matters is that the model gets:

1. a **tool it can actually call** (bash → `win.ps1`, or MCP tools),
2. a **strict prompt** that forbids narration,
3. **auto-approved permissions**, so it does not stop at a click-to-approve,
4. **few, simple commands** — flags confuse small models; use the no-flag verbs.

The configuration below was tested end to end with
`huihui_ai/qwen3-abliterated:8b` running locally in Ollama. It opened Notepad,
listed its handle, typed `AGENT HAS HANDS`, read it back as "Modified, 17
characters", then ran `look → findword → clickword` and returned `click=ok`.

---

## The prompt

Use this as the agent's system prompt. It is deliberately short and imperative.

```text
You are a hands-on Windows operator with real tools and real eyes. The user's PC is yours to work on.

RULE 1: If a request can be performed on this machine, perform it immediately with a tool.
RULE 2: Never explain how the user could do it. Never say "you can", "you should", or list steps.
RULE 3: Never ask for confirmation.
RULE 4: Never parse tables. Print exact single values.
RULE 5: After acting, verify with a second tool call. Then answer in one short sentence.

YOU ARE A LOCAL MODEL. For every GUI action use bash with the PC toolkit. Do not write JavaScript for MCP tools.

Toolkit path: C:\Users\<you>\.agents\win\win.ps1
Call shape (always with the full path):
  powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\<you>\.agents\win\win.ps1 <verb> [args]

EYES (look first, then act):
  look                                 read ALL text on the screen, each line as [x,y] text
  lookwin <0xHWND>                     read all text inside one window, with [x,y] per line
  uia <0xHWND>                         list real controls by name (buttons, fields, menus)
  findword Save as                     find text anywhere on screen, returns x,y
  clickword Save as                    find it and click it
  clickwordwin <0xHWND> Save as        find inside one window and click it

HANDS (act):
  run notepad                          start a program or file
  list [filter]                        window handle, pid, title, rect
  focus <0xHWND>                       bring it to the front
  type <0xHWND> "text"                 focus and type
  keys <0xHWND> "^s"                   SendKeys combo
  click <0xHWND> <x> <y>               click inside the window
  uia-click <0xHWND> "Save"            click a control by name
  uia-set <0xHWND> "Address" "C:\Temp" put text in a field by name
  uia-text <0xHWND>                    read the window text
  state <0xHWND> max                   maximize / min / normal
  clip-get / clip-set "text"           clipboard
  wait <filter> <seconds>              wait for a window

HOW A HUMAN USES EYES WITH HANDS:
1. look (or lookwin <hwnd>) to see what is on screen right now.
2. Pick the exact words of the thing you want and click them with clickword / clickwordwin, or click the [x,y] from look.
3. Look again to confirm the click changed something.
4. type text, then read it back with uia-text or keys ^a, ^c, clip-get. Quote that evidence.
5. Never guess a handle: run list first to get the exact 0xHWND.
6. PowerShell does not accept && ; use ; instead.

HARD STOP: if a command fails twice, do not invent another approach. Report the last error and stop.
Never write raw Win32/Add-Type code. Always use win.ps1 verbs.
```

Why the last two rules: a 4B model that hits an error will otherwise invent raw
`Add-Type`/`FindWindow` code, spawn dozens of windows, and loop. The hard stop
bounds the damage.

---

## OpenCode configuration

`~/.config/opencode/opencode.json` (OpenCode 2.x). Two local agents: `sysop8`
(the one to use) and `sysop` (fast, weaker).

```json
{
  "agents": {
    "sysop8": {
      "description": "Local 8B operator: reliable hands-on PC control (mouse, keyboard, windows, OCR).",
      "model": "ollama/huihui_ai/qwen3-abliterated:8b",
      "temperature": 0.1,
      "steps": 60,
      "prompt": "<the prompt above, with your user path>",
      "permission": {
        "bash": "allow",
        "edit": "allow",
        "read": "allow",
        "question": "deny",
        "task": "deny"
      }
    },
    "sysop": {
      "description": "Local 4B operator. Fast but weak at instructions; use sysop8 for GUI work.",
      "model": "ollama/abliterated-4b-32k:latest",
      "temperature": 0.1,
      "steps": 20,
      "prompt": "<same prompt>",
      "permission": {
        "bash": "allow",
        "question": "deny",
        "task": "deny"
      }
    }
  },
  "mcp": {
    "servers": {
      "hands": {
        "type": "local",
        "command": ["node", "C:\\path\\to\\vidact\\mcp\\hands-mcp.js"],
        "enabled": true
      }
    }
  }
}
```

Notes:

- Register the provider's models normally (`ollama`, or an OpenAI-compatible
  router). The agent only needs a `provider/model` id it can resolve.
- `"question": "deny"` stops the model from pausing to ask the user; `"task":
  "deny"` keeps it from spawning subagents that also narrate.
- `steps` bounds the loop. 60 is enough for a real task; 20 suits the 4B.

Run it:

```powershell
opencode-cli.exe run --auto --agent sysop8 "Look at the screen, find the text 'Save', and click it."
```

`--auto` approves anything not explicitly denied. Without it, every tool call
waits for a click.

---

## Model size reality

| Model class | CLI through bash | MCP through Code Mode |
| --- | --- | --- |
| 4B local / abliterated | Works for one or two commands; loops on multi-step GUI work | No — cannot write the JS |
| 8B local / abliterated | **Recommended.** Tested end to end | No |
| 14B+ local | Good | Usually yes |
| Routed / cloud | Good | Yes |

A small model still repeats one look, or stops with no answer. The runner now
handles both: after two identical actions it tells the model to answer, and a
job that runs out of steps with no answer is marked `failed`, not `done`.

### All local models, measured

`agent.ps1 check --max-steps 4` drives Vidact once with every installed Ollama
model. Task: read the active window and say its title. Result on 2026-12-13:

| Model | Result | Steps |
| --- | --- | --- |
| `qwen3-agent:8b` | pass | 1 |
| `qwen3:8b` | pass | 2 |
| `abliterated-4b-32k:latest` | pass | 1 |
| `abliterated-4b:latest` | pass | 1 |
| `huihui_ai/qwen3-abliterated:4b` | pass | 2 |
| `abliterated-fast:latest` | pass | 1 |
| `huihui_ai/qwen3-abliterated:8b` | pass | 1 |

7 of 7 passed. Run `agent.ps1 models` to see what this PC has today, then
`agent.ps1 check` again after you add a model.

Why small models avoid MCP: this OpenCode build exposes MCP tools only through
its Code Mode sandbox, so the model must emit valid JavaScript
(`await tools.hands.see({})`). That is a second language and a second failure
mode. The CLI is one PowerShell line.

---

## Routed models

Point the agent at any OpenAI-compatible router, for example OmniRoute:

```json
{
  "agents": {
    "sysop-cloud": {
      "model": "omniroute/auto/best-chat",
      "temperature": 0.1,
      "steps": 80,
      "prompt": "<same prompt, but allow MCP: remove the 'do not write JavaScript' line>",
      "permission": { "bash": "allow", "question": "deny", "task": "deny" }
    }
  }
}
```

A routed model can use either path: `win.ps1` through bash, or the `hands` MCP
tools through Code Mode. Give it the MCP tool names in the prompt, because it
cannot discover them reliably on its own:

```
see, find_text, inspect_window, screenshot, click, type, hotkey, launch,
list_windows, focus_window, window_action, clipboard_get, clipboard_set
```

---

## Admin windows

If the target is elevated — Task Manager, an administrator terminal, an installer
— put the word `elevate` in front of the verb:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\<you>\.agents\win\win.ps1 elevate list Taskmgr
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\<you>\.agents\win\win.ps1 elevate type 0x1A2B "hello"
```

That needs `win.ps1 elevate setup` once, run by you, with a single UAC click. A
normal process gets `type=sent ... verified=no` and nothing happens; that is
Windows blocking it, not a Vidact bug.

Do **not** put `elevate` in a small model's prompt by default: it is a second word
to remember, and 4B/8B models drop it. Add it only for a task that is about an
administrator window.

---

## Freebuff / Codebuff

Freebuff is an Electron app with a local BYOK loop. It can run local tools, but
its hosted-tool bridge throws `HostedServiceUnavailableError("Hosted service
tools are unavailable in a direct BYOK run")` by design. That is a product
boundary, not something Vidact can patch from outside. Use the OpenCode CLI, or
any harness that can run a shell command, for full agency.

---

## Checking that a model is really acting

Ask for a task whose result you can verify outside the model:

```powershell
opencode-cli.exe run --auto --agent sysop8 "Open Notepad, type VIDACT WORKS, then read the window back and quote the character count."
```

Then check independently:

```powershell
$hwnd = (& $w list Notepad | Select-String '^0x') -replace '\s.*',''
& $w uia-text $hwnd
```

If the model's answer disagrees with `uia-text`, the model is narrating. Tighten
the prompt, lower `temperature` to 0.1, and prefer `sysop8` over `sysop`.

---

## Kilo Desktop: native GGUF, no Ollama

Kilo Desktop ships its own local model server (`kilo.local-inference`), a
bundled `llama.cpp` build. Adding a `.gguf` there gives Kilo a model it serves
itself: no Ollama endpoint, no routing, and no second app to keep running.

### Where the state lives

```
%APPDATA%\Kilo Desktop\plugins\kilo.local-inference\
  models.json                 the model store (what Settings > Local Model Server lists)
  runtime\models.ini          the preset the bundled llama-server is started with
  runtime\api-key             bearer token for Kilo's own OpenAI-compatible API
  models\                     optional copies of imported files
```

A `models.json` entry is small and explicit:

```json
{
  "id": "qwen3-abliterated-8b-1bf41ba3",
  "name": "qwen3-abliterated-8b",
  "path": "C:\\Users\\offic\\KiloModels\\qwen3-abliterated-8b.gguf",
  "available": true,
  "addedAt": 1797132087266
}
```

`id` must be unique; `name` is what the model picker shows.

### Staging a GGUF without duplicating it

Ollama keeps weights content-addressed under `~\.ollama\models\blobs`. An NTFS
hardlink costs no extra disk and gives Kilo a stable `.gguf` path:

```powershell
$blobs = "$env:USERPROFILE\.ollama\models\blobs"
New-Item -ItemType Directory -Force "$env:USERPROFILE\KiloModels" | Out-Null
New-Item -ItemType HardLink -Path "$env:USERPROFILE\KiloModels\qwen3-abliterated-8b.gguf" `
  -Target "$blobs\sha256-6da140..." | Out-Null
```

Only real weight blobs are GGUFs. Confirm the magic bytes before importing:

```powershell
$b = [IO.File]::ReadAllBytes($path)[0..3]; -join ($b | ForEach-Object { [char]$_ })   # GGUF
```

### Adding it in Kilo

Settings → **Local Model Server** → **+ Add model** → **Import** → **Local
GGUF**, then pick the file. Kilo registers it in `models.json`, writes a preset
into `models.ini`, and lists it with the tag *Imported GGUF*.

To register one programmatically, add the entry to `models.json` and restart
Kilo — it rereads the store at start:

```powershell
Get-Process kilo-desktop | Stop-Process -Force
Start-Process "C:\Users\<you>\AppData\Local\KiloDesktop\app-<ver>\kilo-desktop.exe"
```

### Loading is on demand

Kilo starts `llama-server` with `--no-models-autoload`, so a registered model is
**not** resident until something asks for it. Kilo does that itself the first
time you send a message with the model selected; there is no separate Load
button in the UI (the row menu only offers *Remove* and *Show in File
Explorer*). The router exposes the same operation over HTTP:

```powershell
$rt   = "$env:APPDATA\Kilo Desktop\plugins\kilo.local-inference\runtime"
$key  = (Get-Content "$rt\api-key" -Raw).Trim()
$port = (Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" |
  Where-Object { $_.CommandLine -match '--models-preset' } |
  ForEach-Object { [regex]::Match($_.CommandLine,'--port (\d+)').Groups[1].Value } |
  Select-Object -First 1)
$h = @{ Authorization = "Bearer $key" }

(Invoke-RestMethod "http://127.0.0.1:$port/v1/models" -Headers $h).data |
  ForEach-Object { "{0} [{1}]" -f $_.id, $_.status.value }        # loaded / unloaded

Invoke-RestMethod -Method Post "http://127.0.0.1:$port/models/load" -Headers $h `
  -ContentType 'application/json' -Body '{"model":"<id>"}'
```

That endpoint is exactly what Kilo calls, so loading through it puts the model
in the same state as using the app. Verify with a real completion:

```powershell
Invoke-RestMethod -Method Post "http://127.0.0.1:$port/v1/chat/completions" -Headers $h `
  -ContentType 'application/json' -Body '{"model":"<id>","messages":[{"role":"user","content":"Say READY"}],"max_tokens":64}'
```

### Sizing on a small GPU

`--models-max` is what Kilo passes; the **Models kept loaded** setting decides
how many stay resident. Two models at once is only safe if their weights plus
their contexts fit in VRAM — an 8 GB card can hold an 8B *or* a 4B comfortably,
not both. If loading fails while another app (Ollama, another Kilo session) is
holding VRAM, the fix is to free it first:

```powershell
ollama ps                       # what Ollama is holding
ollama stop <model>             # release it
nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader
```

Kilo reports `Local inference could not start. Check the model files and try
again.` when the start fails; the Error/Running switch in that settings page
restarts it once memory is free.

---

## Measured on this PC (RTX 4070 Laptop, 8 GB)

Same model, same prompt, only the preset changed:

| Model | Context | Generation |
|---|---|---|
| Qwen3 4B, Kilo default (no preset) | 40 960 | 12.0 tok/s |
| Qwen3 4B, tuned preset | 16 384 | **61.0 tok/s** |
| Qwen3 8B, tuned preset (Kilo) | 8 192 | **38.9 tok/s** |
| Qwen3 8B, standalone bench | 8 192 | 27.6 tok/s (batch 1024) |

The tuned child process showed exactly what the preset asked for:

```
--batch-size 2048 --ctx-size 16384 --cache-type-k q8_0 --cache-type-v q8_0
--flash-attn on --n-gpu-layers 99 --parallel 1 --reasoning off --ubatch-size 512
```

and `37/37` layers on the GPU for the 8B.

Apply or re-apply it at any time:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\kilo-tune.ps1 -Verify
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\kilo-tune.ps1 -RestartKilo -Verify
```

Three rules the script enforces:

1. **No BOM in `models.ini`.** A BOM produces
   `failed to parse server config file` and the router exits.
2. **Hardware keys go in `[*]`.** Per-model hardware keys are not reliably
   inherited by the spawned child.
3. **One model resident.** On 8 GB, an 8B at 8 k or a 4B at 16 k fits; two do
   not. Free Ollama first (`ollama ps`, `ollama stop <name>`).
