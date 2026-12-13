# Vidact command reference

Every command is run as:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File win\win.ps1 <verb> [args]
```

Each command prints progress lines and ends with **one result line**. The result
line is the part to trust. Exit code is `0` on success and non-zero when the
verb throws.

## Selectors

A selector names a window. Accepted forms:

| Form | Example | Matches |
| --- | --- | --- |
| hex handle | `0x1A2B4C` | that exact window |
| prefixed handle | `hwnd:0x1A2B4C` | that exact window |
| process id | `pid:1234` | windows of that process |
| process name | `proc:notepad` | windows of that process |
| class name | `class:Notepad` | windows of that class |
| title substring | `Notepad` | any visible title containing it (case-insensitive) |
| title wildcard | `*Notepad` | glob match on the title |

`--first` takes the first match instead of refusing when several match.
`--force` lets `type` and `click` accept a non-explicit selector (dangerous).
`--bg` runs the input verbs (`type`, `keys`, `click`, `findtext`) without taking
focus; see [Background mode](#background-mode---bg) below.

---

## Eyes

### `look`
Read the whole desktop. Each line is `[x,y] text`, where x,y is the screen
coordinate of the first word of that line.

```powershell
& $w look
```

```
look screen=2560x1600 lines=71 words=251 scale=1 ms=825
[36,74] File
[40,136] The quick brown fox jumps over 12 lazy dogs.
```

### `lookwin <selector> [--behind]`
Read one window with coordinates. `--behind` captures a covered window without
raising it (falls back to an error if the app cannot be captured that way).

```powershell
& $w lookwin Notepad
& $w lookwin 0x1A2B4C --behind
```

### `see [selector] [--screen]`
`see` with no argument or `--screen` is the desktop; `see <selector>` is one
window. Kept for compatibility with early agents.

### `ocr <selector> [--behind] [--scale N]`
Print the text lines of a window, then `ocr=ok lines=N words=N ...`.

### `ocr --screen [--scale N]`
Text lines of the whole screen.

### `ocr --file <image> [--scale N]`
Text lines of any picture: PNG, JPG, a saved screenshot, a photo.

### `findword <words...>`
Find text on the screen. Searches the screen first, then each visible window, so
overlapping windows do not hide the label.

```
found='Save' at=812,146 on the screen
found='lazy' at=636,150 in window '*The quick brown fox ... - Notepad'
```

### `clickword <words...>`
Same search, then focus the window (if the match came from one) and click the
match.

```
found='Save' at=812,146 click=ok cursor=812,146 on the screen
```

### `findwordwin <selector> <words...>`
Find inside one window only.

### `clickwordwin <selector> <words...>`
Find inside one window, focus it, click the match. This is the most reliable
"press a button by its label" command.

### `findtext <selector> <words...> [--click]`
Lower-level variant of `findwordwin`.

### `findtext --screen <words...> [--click]`
Lower-level variant of `findword`.

### `uia <selector> [--max N]`
List UI Automation controls with names, control types and automation ids. Better
than OCR for real buttons and fields.

```
- Pane "PRESS ME" id=1183538
uia count=1 0x1A2B4C
```

### `uia-text <selector>`
Read a window through UI Automation text/value patterns.

### `uia-click <selector> <name>`
Invoke a control by name. Prefers InvokePattern, then SelectionItem, then a click
at the control center.

### `uia-set <selector> <name> <value>`
Set the value of a named field, then read it back: `uia-set=ok` or `differs`.

### `shot <selector> <path.png>`
Save a picture of a window: `shot=ok bytes=10002 file=...`.

---

## Hands

### `list [filter] [--all]`
List visible windows (or all windows with `--all`), optionally filtered by a
selector. One line per window:

```
0x1A2B4C | 42472 | Notepad | Notepad | shown | 304,0 332x1019 | check.txt - Notepad
count=1
```

Columns: handle, pid, process, class, state, `x,y wxh`, title.

### `active`
The window with keyboard focus. Useful to check what a click or key will hit.

### `find <selector>`
Resolve a selector to one window and print `hwnd=0x...`.

### `focus <selector>`
Bring a window to the front: `focus=True 0x... title`.

`focus --bg` always refuses: `focus=refused ... mode=bg
reason=background_runs_never_take_focus`. Background runs never steal focus.

### `type <0xHWND> <text> [--delay ms]`
Focus the window and type. Requires an exact handle. Default delay is 12 ms per
key.

```
type=ok 0x1A2B4C chars=8 verified=yes
type=sent 0x1A2B4C chars=8 verified=no
```

`verified=yes` means the text is readable back. `verified=no` means keys were
sent but nothing changed: do not claim success.

With `--bg` the text is posted to the window without focusing it, and the result
carries `mode=bg`: `type=ok 0x1A2B4C chars=8 verified=yes mode=bg`.

### `keys <0xHWND> <combo>`
Send a key combination. Syntax follows SendKeys: `^` Ctrl, `%` Alt, `+` Shift,
`{ENTER}`, `{TAB}`, `{F4}`, and so on.

```
keys=ok 0x1A2B4C keys=^s focus=0x1C0848 title_changed='saved:notes' text_changed=yes
keys=delivered 0x1A2B4C keys={DOWN} focus=0x1C0848 effect=none (...)
keys=failed 0x1A2B4C keys=^s reason=not_foreground focus='Chrome'
```

Before sending, `keys` verifies that the window really holds the keyboard focus,
that it has a focused control, and that the control belongs to it. With `--bg`
the combo is posted to the window's own control instead, the result carries
`mode=bg`, and success still requires evidence (a changed title/text):
`keys=ok 0x1A2B4C keys=x mode=bg text_changed=yes`. If nothing visibly changed it
says `keys=delivered ... effect=none`.

### `click <0xHWND> <x> <y> [--cursor]`
Click inside a window. Without `--cursor` the click is posted to the window;
with it the real pointer moves and clicks. `--cursor` and `--bg` together are
refused (`reason=cursor_needs_foreground`).

```
click=posted 0x1A2B4C at=120,40 into=0x1A2B4E
click=ok 0x1A2B4C at=120,40 cursor=312,140
click=outside 0x1A2B4C at=900,900
```

### `move <0xHWND> <x> <y> [width height]`
Move and optionally resize, then read the new rectangle back.

```
move=ok rect=100,100 800x600 0x1A2B4C
```

### `state <0xHWND> min|max|normal`
Change window state and confirm it:

```
state=ok now=max 0x1A2B4C
```

### `close <selector>`
Ask the window to close, wait up to one second, and confirm:

```
close=ok 0x1A2B4C Untitled - Notepad
close=blocked 0x1A2B4C notes.txt - Notepad     # e.g. a save prompt is open
```

### `wait <selector> <seconds>`
Wait for a window to appear.

### `run <program|file|url>`
Start an app, open a file with its default app, or open a URL.

```
run=ok pid=1234 notepad
```

### `clip-get` / `clip-set <text>`
Clipboard read and write. `clip-set` reads the value back: `clip-set=ok`.

### `--batch <file>`
Run one command per line. Blank lines and lines starting with `#` are skipped.

