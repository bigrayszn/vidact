# How Vidact works

Vidact is two files of logic plus a small compiled helper:

- `win/win.ps1` — the command surface (29 verbs), selector resolution, OCR
  pipeline, verification, and result lines.
- `win/WindowCtl.cs` — Win32, System.Drawing and UI Automation, compiled once to
  `WindowCtl.dll` and reused by every command.
- `mcp/hands-mcp.js` — a stdio MCP server that exposes screen and input tools to
  agents that speak MCP.

---

## Startup path

`win.ps1` computes its own folder, then:

1. If `WindowCtl.dll` is missing or older than `WindowCtl.cs`, compile the C#
   with `Add-Type -OutputAssembly`.
2. Load the DLL with `Add-Type -Path`.
3. Call `SetProcessDPIAware()`.
4. Dispatch the verb.

Step 3 matters more than it looks. On a display scaled above 100%, a
DPI-unaware process sees a **virtualized** desktop. On a 2560×1600 screen at
150% it reports 1707×1067. Every screenshot is then downscaled, so OCR misses
small text, and screen coordinates no longer match real pixels, so clicks drift.
Making the process DPI-aware fixes all three at once.

---

## Eyes

### Capture

- **Live pixels** (`SaveShotLive`, `CaptureScreenScaled`): copies the real screen
  with `Graphics.CopyFromScreen`. Used when the window is in front. This is the
  most accurate path and avoids the stale frames that modern WinUI/Electron
  windows return from `PrintWindow`.
- **Covered window** (`CaptureScaled` mode `behind`): uses `PrintWindow` with the
  full-content flag. Works for most classic Win32 windows; a few modern apps
  return a blank or stale frame, in which case Vidact raises the window instead
  or reports that it could not capture.
- **Whole desktop**: `GetSystemInformation.VirtualScreen`, so multi-monitor
  layouts and negative coordinates are handled.

### OCR

OCR is `Windows.Media.Ocr`, which ships with Windows. No download, no model file,
no network.

The picture is scaled before recognition:

- small windows (< 700 px wide) are enlarged 3×,
- normal windows 2×,
- large captures (≥ 1400 px wide) stay at 1×,
- the scale is reduced until the scaled image is at most 8 MP, because the OCR
  engine has a maximum dimension.

Each recognized word exposes a `BoundingRect` in **scaled image pixels**. Vidact
divides by the scale and adds the window or screen origin, producing true screen
coordinates:

```
screen_x = origin_x + (box.x + box.width / 2) / scale
screen_y = origin_y + (box.y + box.height / 2) / scale
```

That is why `look` can print `[812,146] Save` and `clickword Save` can click the
same point with no extra step.

### Reading text

Two independent readers:

- **OCR** (`look`, `lookwin`, `ocr`, `findword`) — works on any pixels, including
  games, canvases, remote desktops and web pages drawn inside an app.
- **UI Automation** (`uia`, `uia-text`, `uia-click`, `uia-set`) — exact control
  names, values and actions, but only for apps that expose an accessibility tree.

Vidact prefers UI Automation when a control has a name, and OCR when it does not.

### Phrase matching

`Find-TextInLines` flattens every OCR word into one reading-order stream, keeping
a pointer back to the original word. The needle is reduced to lowercase letters
and digits, and the same reduction is applied to the stream. Searching the
compact stream means a phrase still matches when OCR wraps it across lines
(`lazy` / `dogs .`) or splits punctuation (`report. txt`).

If the whole phrase is missing, Vidact falls back to its longest word of four or
more characters. If the screen pass misses, `findword` re-reads each visible
window.

---

## Hands

### Keyboard

`TypeText` and `SendCombo` use `SendInput`. Two details make the difference
between "reports success" and "actually works":

1. **Both the virtual key and the scan code are sent.** Some old code sends
   scan-code-only events with the virtual key set to zero. Classic Win32 apps
   accept that; Chromium/Electron windows (Chrome, VS Code, Electron apps) ignore
   it. The symptom is the classic "Ctrl+S does nothing, but the tool says True".
2. **Shift state comes from `VkKeyScan`.** Typing `Hello?` produces `hello/` if
   the shift bit is ignored.

### Focus

`SendInput` goes to the focused thread, so `keys` verifies, in order:

1. The target window is the foreground window.
2. It has a focused child control.
3. That control's root window is the target.

If any check fails, the result is `keys=failed reason=...` and nothing is sent.
Windows will not always allow a process to steal focus from what the user is
doing; Vidact reports that honestly instead of pretending.

### Mouse

`ClickAt` can post a click to a specific window (does not disturb the pointer) or
move the real pointer with `SetCursorPos` and click (`--cursor`). After a posted
click, Vidact asks which child window is under the point; if none belongs to the
target it reports `click=outside`.

### Windows

`focus`, `state`, `move`, `close`, and `wait` use standard Win32 calls and then
**read the result back** (`GetWindowRect`, `IsWindowVisible`, `IsWindow`,
`GetForegroundWindow`) before printing `ok`.

