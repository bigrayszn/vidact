# Vidact

**Version 1.7.0** · [CHANGELOG.md](CHANGELOG.md)

**Eyes and hands for any Windows app.** See what a window shows, read it, click
it, type into it, and let background agents do long jobs without taking over
your screen.

Vidact is a small PowerShell toolkit with a C# helper. It drives real windows on
your own desktop: no accessibility server to install, no OCR engine to
download, no driver.

```
+----------------------------------------------------------------+
|  EYES                          HANDS                           |
|  uia-text  control text        type   real keys                |
|  uia       list controls       keys   shortcuts                |
|  ocr       read a picture      click  mouse or window message  |
|  see       text + coordinates  uia-click  press by name        |
|  findtext  find and click      uia-set    fill a field         |
+----------------------------------------------------------------+
|  AGENTS: one local model loop per task, foreground or background|
+----------------------------------------------------------------+
```

## Why it is called Vidact

*Vid* (see) + *act*. One word for the two halves that make an agent useful on a
desktop: it must see the screen, and it must act on it.

## What it does

| Verb | What it does | Example |
|---|---|---|
| `list [filter]` | windows with handle, pid, app, rect, title | `win.ps1 list class:CabinetWClass` |
| `active` | the window in front | `win.ps1 active` |
| `find <target>` | print the handle only | `win.ps1 find Notepad` |
| `focus <target>` | bring a window to the front | `win.ps1 focus firefox` |
| `type <target> <text>` | type real keys; `ok` only when the text reads back | `win.ps1 type 0x1A2B "hello"` |
| `keys <target> <keys>` | key combo; `ok`, `delivered` or `failed` with a reason | `win.ps1 keys 0x1A2B "^s"` |
| `click <target> <x> <y> [--cursor]` | click inside a window | `win.ps1 click 0x1A2B 40 60` |
| `rect <target>` | window position and size | `win.ps1 rect Notepad` |
| `move <target> x y [w h]` | place and size a window, checked | `win.ps1 move Notepad 100 100 800 600` |
| `close <target>` | close, reports `blocked` if a dialog holds it | `win.ps1 close 0x1A2B` |
| `shot <target> <file.png>` | save a window picture, even if covered | `win.ps1 shot explorer e.png` |
| `wait <target> [seconds]` | wait for a window to appear | `win.ps1 wait "note.txt" 15` |
| `see <target>` | screen text of a window with `[x,y]` per line | `win.ps1 see Notepad` |
| `see --screen` | screen text of the whole desktop | `win.ps1 see --screen` |
| `ocr <target> [--behind] [--scale n]` | read a window from a picture; no text API needed | `win.ps1 ocr 0x1A2B --scale 2` |
| `ocr --file <image>` | read text from any picture | `win.ps1 ocr --file shot.png` |
| `findtext <target> "words" [--click]` | find words, then click them | `win.ps1 findtext Notepad "Save As" --click` |
| `uia <target>` | list controls: buttons, menus, fields | `win.ps1 uia Notepad` |
| `uia-text <target>` | read the control text | `win.ps1 uia-text 0x1A2B` |
| `uia-click <target> <name> [--inside <parent>]` | press a control by name | `win.ps1 uia-click 0x1A2B "Close Tab" --inside notes.txt` |
| `uia-set <target> <name> <value>` | put text in a field by name | `win.ps1 uia-set explorer "Address" "C:\Temp"` |
| `run <program\|path\|url>` | start a program, file or page | `win.ps1 run notepad` |
| `elevate …` | optional admin helper for elevated windows | `win.ps1 elevate status` |

### Status words, not booleans

Every verb answers with a status you can trust:

* `ok` — proof that it worked (text read back, title changed, window gone).
* `sent`, `posted`, `delivered` — the action was delivered, but nothing visible
  changed yet.
* `failed`, `differs`, `blocked` — with a reason.

Example: `type=ok 0x462057C chars=16 verified=yes how=input`.

`how=input` means real keys. `how=posted` means the window was typed into
directly, because another app held the foreground.

## The eyes work without a text API

Many apps have no text API at all: games, image viewers, canvases, remote
sessions. Vidact reads them from a picture of the window, using the OCR engine
that ships inside Windows (`Windows.Media.Ocr`). Nothing is installed.

Real proof, Photos app (`uia-text` sees only the toolbar, so the picture is the
only source):

```
win.ps1 uia-text 0x5170C      -> toolbar labels only
win.ps1 ocr 0x5170C --scale 2 -> "This domain is for use in documentation
                                  examples without needing permission..."
```

## Safety: hands only on the window you name

Typing, key presses, clicking, closing, `uia-click` and `uia-set` accept only:

