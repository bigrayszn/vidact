# Vidact agents, subagents and background jobs

Vidact can run **agents** — a local model loop that looks at the screen and
acts through the same proven verbs — and it can run them **in the foreground
or in the background**. A background agent runs in its own hidden process with
its own job id, log and result, so it does not steal focus or interrupt what
you are doing. You choose the mode per task.

Runner: `win/agent.ps1`.

## The loop

Each turn the agent:

1. **Looks** — `see --screen` for the whole desktop, or `see <window> --behind`
   for the working window (covered windows are captured without raising them),
   every line prefixed with the screen pixel `[x,y]` of its first word. The
   context also names the **ACTIVE WINDOW**, read from Win32 each turn, so
   "which window is in front" is answered instead of guessed.
2. **Decides one action** — the model is schema-locked to a fixed action list
   (`see`, `window`, `find`, `click`, `type`, `keys`, `wait`, `uia`,
   `uia-text`, `launch`, `close`, `none`). It cannot invent verbs or free-form
   pixels. The runner validates the field each action needs (`title`, `word`,
   `text`, or `key`) and never executes a blank action.
3. **Acts** through `win.ps1` (in the working window `@` when one is set),
   bound to the window's **exact handle**. Several windows can share a title
   (every Notepad is "Untitled - Notepad"), so the handle, not the title, is
   what `type`, `keys`, `uia`, `uia-text`, `close` and later reads use.
4. **Answers or fails** — it sets `done=true` and puts the verified result in
   the `answer` field. If it runs out of `--max-steps` with no answer, the job
   is marked `failed`. A reply that is not valid JSON gets one short retry,
   then the job fails. Broken output never counts as a result. Repeating the
   same action, or retyping already-verified text, fails the job honestly
   instead of reporting a false `done`.

This is the same look → act → verify discipline a human uses, and it is why a
small local model stays on the rails: it chooses *what* to do, the toolkit does
*how*, and every step is checked against the real screen.

## Foreground vs background

| | Foreground | Background |
|---|---|---|
| Command | `agent.ps1 run "<task>"` | `agent.ps1 run "<task>" --bg` |
| Output | streams in your terminal | goes to the job log |
| Focus | may act on screen now | hidden process; no focus steal |
| Control | Ctrl+C | `status` / `logs` / `wait` / `stop` |

Background is the default choice when you want Vidact to keep working while you
do something else. Start it, get a job id, and check on it whenever you like.

In a background job the worker also passes `--bg` to the `type`, `keys` and
`click` actions (click becomes `findtext … --click --bg`, in the working window
when one is set), so those actions are **posted** to the target window: the
window is never focused and the real cursor never moves. The result lines say
`mode=bg` (for example `type=ok ... verified=yes mode=bg`), and a posted key
that changed nothing visible is reported as `keys=delivered ... effect=none`
instead of success. The `uia` action still uses the foreground `uia-click` verb;
keep background tasks on text actions where you can.

## Commands

```powershell
# local models this PC can drive
.\win\agent.ps1 models

# drive Vidact with every local model, one after the other, and print pass or fail
.\win\agent.ps1 check --max-steps 4

# drive it with one model only
.\win\agent.ps1 check --model "huihui_ai/qwen3-abliterated:4b"

# foreground: watch it work
.\win\agent.ps1 run "open Notepad and type hello world"

# background: hand it off, keep your focus
.\win\agent.ps1 run "open Notepad and type hello world" --bg
#   started 202612130916097030ff in background (pid 12345)

.\win\agent.ps1 status 202612130916097030ff
.\win\agent.ps1 logs   202612130916097030ff --tail 40
.\win\agent.ps1 wait   202612130916097030ff --timeout 300
.\win\agent.ps1 stop   202612130916097030ff
.\win\agent.ps1 list
```

Options for `run` / `sub`:

- `--bg` / `--fg` — background or foreground (default foreground).
- `--model M` — any model from `agent.ps1 models`, e.g.
  `huihui_ai/qwen3-abliterated:8b` (Ollama) or
  `qwen3-abliterated-4b-318285` (Kilo).
- `--engine auto|ollama|kilo` — which local server to drive. `auto` (the
  default) picks Kilo when its router is running, and treats any name with
  `:` or `/` as an Ollama tag.
- `--max-steps N` — hard cap on look→act turns (default 12). No answer in
  that many turns is a failure.
- `--name X` — a label for the job.

## Two engines, one loop

The same loop drives either local server. Nothing else changes.

| Engine | Server | Model names |
|---|---|---|
| `kilo` | Kilo Desktop's bundled llama.cpp router (`/v1/chat/completions`) | `qwen3-abliterated-4b-318285`, `qwen3-abliterated-8b-1bf41ba3`, `qwen3-8b-a3de86` |
| `ollama` | Ollama (`/api/chat`) | `huihui_ai/qwen3-abliterated:4b`, `abliterated-fast:latest` |

Kilo's router uses a random port and a per-install API key, so both are
discovered at run time from the running `llama-server` command line and
`runtime\api-key`; nothing is hard-coded. Because Kilo starts with
`--no-models-autoload`, the agent loads the chosen model through
`POST /models/load` and waits until the router reports it `loaded`.

