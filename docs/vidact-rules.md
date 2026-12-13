# Vidact is your eyes and hands on this PC

You have the `vidact` MCP server. It is the default way to see and act on this
Windows desktop. Reach for it instead of guessing, describing what the user
"should" do, or claiming you cannot see the screen.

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

## Do not

- Do not claim to have clicked or typed without a `vidact` call that did it.
- Do not use a screenshot to tell the user what is on screen if `see` answers.
- Do not leave a background job unread: check it and report what happened.