* `0x1A2B` or `hwnd:0x1A2B` — one handle,
* `pid:1234` — one process,

and they refuse a title part, or any selector that fits more than one window:

```
Refused: 'type' needs the window you mean. Use 0xHWND, hwnd:0x..., or pid:N.
Refused: 'pid:43308' fits 2 windows, so nothing was done. Name one with 0xHWND.
```

Windows shell windows (taskbar, desktop, start menu) are refused too.
`--force` is the only override, and you have to type it.

## Speed: one process, one handle

Starting PowerShell costs about half a second. Vidact keeps one process alive
and reuses the window handle with `@` (the last window a verb used):

```powershell
win.ps1 --session
see notepad                  # sets the working window
type @ "hello"               # same window, no lookup
keys @ "^s"
shot @ C:\Temp\a.png
close @
quit
```

`@` (or `last`) names the working window again. If it is gone, the verb says so.

Measured on one machine, File Explorer demo (`app-demo.ps1 -What explorer`):

| Run | Wall time |
|---|---|
| one process per verb | 24.7 s |
| one session, `@` handles | 11.2 s |

## Agents: foreground or background

`agent.ps1` runs one local model loop per task. The model may only pick from a
fixed list of verbs, so a small model cannot invent actions. Every turn starts
with a fresh screen read.

### The task brain (1.6.0)

Before the model sees a task, a deterministic **task brain** in `agent.ps1`
understands it:

- **Single-step file tasks** (`read`, `list`, `search`, `write`, `copy`, `move`,
  `delete`) run the `file` action directly from the task text and answer from
  the verified result. A read gets one model turn to summarize, then falls back
  to the verified excerpt instead of looping.
- **App names are resolved** (`notepad` -> `notepad.exe`, Start Menu shortcuts,
  packaged-app AppIDs). A name that matches several installed apps (`open my
  vpn`) is refused with the candidate list that is actually installed, never
  guessed.
- **Missing action arguments are inferred** from the model's other fields or
  the task text (`launch.text`, `window.title`, `type.text`, `find/click/uia.word`,
  `file.*`), and friendly key names (`ctrl+s`, `enter`) are converted to
  SendKeys syntax (`^s`, `{ENTER}`) before reaching `win.ps1`.
- **Save-as tasks are verified against disk**: `open Notepad, type 'Hello',
  save as test.txt in C:\Temp` runs a deterministic save pipeline
  (`^s` -> type the full path -> `{ENTER}`) and finishes only when the file
  exists.
- **File results stay in context** (the `LAST RESULT:` block plus a longer
  history line) so the model can answer from the real content, not a first-line
  truncation.

### `brain.ps1`: plan, act, verify, learn

`brain.ps1` is the higher-level companion: it learns a home profile of this PC
(OS, GPU, drives, apps), plans the task, acts with full PC access, checks the
expected text after each step, remembers notes between tasks, and can save a
successful run as a replayable skill. It reuses the task brain, so single-step
file tasks and `open <app>` run deterministically without model planning.

```powershell
brain.ps1 "List the files in C:\VidactTest"
brain.ps1 "Read C:\VidactTest\test1.txt and summarize its contents"
brain.ps1 "open calculator"
brain.ps1 "..." -SaveAs tidy      # keep the steps if the task succeeds
brain.ps1 -Replay tidy            # run them again with no model
brain.ps1 -List                   # saved skills
brain.ps1 -Rescan                 # relearn what is on this PC
brain.ps1 "..." -Trust            # no confirmation prompts
```

Hold `Ctrl+Alt+Q` (or create `%LOCALAPPDATA%\Vidact\brain\STOP`) to stop it.
Without `-Trust`, risky commands, deletes, purchases, and form submissions ask
for confirmation first; app opens resolved from Start Menu aliases/shortcuts do
not.

### `vidact.ps1`: one front door

`vidact.ps1` brings everything together in one command. Existing `win.ps1`
verbs and `agent.ps1` / `jobs.ps1` commands pass straight through, so every
existing command keeps working unchanged (`vidact.ps1 see notepad`,
`vidact.ps1 agent run "..." --bg`, `vidact.ps1 jobs -ListJobs`), and the new
commands work on top:

