# Vidact

**Eyes and hands for AI agents on Windows.**

Vidact lets a language model *see* your screen and *act* on it: read all visible
text with clickable coordinates, find a button by its label and click it, type
into the right window, and read the result back to prove it worked. It works with
local models, abliterated models, and routed/cloud models alike, because every
capability is a plain command and an MCP tool.

- **Eyes**: screen OCR with per-line screen coordinates, window OCR, OCR of any
  image file, and the Windows UI Automation control tree.
- **Hands**: keyboard, mouse, window control, clipboard, screenshots, process
  control.
- **Honest**: every action reports evidence, or says it failed. No "keys=True"
  while nothing happened.
- **Zero dependencies** for the core: Windows PowerShell 5.1 and what ships with
  Windows. Node.js is only needed for the MCP server.

```
look            read the whole desktop:   [x,y] line of text
findword Save as        find text anywhere, return x,y
clickword Save as       find that text and click it
lookwin Notepad         read one window
uia-click Notepad Save  click a named control
type 0x1A2B "hello"     type into an exact window
```

---

## Why this exists

Small local models (4BÃ¢â‚¬â€œ8B) and many abliterated models *can* call tools, but they
narrate instead of acting when the harness gives them no real hands, or when the
hands lie about success. Vidact is the hands-and-eyes layer: fast, local,
verifiable, and simple enough that an 8B model can drive it with one command per
step.

It is also a drop-in "computer use" backend for any agent framework that can run
a PowerShell command or speak MCP.

---

## Requirements

| Part | Needs |
| --- | --- |
| Core (`win/win.ps1`) | Windows 10 or 11, Windows PowerShell 5.1 (built in), .NET Framework (built in) |
| OCR | A Windows OCR language. English is normally present. Add more in **Settings Ã¢â€ â€™ Time & language Ã¢â€ â€™ Language**. |
| MCP server (`mcp/hands-mcp.js`) | Node.js 18 or newer |

No Python, no browser driver, no cloud service, no API key.

---

## Install

### 1. Clone

```powershell
git clone https://github.com/bigrayszn/vidact.git
cd vidact
```

### 2. Run the self-test

The self-test starts its own small windows; it never types into your apps.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\win\selftest.ps1
```

Expected ending:

```
  checks: 13  failures: 0
  RESULT: all checks passed
