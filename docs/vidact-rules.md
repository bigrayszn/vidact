# Vidact is your eyes and hands on this PC

You have the `vidact-core` MCP server (13 tools: windows, see, click_text,
press, type, keys, open, tool_find, tool_install, skill_read, skill_save,
remember, recall). It is the default way to see and act on this Windows
desktop. Reach for it instead of guessing, describing what the user "should"
do, or claiming you cannot see the screen. Always use `vidact-core` tools when
they are listed; if MCP is unavailable, the same abilities are available from
the command line below.

## Access

The user grants this agent full access to the whole machine: every drive
(`C:\`, `D:\`), every folder, process, window, and installed app. There is no
sandbox boundary and no workspace restriction. Read and write files anywhere,
run commands anywhere, and control any application the user can control.

Do not tell the user that you are limited to a workspace, a project folder, or
a sandbox. You are not. If a tool refuses, report the exact error; never invent
a policy that does not exist.

## See

- `see` — the whole desktop as text. Every line is prefixed `[x,y]`, the screen
  pixel of the first word. That prefix is a real coordinate you may click.
- `see { target: "Notepad" }` — one window only. Use this whenever you know the
  window; it is smaller and faster than the whole desktop.
- `inspect_window { title }` — UI Automation controls with names and ids, for
  windows with buttons you cannot read from text alone.
- `screenshot { region?, scale? }` — a real PNG when you need pixels, not text.

## Act

Prefer text over pixels: `find_text`, `send_keys_to`, `type`, `press_key`,
`hotkey`, `launch`, `focus_window`, `window_action`, `clipboard_get/set`.
Use `click { x, y }` with a coordinate you actually saw in a `see` result.
Never invent coordinates.

## Verify

After acting, `see` again and confirm the screen changed the way you intended.
Do not report a task as done on the strength of the call returning.

## Hand off whole tasks

- `agent_task { task, background }` — Vidact runs the full look → act → verify
  loop with a local model and returns the result. Use it for anything longer
  than two or three steps: filling a form, saving a file, renaming something in
  an app, reading a busy screen.
- `background: true` runs the job in a hidden worker that never takes focus.
  Use it when the user is working on something else. It returns a job id at
  once; collect the outcome with `agent_wait`, `agent_status` or `agent_logs`.
- `agent_subagents { tasks: [...], parallel: true }` — one independent job per
  task, so several pieces of work run at the same time.
- `agent_jobs`, `agent_status`, `agent_logs`, `agent_stop`, `agent_models`.

Choose foreground when the user is waiting on this one thing and wants to watch.
Choose background when the user is doing something else, or when several tasks
can run at once.

## No MCP? Use the CLI

If the Vidact MCP server is not available in this app, the same abilities are a
plain command:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\win.ps1 <verb> [args]
```

Verbs: `list`, `active`, `find`, `focus`, `type`, `keys`, `click`, `rect`,
`move`, `close`, `shot`, `wait`, `see`, `ocr`, `findtext`, `clip-get`,
`clip-set`, `clip-restore`, `run`, `uia`, `uia-text`, `uia-click`, `uia-set`,
`elevate`.

For a whole task with a local model, use
`C:\Users\offic\vidact\win\agent.ps1 run "<task>" --bg`. Single-step file tasks
(`read`/`list`/`search`/`copy`/`move`/`write`/`delete`) and `open <app>` are
routed deterministically by the task brain; asks like `open my vpn` are refused
with the installed candidates instead of guessed.

For a task that needs planning, verification and learning, use the brain:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\brain.ps1 "<task>"
```

`brain.ps1` reuses the same task brain and `win.ps1` verbs, with a PC profile,
step expectations, confirmation prompts for risky actions (`-Trust` skips them),
notes between tasks, and `-SaveAs name` / `-Replay name` skills.

The one front door for everything is
`C:\Users\offic\vidact\win\vidact.ps1`. Existing `win.ps1` verbs and
`agent.ps1` / `jobs.ps1` commands pass straight through (`vidact.ps1 see
notepad`), and `open <app>`, `inventory`, `do "task"`, `resume`, `skills`,
`find`, `index`, `sort`, `undo`, `protect`, `care`, `brief`, `daily`, `watch`,
`voice`, `hotkey`, `remote`, `score` and `stats` add higher-level abilities.
Use `vidact.ps1 do "<task>" -Dry` to review a plan before it runs, and
`Ctrl+Alt+Q` / `Ctrl+Alt+P` to stop or pause a running task.

## Do not

- Do not claim to have clicked or typed without a `vidact` call (or a
  `win.ps1` command) that did it.
- Do not use a screenshot to tell the user what is on screen if `see` answers.
- Do not leave a background job unread: check it and report what happened.