| Command | What it does |
|---|---|
| `vidact.ps1 open chrome` / `inventory` | open an app, folder or URL; learn installed apps and CLI tools |
| `vidact.ps1 do "task"` / `resume` | plan (reviewed once), act, verify expected text; `-Model`, `-Planner`, `-Vision`, `-Dry`, `-Trust`, `-SaveAs name`, `-Rewind`, `-Panel`, `-MaxSteps`, `-MaxMinutes` |
| `vidact.ps1 skills` / `skill name k=v` / `chain a b c` / `record name` / `teach "app" "note"` | replayable skills, recording, and notes |
| `vidact.ps1 find words` / `index [folder]` / `ask "meaning"` | file search and local semantic index |
| `vidact.ps1 sort` / `sort go` / `undo` / `protect [path or word]` | preview/apply Downloads sorting by type, one-step undo, protected paths/words |
| `vidact.ps1 care` / `brief` / `daily 08:00 "task"` / `watch <folder> "task {file}"` | PC care report, brief, daily task, folder watcher |
| `vidact.ps1 voice` / `hotkey` / `remote` | speech, hotkeys, Telegram |
| `vidact.ps1 score [model]` / `stats` | run `tests.json` and show pass rates |

While a task runs, hold `Ctrl+Alt+Q` to stop and `Ctrl+Alt+P` to pause so you
can type a correction. Existing files a `run` command names are backed up
first (`undo` restores them), risky actions ask first unless `-Trust` is given,
and tool output lives in `%LOCALAPPDATA%\Vidact\plus`.

```powershell
vidact.ps1 inventory
vidact.ps1 open calculator
vidact.ps1 do "summarize the newest file in C:\VidactTest" -Dry
vidact.ps1 do "organize my Downloads folder" -SaveAs tidy
vidact.ps1 skill tidy
vidact.ps1 sort            # preview only; add "go" to move
```

```powershell
# foreground: streams here, you watch it
agent.ps1 run "open Notepad and type a shopping list" --fg

# background: hidden worker, your screen stays yours
agent.ps1 run "sort the files in Downloads by date" --bg --name tidy

# several tasks: subagents, at the same time if you want
agent.ps1 sub "task one" "task two" --bg --parallel

# run on Kilo's own local model server instead of Ollama
agent.ps1 run "open Notepad and type hello" --engine kilo `
  --model qwen3-abliterated-4b-318285

agent.ps1 models               # both engines, and what is loaded

agent.ps1 list                 # all jobs
agent.ps1 status <id>          # one job
agent.ps1 logs <id> --tail 20  # its log
agent.ps1 wait <id> --timeout 120
agent.ps1 stop <id>
```

Jobs keep `meta.json`, `log.txt` and `result.json` in
`%LOCALAPPDATA%\Vidact\jobs\<id>`.

Background work runs in a hidden window with `CreateNoWindow`, so it does not
bring any window to the front and does not take your keyboard focus. At the verb
level too: a background job passes `--bg` to `type`, `keys`, `click` and
`findtext`, which posts input straight to the target window without focusing it
or moving the real cursor (`focus --bg` refuses outright).

### Deterministic verb-step jobs (`jobs.ps1`)

`jobs.ps1` runs an exact JSON program of `win.ps1` verbs — no model, every step
verified against its evidence line. Foreground blocks; background returns a job
id immediately and its steps post input with `--bg`, so several jobs and
subagents can run in parallel without touching your screen:

```powershell
powershell -File .\win\jobs.ps1 -Tasks job.json -Mode background
powershell -File .\win\jobs.ps1 -Wait <jobid>
powershell -File .\win\jobs.ps1 -Status <jobid>   # -Log, -Stop, -ListJobs too
```

A step is `{ "verb": "type", "args": ["hwnd:0x1A2B4C", "hello"] }`, a subagent is
`{ "agent": { "steps": [...] } }`, and `{ "agents": [...], "parallel": true }`
runs subagents at the same time. Jobs live in `%TEMP%\vidact-jobs\<jobid>\`. The
MCP `job_run` / `job_status` / `job_log` / `job_wait` / `job_stop` tools wrap the
same runner.

## Local models in Kilo: native and fast

Kilo Desktop has its own local model server (a bundled llama.cpp router). Vidact
registers your GGUFs there directly — no Ollama in the path — and the router
launches them with full GPU offload.

Kilo **owns** `runtime\models.ini`. On every launch it writes that file from
`models.json` and starts the router from it, so a hand-written preset survives
only until the next Kilo start. Kilo's own defaults are already fast on this
card:

| Model | Router context | Measured |
|---|---|---|
| Qwen3 4B | 25 344 total, 4 slots | **63.7 tok/s** |
| Qwen3 8B | 10 240 total, 4 slots | **40.4 tok/s** |

Four request slots also let parallel subagents share the loaded model instead
of waiting for a lease.

`kilo-tune.ps1` can still write an optional preset — larger per-request context
(16 384 for the 4B, 8 192 for the 8B) with one slot — and verifies the router.
Treat it as session tuning: Kilo replaces the file on its next start.

Rules worth knowing:

- Write `models.ini` **without a BOM**; a BOM makes the router fail to parse it.
- Put hardware keys in `[*]`; per-model hardware keys are not reliably inherited.
- Never protect a preset by making `models.ini` read-only: Kilo writes a temp
  file and renames it over the original, and a read-only target makes the
  rename fail with `EPERM`, so the local server never starts.
- One model resident at a time on 8 GB. Free Ollama first: `ollama ps`,
  `ollama stop <model>`.

Register a GGUF natively by adding it to
`%APPDATA%\Kilo Desktop\plugins\kilo.local-inference\models.json`; a hardlink to
Ollama's blob costs no extra disk. Loading is on demand through
`POST /models/load` on the router port.

## Full access for every local model

`full-access.ps1` makes OpenCode, Kilo CLI, Kilo Desktop and Freebuff full-PC
agents:

- allow every action on every resource through the valid V1 `permission` map
  (`{ "read": "allow", "vidact-core_*": "allow", ... }`); the V2 `permissions`
  array is removed because Kilo/OpenCode V1 reject it,
- wire the latest `vidact-core` MCP server (13 tools) and remove legacy
  `vidact` / `hands` / `filesystem` servers that bloat the tool list for local
  models; OpenCode gets `codemode: false` and `protocol: "legacy"` so its v2
  client exposes the MCP tools directly instead of hiding them in code mode,
- load `docs/vidact-rules.md` as instructions (and refresh the old
  `~/.config/kilo/vidact-default.md` copy), so Vidact is the default for
  desktop work,
- mark every configured Ollama model as tool-capable,
- add a managed `AGENTS.md` block and a `skills\vidact\SKILL.md` skill to the
  Freebuff workspace.

It is idempotent, backs up every file it changes with a timestamp and writes a
`.diff` beside the backup, and `-Verify` shows what it would do without
writing. `setup-local-models.ps1` is the companion that wires each Ollama
model itself into Kilo CLI, Kilo Desktop, OpenCode and Freebuff's
`~/.agents/mcp.json`, with a 40960-token default context (matching
`OLLAMA_CONTEXT_LENGTH`) and the same valid permission map. Together they are
the whole "no sandbox, use Vidact" setup:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\full-access.ps1 -Verify
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\full-access.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\setup-local-models.ps1 -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\vidact-core.ps1 -Connect
```

