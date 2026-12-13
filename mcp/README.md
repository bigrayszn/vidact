# Vidact MCP server

`hands-mcp.js` is a dependency-free MCP stdio server. It gives an agent screen
reading and input control over the same Windows session.

## Run

```powershell
node C:\path\to\vidact\mcp\hands-mcp.js
```

Transport: stdio, newline-delimited JSON-RPC 2.0. No arguments, no environment
required.

It finds the toolkit at `../win/win.ps1` relative to itself. Override with:

```powershell
$env:VIDACT_PS1 = "C:\path\to\win.ps1"
```

## Tools (37)

### Eyes

| Tool | Input | Returns |
| --- | --- | --- |
| `see` | `{ target?: string }` | Every visible line with `[x,y]` screen coordinates. Omit target for the whole desktop, or pass a window title/handle. |
| `find_text` | `{ text, click?: boolean, target?: string }` | `found='...' at=x,y click=ok` or `click=failed`. |
| `inspect_window` | `{ title }` | UI Automation controls with names and ids. |
| `screenshot` | `{ region?: "full" or "x,y,w,h", scale?: 0.1-1 }` | A real PNG image plus its path. |
| `screen_size` | `{}` | `{ width, height, virtual }`. |

### Windows

| Tool | Input |
| --- | --- |
| `list_windows` | `{}` |
| `focus_window` | `{ title }` |
| `window_action` | `{ title, action: minimize\|maximize\|restore\|close }` |
| `launch` | `{ target, args?, wait? }` |
| `wait` | `{ title, seconds? }` |
| `processes` | `{ name? }` |
| `kill_process` | `{ name or pid }` |

### Input

| Tool | Input |
| --- | --- |
| `move_mouse` | `{ x, y }` |
| `click` | `{ x, y, button?, clicks? }` |
| `double_click` | `{ x, y }` |
| `drag` | `{ x1, y1, x2, y2 }` |
| `scroll` | `{ amount }` |
| `type` | `{ text }` (clipboard paste, preserves case and symbols) |
| `press_key` | `{ key }` |
| `hotkey` | `{ keys: ["ctrl","s"] }` |
| `send_keys_to` | `{ title, keys }` |
| `clipboard_get` | `{}` |
| `clipboard_set` | `{ text, holdMs? }` (saves the old clipboard first) |
| `clipboard_restore` | `{ path? }` (puts back the last saved clipboard) |

### Verb-step jobs (`jobs.ps1`, deterministic)

An exact JSON program of `win.ps1` verb steps — no model involved. Background
mode runs hidden; its input steps use `--bg` and never take focus. Results are
per-step verified evidence. (Distinct from the model-driven `agent_*` tools.)

| Tool | Input |
| --- | --- |
| `job_run` | `{ tasks, mode?: "foreground"\|"background", wait?: boolean, timeoutSec? }` — `tasks` is a job object (`{name?, mode?, steps:[...]}`) or a steps array. Background without `wait` returns `{started, job}` immediately. |
| `job_status` | `{ job? }` — one job's status, or a recent-jobs list when omitted. |
| `job_log` | `{ job, tail? }` — progress and per-step evidence lines. |
| `job_wait` | `{ job, timeoutSec? }` — blocks until done, returns the result JSON. |
| `job_stop` | `{ job }` — kills the job's worker process tree. |

## Register

### OpenCode

`~/.config/opencode/opencode.json`:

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

OpenCode calls these tools from its Code Mode sandbox:

```js
const t = await tools.hands.see({ target: "Notepad" });
return t;
```

```js
await tools.hands.find_text({ text: "Save", click: true });
```

### Claude Desktop / other clients

```json
{
  "mcpServers": {
    "vidact": {
      "command": "node",
      "args": ["C:\\path\\to\\vidact\\mcp\\hands-mcp.js"]
    }
  }
}
```

## Notes

- `see` and `find_text` can take a few seconds on a large screen; they call
  PowerShell and Windows OCR.
- `type` uses the clipboard, so it preserves capitals and symbols inside any app.
- Coordinates are physical screen pixels. The server calls
  `SetProcessDPIAware()` in its PowerShell helper.