```
list Notepad
# this is a comment
lookwin Notepad
```

---

## Admin

Windows will not let a normal process type into or click an elevated window.
`elevate` runs any verb at high integrity, inside your own session, through a
single scheduled task.

```
elevate setup     create the helper (one UAC prompt, once)
elevate status    show whether it exists, its level, its last run
elevate off       remove it (one UAC prompt if removal needs one)
elevate <verb> [args...]
```

### `elevate setup`

```powershell
& $w elevate setup
```

```
Approval needed once: click Yes on the Windows prompt.
elevate-setup=ok task=Vidact-Elevated runlevel=Highest (no more prompts)
```

Creates the task `Vidact-Elevated`: it runs
`powershell -File <toolkit>\elevated-run.ps1` as you, interactive logon, highest
available level. It has no schedule; it only runs when `elevate` starts it. It
verifies itself before returning: it runs `list` through the task and checks that
the answer says `admin=True integrity=High`.

### `elevate status`

```powershell
& $w elevate status
```

```
elevate=on task=Vidact-Elevated runlevel=Highest state=Ready last_run='' last_result=0
```

### `elevate off`

```powershell
& $w elevate off
```

```
elevate-off=ok (task removed; nothing runs as admin any more)
```

Removes the task. If deletion needs elevation, it asks once.

### `elevate <verb> [args]`

Any verb in this document. The flags of the inner verb are preserved.

```powershell
& $w elevate list Taskmgr
& $w elevate type 0x1A2B "hello"
& $w elevate keys 0x1A2B "^s"
& $w elevate clickword Save
& $w elevate uia-click 0x1A2B "End task"
```

```
elevate=ok verb=type code=0 admin=True integrity=High ms=3308
```

The result line reports the inner verb's own result, then `elevate=ok` with the
integrity the helper actually had. If the inner verb fails, the exit code is
non-zero and the line starts with `elevate=failed`.

What the helper refuses:

| Input | Result |
| --- | --- |
| a verb that is not in this toolkit | `Verb 'x' is not allowed through the elevated helper.` |
| `--batch` | `Batch mode is not allowed through the elevated helper.` |
| `elevate` itself (recursion) | refused |
| a call while another is in flight | `Another elevated call is still running.` |

Every call is appended to `%LOCALAPPDATA%\Vidact\elevated.log`:

```
2026-12-13T03:41:07 id=9f2... user=DELL-ALIENWARE-\BiG RAY admin=True verb=type code=0 ms=3308 args=0x320F4E ELEVATED HANDS OK 123
```