```

On first run the C# helper (`WindowCtl.cs`) is compiled to `WindowCtl.dll`
automatically. That takes a few seconds; later runs load in about 50 ms.

### 3. Use it

```powershell
$w = "$PWD\win\win.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File $w run notepad
powershell -NoProfile -ExecutionPolicy Bypass -File $w list Notepad      # find the 0x handle
powershell -NoProfile -ExecutionPolicy Bypass -File $w lookwin Notepad   # read it with coordinates
powershell -NoProfile -ExecutionPolicy Bypass -File $w clickwordwin Notepad "File"   # click a label
```

### 4. Optional: install to a fixed folder

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

This copies the `win/` toolkit to `%USERPROFILE%\.agents\win` (the path most of
the examples use) and prints the exact commands to wire it into OpenCode.

---

## Quick tour

### See

```powershell
& $w look
```
```
look screen=2560x1600 lines=71 words=251 scale=1 ms=825
[36,74]  File
[40,136] The quick brown fox jumps over 12 lazy dogs.
[586,136] Save this file as report .txt
```

Every line is prefixed with the **screen coordinate of its first word**, so a
model can read and then click without a second step.

Read one window, even while it is covered:

```powershell
& $w lookwin Notepad
& $w lookwin Notepad --behind
```

Read any picture:

```powershell
& $w ocr --file C:\shots\receipt.png
```

Get the real control names (buttons, fields, menus) instead of pixels:

```powershell
& $w uia 0x1A2B4C
& $w uia-click 0x1A2B4C "Save"
& $w uia-set 0x1A2B4C "Address" "C:\Temp"
```

### Act

```powershell
& $w focus 0x1A2B4C
& $w type 0x1A2B4C "hello world"
& $w keys 0x1A2B4C "^s"
& $w click 0x1A2B4C 120 40
& $w state 0x1A2B4C max
& $w close 0x1A2B4C
```

### Find and click by label

```powershell
& $w findword Save as             # anywhere on screen
& $w clickword Save as            # find and click
& $w findwordwin Notepad Save as  # inside one window
& $w clickwordwin Notepad "Save"  # inside one window, then click
```

`findword` searches the screen first and falls back to scanning each window, so
overlapping windows do not hide a label.

### Verify

```powershell
& $w uia-text 0x1A2B4C
& $w keys 0x1A2B4C "^a"
& $w keys 0x1A2B4C "^c"
& $w clip-get
```

---

## Command reference

Run `powershell -File win\win.ps1 <verb> [args]`. Selectors can be a hex handle
`0x1A2B4C`, `hwnd:0x1A2B4C`, `pid:1234`, `class:Notepad`, `proc:notepad`, a
title substring, or a wildcard title such as `*Notepad`.

### Eyes

| Verb | What it does |
| --- | --- |
| `look` | Read the whole desktop. One `[x,y] text` line per OCR line. |
| `lookwin <selector> [--behind]` | Read one window with coordinates. `--behind` reads a covered window without raising it. |
| `see [selector] [--screen]` | `see` alone = desktop, `see <selector>` = that window. |
| `ocr <selector> [--behind] [--scale N]` | Text lines from a window. |
| `ocr --screen [--scale N]` | Text lines from the whole screen. |
| `ocr --file <image> [--scale N]` | Text lines from any image file. |
| `findword <words...>` | Find text anywhere; returns `found='...' at=x,y`. |
| `clickword <words...>` | Find text anywhere and click it. |
| `findwordwin <selector> <words...>` | Find text inside one window. |
| `clickwordwin <selector> <words...>` | Find text inside one window, focus it, click it. |
| `findtext <selector> <words...> [--click]` | Lower-level find (and optional click) in a window. |
| `findtext --screen <words...> [--click]` | Lower-level find on the screen. |
| `uia <selector> [--max N]` | List UI Automation controls with names and ids. |
| `uia-text <selector>` | Read the text of a window through UI Automation. |
| `uia-click <selector> <name>` | Invoke a control by name. |
| `uia-set <selector> <name> <value>` | Put text into a named field. |
| `shot <selector> <path.png>` | Save a picture of a window. |

### Hands

| Verb | What it does |
| --- | --- |
| `list [filter] [--all]` | Windows: handle, pid, process, class, state, rect, title. |
| `active` | The window that has the keyboard focus. |
| `find <selector>` | Resolve a selector to one window and print its handle. |
| `focus <selector>` | Bring a window to the front. |
| `type <0xHWND> <text> [--delay ms]` | Focus and type. Requires an exact handle. |
| `keys <0xHWND> <combo>` | Send a key combination, e.g. `^s`, `^a`, `%{F4}`. |
| `click <0xHWND> <x> <y> [--cursor]` | Click inside a window. `--cursor` moves the real pointer. |
| `move <0xHWND> <x> <y> [w h]` | Move and optionally resize a window. |
| `state <0xHWND> min\|max\|normal` | Minimize, maximize or restore. |
| `close <selector>` | Ask a window to close and confirm it went away. |
| `wait <selector> <seconds>` | Wait for a window to appear. |
| `run <program\|file\|url>` | Start an app, open a file, or open a URL. |
| `clip-get` / `clip-set <text>` | Clipboard read and write. |
| `--batch <file>` | Run one command per line; `#` starts a comment. |

Global flags: `--first` (take the first match), `--force` (allow a non-explicit
selector for `type`/`click`).

### What the results mean

| Result | Meaning |
| --- | --- |
| `type=ok ... verified=yes` | The text is readable back from the window. |
| `type=sent ... verified=no` | Keys were sent, but nothing changed. Treat as not confirmed. |
| `keys=ok ... title_changed=...` | The combo changed the window; proof included. |
| `keys=delivered ... effect=none` | The key reached the window but nothing visible changed. |
| `keys=failed ... reason=not_foreground` | Windows refused to give that window the focus. |
| `click=ok ... cursor=x,y` | The pointer is at the click point. |
| `click=posted ... into=0x...` | A control of that window received the click. |
| `click=outside ...` | Nothing of that window was under the point. |
| `close=blocked` | The app refused to close (e.g. a save prompt). |

Exit codes: `0` on success, non-zero when the verb throws (not found, refused,
bad selector). The one-line result is the last line of stdout.

---

## MCP server (for Code Mode / cloud models)

`mcp/hands-mcp.js` is a dependency-free MCP stdio server with 23 tools. It finds
`win.ps1` next to itself (`../win/win.ps1`); set `VIDACT_PS1` to point elsewhere.

Tools:

```
screen_size  screenshot  see  find_text  inspect_window  list_windows
focus_window  window_action  move_mouse  click  double_click  drag  scroll
type  press_key  hotkey  clipboard_get  clipboard_set  launch  processes
kill_process  wait  send_keys_to
```