---

## Verification model

Every mutating verb answers one question: *what evidence do I have?*

| Verb | Evidence |
| --- | --- |
| `type` | The typed text is readable back (`verified=yes`), or the window text changed (`verified=changed`), or neither (`verified=no`). |
| `keys` | The window closed, a new window appeared, the title changed, or the text changed. Otherwise `delivered ... effect=none`. |
| `click` | A child of the target was under the point, or the cursor moved to the point. |
| `close` | The handle stopped existing. |
| `move` | The new rectangle matches the request within 2–4 px. |
| `state` | The window reports the requested min/max/normal state. |
| `uia-set` | The field reads back the value. |
| `wait` | A matching window exists before the deadline. |

This is the core design rule: **no verb reports success without evidence.** The
project treats a false success as a bug, because an agent that believes a false
success will build the rest of its plan on nothing.

---

## MCP server

`mcp/hands-mcp.js` speaks MCP over stdio (newline-delimited JSON-RPC 2.0). It
has no dependencies.

- Input and screenshot tools run small PowerShell scripts with an embedded C#
  helper (`SetCursorPos`, `mouse_event`, `keybd_event`, `EnumWindows`, clipboard,
  capture).
- The eyes tools (`see`, `find_text`, `inspect_window`) call `win.ps1` so the MCP
  path and the CLI path see the same OCR and UI Automation results.

OpenCode exposes MCP tools through a Code Mode sandbox (`await
tools.hands.see({})` inside an `execute` step). Larger models write that
JavaScript reliably; 4B/8B models do not, so the recommended path for small local
models is the CLI through `bash`. See [models.md](models.md).

---

## Elevated windows

Windows enforces User Interface Privilege Isolation (UIPI): a
medium-integrity process cannot send input to a high-integrity window. The
injected input is dropped, and `SendInput` still returns success — which is
exactly the kind of lie this project refuses to tell, so `type` verifies the
result and prints `verified=no`.

Reading is only partly restricted:

| Path | Blocked by UIPI? |
| --- | --- |
| `look` — `CopyFromScreen` on the desktop | No. Pixels are pixels. |
| `lookwin` — `PrintWindow` of that window | Yes. `WM_PRINT` is a cross-process message. |
| `uia-text`, `uia` — UI Automation reads | No. UIA has its own brokered channel. |
| `type`, `keys`, `click` — `SendInput`/posted messages | Yes. |

So a model can always *see* an admin window and describe it, but the hands need
the helper.

`elevate setup` creates one scheduled task, `Vidact-Elevated`:

- **Principal**: the current user, `LogonType Interactive`, `RunLevel Highest`.
  Interactive is deliberate: a task in session 0 has no desktop, so it could not
  send input to real windows.
- **Trigger**: one far-future `Once` trigger that is never used. The task is
  started on demand with `schtasks /Run`.
- **Action**: `powershell -File elevated-run.ps1`, hidden window.
- **Contract**: it reads `%LOCALAPPDATA%\Vidact\job.json`, accepts one whitelisted
  verb, runs it as a child `win.ps1`, and writes
  `result-<id>.json`. It refuses its own verb, `--batch`, and anything not in the
  toolkit.
- **Audit**: every call is appended to `elevated.log` before the result is
  returned.

`win.ps1 elevate` writes the job, starts the task, and polls for the matching
result file (never a shared "last result", so two calls cannot cross). If no
result arrives within the timeout, it fails instead of hanging.

### A bug this caught

The first version trusted `Start-Process -PassThru`'s `ExitCode`. In Windows
PowerShell 5.1 that property comes back empty for a redirected child, so every
failure was reported as `code=0` and the last line of stdout was mis-filed as an
error. The child now writes its own exit code to a file, and the parent reads
that. The test that caught it was simple: run a verb with a selector that cannot
match and assert `code=1`.

---

## Bugs this design fixes

1. **Scan-code-only key injection.** Ctrl+S reported success and did nothing in
   Chromium/Electron windows. Fixed by sending the virtual key with the scan
   code.
2. **Missing shift state.** Capitals and symbols typed as their base keys. Fixed
   with `VkKeyScan`.
3. **DPI-unaware capture.** Scaled displays produced shrunken screenshots and
   drifting clicks. Fixed with `SetProcessDPIAware()`.
4. **Stale `PrintWindow` frames.** WinUI/Electron windows returned old frames to
   OCR. Fixed by capturing live pixels when the window is in front.
5. **GDI+ file locks.** A decoded bitmap kept the PNG open, so the next capture to
   the same path failed with "A generic error occurred in GDI+". Fixed by
   disposing the bitmap and using unique temp names.
6. **False success.** `keys` returned `True` whenever `SendInput` returned. Now it
   reports focus and before/after evidence, or an honest failure.
7. **Phrase matching across line wraps.** `findtext "lazy dogs"` failed when OCR
   split the phrase. Fixed with the compact reading-order stream.