## Shared core for every local model

`win\vidact-core.ps1` is one shared pair of hands for every local model. It
runs one shared MCP server that OpenCode, Kilo CLI, Kilo Desktop and Freebuff
all use. It keeps one tool registry, shared memory and skills, and its own
cursor. It pauses when you use the keyboard or mouse, and `Ctrl+Alt+Q` stops
it. Shared data lives in `%LOCALAPPDATA%\Vidact\shared`.

| Flag | What it does |
|---|---|
| `-Connect` | upsert `vidact-core` in OpenCode, Kilo CLI, Kilo Desktop and `~\.agents\mcp.json`; prune legacy servers; migrate permission maps; back up and diff every change |
| `-Serve` | run the MCP server (your apps start it themselves) |
| `-Scan` | rebuild the tool registry |
| `-Test` | check that the server answers tools/list |
| `-Bench` | time one process per action against one kept-open session |
| `-Cursor` | show the Vidact cursor |
| `-Resume` | allow actions again after `Ctrl+Alt+Q` |
| `-Release` | run all tests, then publish the latest GitHub release after you click Yes |

Three helper scripts in the repo root:

| File | Purpose |
|---|---|
| `fix-agents.ps1` | find why a local model only talks: Ollama tool-call probe, config/tool-bloat/schema/context audit, and a real OpenCode clean-vs-live task (`-Model ollama/qwen3:8b`). `-FixContext` sets the Ollama context to 40960 (restart Ollama after it). Changes nothing unless you ask. Writes `agent-report.txt`. |
| `install-skills.ps1` | install and refresh shared agent skills: `choose-tool`, `open-apps`, `manage-files`, `pc-health`, `use-screen`, `get-tool`, `make-skill`, `vidact-core`. OpenCode and Kilo read `~\.agents\skills`; Freebuff gets a copy. Outdated skills are backed up before updating. Add `-Vidact "C:\path\to\vidact\win"` if Vidact lives elsewhere. |
| `verify-agents.ps1` | check configs, `vidact-core` and skills, then run real random file tasks for OpenCode CLI (live and clean no-Vidact), Kilo CLI and Freebuff CLI. PASS requires the exact `hello` file on disk; logs go to `agent-debug`. |

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\vidact-core.ps1 -Connect
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\vidact-core.ps1 -Test
.\install-skills.ps1
.\verify-agents.ps1
.\fix-agents.ps1 -Model ollama/qwen3:8b
.\fix-agents.ps1 -FixContext
```

## Requirements

* Windows 10 or 11.
* Windows PowerShell 5.1 (already on Windows).
* For agents only: a local model server — Kilo Desktop's bundled llama.cpp
  router (preferred, fastest) or Ollama at `127.0.0.1:11434` — and one model
  that can follow a JSON schema. With neither model nor engine named, Vidact
  picks the fastest one already running.
* Optional: Node.js, for the browser tools in `mcp-call.py`.

No admin rights are needed for any verb. `elevate` is optional and asks once.

## Install

```powershell
git clone https://github.com/bigrayszn/vidact.git
cd vidact
# nothing to build: the C# helper compiles itself on first use
powershell -NoProfile -ExecutionPolicy Bypass -File win\selftest.ps1
```

Test the eyes and hands on real windows:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File win\app-demo.ps1 -What explorer
powershell -NoProfile -ExecutionPolicy Bypass -File win\app-demo.ps1 -What notepad
```