```powershell
# fastest local option in Kilo (4B at 16k, ~60 tok/s on an RTX 4070 Laptop)
.\win\agent.ps1 run "open Notepad and type hello" --engine kilo `
  --model qwen3-abliterated-4b-318285

# big model, still on the GPU
.\win\agent.ps1 run "open Notepad and type hello" --engine kilo `
  --model qwen3-abliterated-8b-1bf41ba3

# check every Kilo model in turn
.\win\agent.ps1 check --engine kilo --max-steps 4
```

`agent.ps1 models` lists both servers side by side and shows whether each
Kilo model is `loaded` or `unloaded`.

## Subagents and parallel work

`sub` starts one agent per task. Each is an independent job with its own
screen context, log and result.

```powershell
# two helpers in parallel, in the background
.\win\agent.ps1 sub "open Calculator" "open Notepad" --parallel --bg

# or wait for them together in the foreground
.\win\agent.ps1 sub "check the Downloads folder" "count open windows" --parallel
```

`--parallel --bg` returns immediately with the job ids; `--parallel` without
`--bg` runs them concurrently and waits, printing each result.

## Jobs on disk

Everything a job did is auditable:

```
%LOCALAPPDATA%\Vidact\jobs\<id>\
  meta.json     status, pid, task, steps, result, error, timestamps
  log.txt       every look, decision, action and result
  result.json   final {id, status, result|error, steps}
  exit.code     the worker's own exit code
```

Nothing is hidden: no registry run keys, no services. `stop` kills the worker
and marks the job stopped.

## Model and toolkit

- Model defaults to the fastest thing already running: if Kilo's router is up
  it picks a 4B (else a loaded model, else the first one), otherwise it falls
  back to `huihui_ai/qwen3-abliterated:8b`. Override with `--model`,
  `VIDACT_MODEL`, or `VIDACT_ENGINE` for the engine. With the Ollama engine
  the model is kept resident (`keep_alive = -1`) so turns stay fast; with Kilo
  it is loaded once through the router and stays resident until Kilo or the
  tuner unloads it.
- The toolkit defaults to `win.ps1` next to `agent.ps1`. Override with
  `VIDACT_PS1`.
- Ollama endpoint defaults to `http://127.0.0.1:11434`; override with
  `OLLAMA_HOST`.
- Screen text is repaired before it is sent (unpaired surrogates and control
  bytes removed) and bodies are sent as UTF-8 bytes. Without that, one OCR
  glyph can make llama.cpp reject the whole request with
  *ill-formed UTF-8 byte*.
- A read-only task finishes as soon as it has a read. If the model puts the
  sentence in `thought` and leaves `answer` empty, the loop accepts it after a
  successful read instead of asking again for four turns.

## Why it behaves

- **Schema-locked verbs.** The model's output is constrained to a JSON schema
  whose `action` is an enum of real verbs. It cannot hallucinate `close_window`
  or emit free-form coordinates.
- **Screen truth every turn.** OCR text with pixel coordinates is the only
  input, so decisions are grounded in what is actually on screen.
- **Verified completion.** `done` is only accepted after the agent has looked
  at the result. A wrong click shows up instantly and it re-plans.
- **Guarded loops.** Missing action fields are rejected, the same action three
  times in a row fails the job, and already-verified text is not retyped until
  a readback shows it absent.
- **Ambiguous titles resolve.** Windows Terminal exposes one window per tab with
  the same title. When a read answers *matched N windows*, the agent takes the
  first match (`--first`) and proves it from the readback instead of failing.
- **Parallel subagents share one model.** Kilo runs one model at a time; when
  two subagents ask for it together the router answers *model limit reached*.
  That is treated as "wait for the other load", not a failure, so both jobs run.
- **Handle-bound work.** A title is only a lookup hint: once a window is read,
  later reads and input target its handle. This is what stops "Untitled -
  Notepad" from meaning a different, empty Notepad.
- **Launch binds its window.** After `launch`, the window that did not exist a
  moment ago becomes the working window (snapshot diff, with the launcher pid
  as fallback), so the first `type` lands in the app that was just opened.
- **Read-only tasks end.** When the task is a question (read/say/list/which/…)
  and the model leaves the sentence in `thought` with `answer` empty, one nudge
  is given, then that sentence is accepted as the result.
- **Bounded and honest.** `--max-steps` caps runaway loops; exhausting them
  without a verified answer records `status=failed` with an `incomplete:`
  error. Every step is logged.

## Deterministic verb-step jobs (`jobs.ps1`)

For work that must run exactly as written — no model decisions — `win/jobs.ps1`
executes a JSON program of `win.ps1` verb steps and verifies every step against
its evidence line. Foreground blocks; background returns a job id immediately,
runs hidden, and its `type`/`keys`/`click`/`findtext` steps post input with
`--bg`, so the user's screen is never touched. Steps can spawn subagents, in
parallel with `{ "agents": [...], "parallel": true }`. Jobs live in
`%TEMP%\vidact-jobs\<id>\`; control them with `-Wait`, `-Status`, `-Log`,
`-Stop`, `-ListJobs`, or the MCP `job_*` tools. See `docs/commands.md`
("Verb-step jobs") for the job file format.