### What a normal process can still do with an admin window

| Operation | Normal process | Needs `elevate` |
| --- | --- | --- |
| `look` (desktop pixels) | yes | no |
| `uia-text`, `uia` (read) | yes | no |
| `lookwin` (per-window capture) | no, reports it | yes |
| `type`, `keys`, `click` | no, reports `verified=no` | yes |
| `close` | often blocked | yes |

---

## Background mode (`--bg`)

Append `--bg` to an input verb to deliver input **without taking focus** and
without moving the real cursor, so the user can keep working in another window.
Supported by `type`, `keys`, `click` and `findtext [--click]`; results carry
`mode=bg` (`type=ok ... verified=yes mode=bg`, `keys=ok ... mode=bg
text_changed=yes`, `click=posted ... mode=bg`).

How it works: text and keys are posted as window messages to the target window's
own control, and clicks are resolved to the child control under the point
(buttons also get `BM_CLICK`). Covered windows work. `focus --bg` refuses
(`reason=background_runs_never_take_focus`), and `click --cursor --bg` is refused
(`reason=cursor_needs_foreground`). For reading a covered window without raising
it, use `see --behind` / `ocr --behind`. Background `agent.ps1` jobs pass `--bg`
to their `type`/`keys`/`click` actions automatically.

Background delivery is reported honestly: if a posted key changed nothing
visible, `keys` says `keys=delivered ... effect=none` rather than `ok`.

---

## Verb-step jobs (`jobs.ps1`)

Run a JSON list of verbs as one deterministic job (no model), foreground
(blocking) or background (hidden worker, job id returned immediately):

```powershell
powershell -File win\jobs.ps1 -Tasks job.json -Mode foreground
powershell -File win\jobs.ps1 -Tasks job.json -Mode background
powershell -File win\jobs.ps1 -Wait <jobid> [-TimeoutSec 600]
powershell -File win\jobs.ps1 -Status <jobid>        # or -ListJobs
powershell -File win\jobs.ps1 -Log <jobid> [-Tail 50]
powershell -File win\jobs.ps1 -Stop <jobid>
```

Job file: `{ "name": "...", "mode": "foreground|background", "steps": [...] }`
(a bare steps array also works). Step forms:

| Step | Meaning |
| --- | --- |
| `{ "verb": "type", "args": [...], "mode": "...", "expect": "<regex>" }` | Run `win.ps1 type ...`. `expect` is matched against the step's evidence line. |
| `{ "run": "see Notepad" }` | Same, as one command line. |
| `{ "do": "wait", "seconds": 2 }` | Sleep. |
| `{ "agent": { "name": "...", "steps": [...] } }` | One subagent (its own job). |
| `{ "agents": [...], "parallel": true }` | Start all subagents first, then wait: they run at the same time. Without `parallel` they run one after another. |

A job-level `"mode"` is the default for every step; a step's `"mode"` overrides
it. Background steps pass `--bg` to the input verbs above and `--behind` to
`see`. Subagent depth is capped at 3. Jobs live in
`%TEMP%\vidact-jobs\<jobid>\` (`meta.json`, `result.json`, `log.txt`); every step
records its `ok` flag and evidence. A step is ok only on evidence: exit code 0,
no `failed`/`refused`/`delivered`/`verified=no`/`effect=none` token, or a match
against its `expect` regex.

The MCP tools `job_run`, `job_status`, `job_log`, `job_wait` and `job_stop`
wrap this runner (distinct from the model-driven `agent_*` tools).

---

## Result vocabulary

| Token | Meaning |
| --- | --- |
| `ok` | Verified. Extra fields carry the evidence. |
| `sent` | Input was delivered but could not be verified. |
| `delivered` | Same as `sent`, used by `keys`. |
| `failed` | The action did not happen. `reason=` says why. |
| `outside` | A click landed where that window has no control. |
| `blocked` | A close was refused (save prompt, modal dialog). |
| `refused` | The verb refused on purpose. `reason=` says why (e.g. `focus --bg`). |
| `differs` | The window did not end up in the requested state. |
| `verified=yes` | The expected text is readable back. |
| `verified=changed` | Something in the window changed. |
| `verified=no` | Nothing changed. |

If a result is not `ok`/`verified=yes`, treat the action as **not done**.

---

## Safety rules

1. `type` and `click` demand an exact handle or `pid:`. A bare title is refused
   so a model cannot type into the wrong window.
2. `keys` refuses to claim success on a non-focused window.
3. `close` reports `blocked` instead of pretending the app closed.
4. `uia-set` reads the field back and reports `differs` if the value did not take.
5. The self-test only touches windows it starts itself.
6. Background (`--bg`) runs never take focus: `focus --bg` is refused outright.