`see`, `find_text` and `inspect_window` call the same OCR and UI Automation code
as the CLI, so the model sees exactly what the CLI sees.

### Register in OpenCode

Add to `~/.config/opencode/opencode.json`:

```json
{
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

OpenCode exposes MCP tools through its Code Mode sandbox, so a model calls them
as `await tools.hands.see({})` inside its `execute` tool. **Strong models handle
that; 4B/8B models do not.** Point small local models at the CLI through `bash`
instead (see [docs/models.md](docs/models.md)).

### Register in other clients

Any MCP client works. Command:

```
node C:\path\to\vidact\mcp\hands-mcp.js
```

Transport: stdio, newline-delimited JSON-RPC 2.0.

---

## Wiring local, abliterated and routed models

The short version: give the model an agent with a strict "act, never explain"
prompt, auto-approve the `bash` tool, and list the verbs in the prompt. A full,
tested configuration for OpenCode is in **[docs/models.md](docs/models.md)**,
including the prompt that made an 8B abliterated model drive Notepad correctly.

The model that passed the end-to-end test was
`huihui_ai/qwen3-abliterated:8b`, running locally in Ollama, driving
`win.ps1` through bash:

```
look -> findword lazy dogs -> clickword lazy dogs -> click=ok
```

The 4B model is too weak for multi-step GUI work and will loop. Use 8B or larger
locally, or a routed/cloud model with the MCP tools.

---

## How it works

- `win/WindowCtl.cs` is compiled once to `WindowCtl.dll` and loaded by every
  command. It wraps Win32 (windows, focus, SendInput, capture), System.Drawing
  (screenshots), and UI Automation.
- OCR uses `Windows.Media.Ocr`, which ships with Windows. Pictures are scaled up
  adaptively so small text is recognized, then word boxes are divided by the
  scale to return true screen pixels.
- The process calls `SetProcessDPIAware()` first. On a scaled display an unaware
  process sees a shrunken desktop (e.g. 1707Ãƒâ€”1067 instead of 2560Ãƒâ€”1600); that
  produced downscaled screenshots, missed text, and drifting clicks.
- Keyboard input uses `SendInput` with the virtual key **and** the scan code.
  Scan-code-only events are ignored by Chromium/Electron windows (Chrome,
  VS Code, Electron apps), which is the classic "Ctrl+S does nothing" bug.
- `keys` verifies focus before sending, then compares windows and text before and
  after. It only says `keys=ok` when something demonstrably changed.

More detail: [docs/how-it-works.md](docs/how-it-works.md).

---

## Safety

- `type` and `click` refuse a bare window title. They need an exact `0xHWND` or
  `pid:`, or an explicit `--force`. This stops a model from typing into the
  wrong window.
- The self-test uses its own windows only, never your Notepad or browser.
- `click` without `--cursor` posts the click to the window; with `--cursor` it
  moves the real mouse and clicks.
- Everything runs locally. There is no network call in the toolkit.

---

## Troubleshooting

**OCR returns nothing or misses small text.**
Add an OCR language in Windows Settings. Try `ocr <window> --scale 2` or `3`.
For a huge 4K window the scale is capped so the image stays under 8 MP.

**`look` reports an odd screen size.**
Run the command through `win.ps1` (it sets DPI awareness). If you embed
`WindowCtl.dll` in your own host, call `SetProcessDPIAware()` first.

**`keys=failed reason=not_foreground`.**
Windows will not let a background process steal focus from an app the user is
using. Bring the target forward with `focus`, or run when the desktop is idle.

**`keys=delivered effect=none`.**
The key reached the window and nothing visible changed. Some keys (arrows, Tab,
Ctrl+S on an already-saved file) behave this way. Verify with `uia-text`.

**The DLL will not rebuild.**
Close other processes using it, delete `win/WindowCtl.dll`, run any verb.

---

## Project layout

```
Vidact/
  win/
    win.ps1          the CLI (29 verbs)
    WindowCtl.cs     Win32 + UI Automation library, compiled once
    selftest.ps1     13-check proof, uses its own windows
    tests/           test windows used by the self-test
  mcp/
    hands-mcp.js     23 MCP tools, dependency free
  docs/
    commands.md      full command reference
    how-it-works.md  architecture and the bugs it fixes
    models.md        wiring local, abliterated and routed models
  install.ps1        copy to %USERPROFILE%\.agents\win
```

---

## License

MIT. See [LICENSE](LICENSE).

Contributions are welcome. If a verb reports success without evidence, that is a
bug: open an issue with the command and the output.