The verbs live in `win\win.ps1`. Run it from the `win` folder, or add that
folder to your `PATH`, then the examples below work as written.

## Files

| File | Purpose |
|---|---|
| `win.ps1` | the verbs, the guard, the OCR and UI Automation helpers, session mode |
| `WindowCtl.cs` | Win32 calls: list, focus, type, keys, click, capture, OCR capture |
| `agent.ps1` | agents, subagents, background jobs, job control, task brain |
| `brain.ps1` | plans, acts, verifies and learns skills; reuses the task brain and win.ps1 |
| `vidact.ps1` | one front door: pass-through to win.ps1/agent.ps1/jobs.ps1 plus open, do, resume, skills, index/ask, sort/undo, care/brief, watch, voice, score |
| `win\vidact-core.ps1` | one shared MCP server (13 tools) for OpenCode, Kilo CLI, Kilo Desktop and Freebuff; `-Connect` wires every agent with valid configs |
| `kilo-tune.ps1` | inspect or session-tune Kilo's native local model server, verify the router |
| `setup-local-models.ps1` | wire every Ollama model into Kilo CLI/Desktop, OpenCode and Freebuff with `vidact-core` and 40960 context |
| `full-access.ps1` | valid V1 allow-all permission map, latest `vidact-core`, Vidact instructions, Freebuff skill |
| `fix-agents.ps1` | diagnose tool bloat, legacy servers, schema mistakes and context; real OpenCode clean-vs-live tests; `-FixContext` |
| `install-skills.ps1` | install and refresh shared skills in `~\.agents\skills` and Freebuff (backup before update) |
| `verify-agents.ps1` | check configs and run real random file tasks for OpenCode CLI, Kilo CLI and Freebuff; PASS only on exact `hello` on disk |
| `jobs.ps1` | deterministic verb-step jobs: foreground/background, parallel subagents |
| `app-demo.ps1` | the Explorer and Notepad demos |
| `selftest.ps1` | 19 checks on real windows |
| `tests/*.ps1` | guard, keys, OCR, UI Automation, click and safety suites |
| `elevate-setup.ps1`, `elevated-run.ps1` | optional admin helper |
| `mcp-call.py` | call MCP servers (filesystem, browser) from a terminal |
| `mcp/hands-mcp.js` | MCP server: 37 tools for seeing, acting and agents |
| `docs/PROMPT.md` | the complete build specification of everything here |

## Tests

Run one suite at a time: the suites open windows with the same names, so a
parallel run gives false failures.

| Suite | Checks |
|---|---|
| `selftest.ps1` | 19 |
| `tests/guard-test.ps1` | 13 |
| `tests/keys-test.ps1` | 11 |
| `tests/ocr-test.ps1` | 10 |
| `tests/ocr-image-test.ps1` | 8 |
| `tests/uia-tab-test.ps1` | 5 |
| `tests/safety-test.ps1`, `tests/move-click-test.ps1` | PASS/WORKS lines |

## Limits

* A command is one line. Use `keys … "{ENTER}"` for Enter, not a newline.
* Small text needs `--scale 2` or more; the window may show a picture smaller
  than its real size.
* A window that is minimized has no picture and no controls to read. Restore it
  first.
* Foreground `keys` needs the window in front; it tries the focus three times,
  then says `reason=not_foreground`. (`keys --bg` posts the combo instead and
  verifies the visible effect.)
* OCR reads glyphs, not logic: digits and `rn`/`m` can be misread at scale 1.

## License

MIT.
