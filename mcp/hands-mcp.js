#!/usr/bin/env node
/*
 * hands-mcp: a local MCP server that gives an agent hands on this Windows PC.
 * Mouse, keyboard, windows, clipboard, screenshots, app control.
 * No dependencies. Speaks MCP over stdio (newline-delimited JSON-RPC 2.0).
 */

const { spawn } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");

// The PC toolkit holds the proven OCR and UI Automation code. The eyes tools
// below call it so local models (win.ps1 via bash) and routed/cloud models
// (these MCP tools via Code Mode) literally see the same pixels.
// Override with VIDACT_PS1 if you installed it somewhere else.
const WINPS1 = process.env.VIDACT_PS1 || path.resolve(__dirname, "..", "win", "win.ps1");

// ---------------------------------------------------------------- powershell
const CSharp = String.raw`
using System;
using System.Text;
using System.Runtime.InteropServices;
public class H {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, int d, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);
  [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int n);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint f, UIntPtr e);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  public struct POINT { public int X; public int Y; }
  public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
}
`;

const prelude = `
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$OutputEncoding = [Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
try { Add-Type -AssemblyName Microsoft.VisualBasic } catch {}
Add-Type -TypeDefinition @'
${CSharp}
'@
[H]::SetProcessDPIAware() | Out-Null
function WinList {
  $out = New-Object System.Collections.ArrayList
  $cb = [H+EnumProc]{
    param($h, $l)
    if ([H]::IsWindowVisible($h)) {
      $len = [H]::GetWindowTextLength($h)
      if ($len -gt 0) {
        $sb = New-Object System.Text.StringBuilder ($len + 2)
        [void][H]::GetWindowText($h, $sb, $sb.Capacity)
        $r = New-Object H+RECT
        [void][H]::GetWindowRect($h, [ref]$r)
        $pid2 = 0
        [void][H]::GetWindowThreadProcessId($h, [ref]$pid2)
        [void]$out.Add([pscustomobject]@{
          hwnd = [int64]$h; pid = $pid2; title = $sb.ToString()
          x = $r.Left; y = $r.Top; w = ($r.Right - $r.Left); h = ($r.Bottom - $r.Top)
        })
      }
    }
    return $true
  }
  [void][H]::EnumWindows($cb, [IntPtr]::Zero)
  return $out
}
function FindWin($needle) {
  $all = WinList
  $hit = $all | Where-Object { $_.title -like "*$needle*" } | Sort-Object { $_.w * $_.h } -Descending | Select-Object -First 1
  return $hit
}
function Vk($name) {
  $n = $name.ToLower()
  $map = @{ ctrl=0x11; control=0x11; alt=0x12; shift=0x10; win=0x5B; windows=0x5B; enter=0x0D; return=0x0D;
    tab=0x09; esc=0x1B; escape=0x1B; space=0x20; backspace=0x08; delete=0x2E; del=0x2E; insert=0x2D;
    home=0x24; end=0x23; pageup=0x21; pagedown=0x22; up=0x26; down=0x28; left=0x25; right=0x27;
    printscreen=0x2C; capslock=0x14; apps=0x5D }
  if ($map.ContainsKey($n)) { return [byte]$map[$n] }
  if ($n.Length -eq 1) { return [byte][char]([char]::ToUpper($n[0])) }
  if ($n -match '^f([1-9]|1[0-2])$') { return [byte](0x6F + [int]$Matches[1]) }
  throw "unknown key: $name"
}
function Json($o) { $o | ConvertTo-Json -Compress -Depth 6 }
`;

// One persistent PowerShell process serves every ps() call: the prelude (and
// its compiled C# helpers) loads once instead of paying process startup plus
// a C# compile on every tool call. Calls are serialized through a queue
// (the stdio dispatcher is concurrent), framed by a sentinel line, and the
// session is killed and respawned after a timeout so one hung call cannot
// wedge the server.
let psChild = null, psBuf = "", psErr = "", psQueue = Promise.resolve(), psWaiter = null;

function psSpawn() {
  const child = spawn("powershell.exe",
    ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", "-"],
    { windowsHide: true });
  psChild = child;
  psBuf = ""; psErr = "";
  child.stdout.setEncoding("utf8");
  child.stderr.setEncoding("utf8");
  child.stdout.on("data", d => { if (psChild === child) psBuf += d; });
  child.stderr.on("data", d => { if (psChild === child) psErr += d; });
  const failWaiter = (val) => { if (psWaiter) { const w = psWaiter; psWaiter = null; w(val); } };
  child.stdin.on("error", e => {
    if (psChild !== child) return;
    psKill();
    failWaiter({ ok: false, error: String(e && e.message || e) });
  });
  child.on("error", e => {
    if (psChild !== child) return;
    psChild = null;
    failWaiter({ ok: false, error: String(e && e.message || e) });
  });
  child.on("close", () => {
    if (psChild !== child) return;
    psChild = null;
    failWaiter({ ok: false, error: (psErr || "powershell session exited").slice(-1500) });
  });
  child.stdin.write(prelude + "\n");
  return child;
}

function psKill() {
  try { if (psChild) psChild.kill(); } catch {}
  psChild = null;
}

function ps(script, timeoutMs = 30000) {
  const task = () => psOnce(script, timeoutMs);
  const p = psQueue.then(task, task);
  psQueue = p.then(() => {}, () => {});
  return p;
}

function psOnce(script, timeoutMs) {
  return new Promise((resolve) => {
    let child;
    try { child = psChild || psSpawn(); }
    catch (e) { return resolve({ ok: false, error: String(e && e.message || e) }); }
    const startLen = psBuf.length;
    let done = false;
    const finish = (val) => {
      if (done) return;
      done = true; clearTimeout(timer);
      if (psWaiter === finish) psWaiter = null;
      if (psBuf.length > 200000) psBuf = psBuf.slice(-200000);
      resolve(val);
    };
    psWaiter = finish;
    const timer = setTimeout(() => {
      psKill();
      finish({ ok: false, error: "timeout after " + timeoutMs + "ms (powershell session restarted)" });
    }, timeoutMs);
    const check = () => {
      const idx = psBuf.indexOf("__VIDACT_END__", startLen);
      if (idx >= 0) {
        const text = psBuf.slice(startLen, idx).trim();
        const lines = text.split(/\r?\n/).filter(Boolean);
        const errLine = lines.find(l => l.startsWith("__VIDACT_ERR__"));
        if (errLine) {
          return finish({ ok: false, error: errLine.slice("__VIDACT_ERR__".length).trim() || "powershell error" });
        }
        const jsonLine = lines.pop() || "";
        let parsed = null;
        try { parsed = JSON.parse(jsonLine); } catch {}
        if (parsed) finish({ ok: true, value: parsed });
        else finish({ ok: true, value: { output: text.slice(-4000) } });
      } else if (!done) {
        setTimeout(check, 25);
      }
    };
    try {
      // PowerShell's stdin mode (-Command -) executes line by line and cannot
      // run multi-line blocks, early `return` ends the host, and a throw
      // would be swallowed. So each call is sent as ONE line carrying the
      // script as a base64 scriptblock: multi-line code, `return`, and
      // try/catch all behave normally, throws become __VIDACT_ERR__, and the
      // sentinel always follows.
      const payload = Buffer.from(script, "utf8").toString("base64");
      child.stdin.write("try { & ([scriptblock]::Create([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" + payload + "')))) } catch { Write-Output ('__VIDACT_ERR__' + ($_.Exception.Message -replace '[\\r\\n]+', ' ')) }\nWrite-Output '__VIDACT_END__'\n");
    } catch (e) {
      psKill();
      return finish({ ok: false, error: String(e && e.message || e) });
    }
    check();
  });
}

const txt = (s) => ({ type: "text", text: s });
const fail = (s) => ({ content: [txt(String(s))], isError: true });

// The agent runner drives the same toolkit in a schema-locked loop and can work
// in a hidden background worker, so a model can hand off a whole task and keep
// talking. Path is resolved next to this file; override with VIDACT_AGENT.
const AGENTPS1 = process.env.VIDACT_AGENT || path.resolve(__dirname, "..", "win", "agent.ps1");
// jobs.ps1 is the deterministic counterpart: an exact JSON program of verb
// steps (no model), foreground or hidden-background, with subagents.
const JOBSPS1 = process.env.VIDACT_JOBS || path.resolve(__dirname, "..", "win", "jobs.ps1");

function agent(args, timeoutMs = 900000, file = AGENTPS1) {
  return new Promise((resolve) => {
    let out = "", err = "", done = false;
    let child;
    try {
      child = spawn("powershell.exe",
        ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", file, ...args],
        { windowsHide: true });
    } catch (e) {
      return resolve({ ok: false, text: "", err: String(e && e.message || e) });
    }
    const timer = setTimeout(() => {
      if (done) return;
      try { child.kill(); } catch {}
      resolve({ ok: false, text: out.trim(), err: "timeout after " + timeoutMs + "ms" });
    }, timeoutMs);
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    child.stdout.on("data", (d) => { out += d; });
    child.stderr.on("data", (d) => { err += d; });
    child.on("error", (e) => {
      if (done) return; done = true; clearTimeout(timer);
      resolve({ ok: false, text: out.trim(), err: String(e && e.message || e) });
    });
    child.on("close", (code) => {
      if (done) return; done = true; clearTimeout(timer);
      resolve({ ok: code === 0, text: out.trim(), err: err.trim() });
    });
  });
}

function agentText(r) {
  const body = [r.text, r.err].filter(Boolean).join("\n").trim();
  return r.ok ? { content: [txt(body || "ok")] } : fail(body || "agent failed");
}

// jobs.ps1 writes each job under %TEMP%\vidact-jobs\<jobid>\result.json.
function readJobResult(job) {
  try {
    const p = path.join(os.tmpdir(), "vidact-jobs", job, "result.json");
    return JSON.parse(fs.readFileSync(p, "utf8").replace(/^﻿/, ""));
  } catch { return null; }
}

function parseJobId(text) {
  const m = String(text || "").match(/job=([A-Za-z0-9-]+)/);
  return m ? m[1] : null;
}

// ---------------------------------------------------------------------- tools
const tools = {
  screen_size: {
    description: "Get the screen resolution and virtual desktop bounds. Call this before clicking coordinates.",
    inputSchema: { type: "object", properties: {} },
    async run() {
      const r = await ps(`
$s = [System.Windows.Forms.SystemInformation]::VirtualScreen
Json @{ width=[H]::GetSystemMetrics(0); height=[H]::GetSystemMetrics(1); virtual = @{ x=$s.X; y=$s.Y; w=$s.Width; h=$s.Height } }
`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  screenshot: {
    description: "Capture the screen to a PNG file and return it as an image. Use it to see what is on screen before clicking anything.",
    inputSchema: {
      type: "object",
      properties: {
        region: { type: "string", description: "'full' (default) or 'x,y,w,h'" },
        scale: { type: "number", description: "Downscale factor 0.1-1.0, default 1" }
      }
    },
    async run(a) {
      const region = String(a.region || "full").replace(/[^\dx,\- ]/g, "");
      const scale = Math.min(1, Math.max(0.1, Number(a.scale) || 1));
      const outPath = path.join(process.env.TEMP || "C:\\Windows\\Temp", "hands-shot-" + Date.now() + ".png").replace(/\\/g, "\\\\");
      const r = await ps(`
$b = [System.Windows.Forms.SystemInformation]::VirtualScreen
$x=$b.X; $y=$b.Y; $w=$b.Width; $h=$b.Height
$reg = '${region}'
if ($reg -ne 'full') { $p = $reg -split ','; if ($p.Count -eq 4) { $x=[int]$p[0]; $y=[int]$p[1]; $w=[int]$p[2]; $h=[int]$p[3] } }
$sc = ${scale}
$bmp = New-Object System.Drawing.Bitmap ([int]($w*$sc)), ([int]($h*$sc))
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.InterpolationMode = 'HighQualityBicubic'
$g.CopyFromScreen($x, $y, 0, 0, (New-Object System.Drawing.Size ([int]($w*$sc)), ([int]($h*$sc))))
$bmp.Save('${outPath}', [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $bmp.Dispose()
Json @{ path='${outPath}'.Replace('\\\\','\\'); width=[int]($w*$sc); height=[int]($h*$sc) }
`, 30000);
      if (!r.ok) return fail(r.error);
      try {
        const fs = require("fs");
        const data = fs.readFileSync(r.value.path).toString("base64");
        return {
          content: [
            txt(`Screenshot saved to ${r.value.path} (${r.value.width}x${r.value.height}).`),
            { type: "image", data, mimeType: "image/png" }
          ]
        };
      } catch (e) {
        return { content: [txt("Screenshot saved to " + r.value.path)] };
      }
    }
  },

  see: {
    description: "Look at the screen and read all visible text with clickable screen coordinates. Omit target for the whole desktop, or give a window title/hwnd to read just that window. Use this before clicking anything.",
    inputSchema: {
      type: "object",
      properties: {
        target: { type: "string", description: "Optional window title or 0xHWND. Omit or 'screen' for the whole desktop." }
      }
    },
    async run(a) {
      const t = String(a.target || "").replace(/["']/g, "").trim();
      const arg = (t === "" || t.toLowerCase() === "screen") ? "'--screen'" : "'" + t.replace(/'/g, "''") + "'";
      const r = await ps(`
try { $out = & '${WINPS1}' see ${arg} 2>&1; $err = $null } catch { $out = @(); $err = $_.Exception.Message }
Json @{ output = ($out -join [char]10); error = $err }
`, 60000);
      if (!r.ok) return fail(r.error);
      if (r.value.error) return fail(r.value.error);
      return { content: [txt(r.value.output || "")] };
    }
  },

  find_text: {
    description: "Find text on the screen (or inside one window) and return its exact screen x,y. With click=true it clicks it. This is how you press a button or menu by its label.",
    inputSchema: {
      type: "object",
      properties: {
        text: { type: "string", description: "The words to find, e.g. 'Save as' or 'File'." },
        click: { type: "boolean", description: "Click the match after finding it." },
        target: { type: "string", description: "Window title or 0xHWND. Omit for the whole screen." }
      },
      required: ["text"]
    },
    async run(a) {
      const needle = String(a.text || "").replace(/'/g, "''");
      const t = String(a.target || "").replace(/["']/g, "").trim();
      const sel = t === "" ? "'--screen'" : "'" + t.replace(/'/g, "''") + "'";
      const clickArg = a.click ? " '--click'" : "";
      const r = await ps(`
$sel = ${sel}
$needle = '${needle}'
try { $out = & '${WINPS1}' findtext $sel $needle${clickArg} 2>&1; $err = $null } catch { $out = @(); $err = $_.Exception.Message }
Json @{ output = ($out -join [char]10); error = $err }
`, 60000);
      if (!r.ok) return fail(r.error);
      if (r.value.error) return fail(r.value.error);
      return { content: [txt(r.value.output || "")] };
    }
  },

  inspect_window: {
    description: "List the named controls (buttons, fields, menus) inside a window using Windows UI Automation. Faster and exact compared with OCR; use it to find what to click.",
    inputSchema: {
      type: "object",
      properties: {
        title: { type: "string", description: "Part of the window title or 0xHWND." }
      },
      required: ["title"]
    },
    async run(a) {
      const t = String(a.title || "").replace(/'/g, "''");
      const r = await ps(`
try { $out = & '${WINPS1}' uia '${t}' 2>&1; $err = $null } catch { $out = @(); $err = $_.Exception.Message }
Json @{ output = ($out -join [char]10); error = $err }
`, 60000);
      if (!r.ok) return fail(r.error);
      if (r.value.error) return fail(r.value.error);
      return { content: [txt(r.value.output || "")] };
    }
  },

  list_windows: {
    description: "List visible windows: title, process id and position. Use it to find a window before focusing it.",
    inputSchema: { type: "object", properties: {} },
    async run() {
      const r = await ps(`WinList | Select-Object -First 200 | ForEach-Object { $_ } | ConvertTo-Json -Compress -Depth 4`);
      if (!r.ok) return fail(r.error);
      const v = r.value;
      return { content: [txt(typeof v === "string" ? v : JSON.stringify(v))] };
    }
  },

  focus_window: {
    description: "Bring a window to the foreground by (part of) its title. Returns the window it matched.",
    inputSchema: {
      type: "object",
      properties: { title: { type: "string", description: "Part of the window title, case-insensitive" } },
      required: ["title"]
    },
    async run(a) {
      const t = String(a.title || "").replace(/'/g, "''");
      const r = await ps(`
$w = FindWin '${t}'
if (-not $w) { Json @{ found=$false; error='no window matching ${t.replace(/'/g, "")}' } } else {
  [void][H]::ShowWindow([IntPtr]$w.hwnd, 9)
  try { [Microsoft.VisualBasic.Interaction]::AppActivate($w.pid) } catch {}
  [void][H]::SetForegroundWindow([IntPtr]$w.hwnd)
  Start-Sleep -Milliseconds 250
  Json @{ found=$true; title=$w.title; hwnd=$w.hwnd; pid=$w.pid }
}
`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  window_action: {
    description: "Minimize, maximize, restore or close the window matching a title.",
    inputSchema: {
      type: "object",
      properties: {
        title: { type: "string" },
        action: { type: "string", enum: ["minimize", "maximize", "restore", "close"] }
      },
      required: ["title", "action"]
    },
    async run(a) {
      const t = String(a.title || "").replace(/'/g, "''");
      const map = { minimize: 6, maximize: 3, restore: 9, close: 0 };
      const code = map[String(a.action || "restore")] ?? 9;
      const r = await ps(`
$w = FindWin '${t}'
if (-not $w) { Json @{ found=$false } } else {
  if (${code} -eq 0) { [void][H]::ShowWindow([IntPtr]$w.hwnd, 0) } else { [void][H]::ShowWindow([IntPtr]$w.hwnd, ${code}) }
  Json @{ found=$true; title=$w.title; action='${a.action}' }
}
`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  move_mouse: {
    description: "Move the mouse pointer to absolute screen coordinates.",
    inputSchema: {
      type: "object",
      properties: { x: { type: "number" }, y: { type: "number" } },
      required: ["x", "y"]
    },
    async run(a) {
      const r = await ps(`[void][H]::SetCursorPos(${Math.round(a.x)}, ${Math.round(a.y)})
$p = New-Object H+POINT; [void][H]::GetCursorPos([ref]$p); Json @{ x=$p.X; y=$p.Y }`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  click: {
    description: "Click at screen coordinates. button: left (default), right or middle. clicks: number of clicks.",
    inputSchema: {
      type: "object",
      properties: {
        x: { type: "number" },
        y: { type: "number" },
        button: { type: "string", enum: ["left", "right", "middle"] },
        clicks: { type: "number" }
      },
      required: ["x", "y"]
    },
    async run(a) {
      const b = String(a.button || "left");
      const down = b === "right" ? 0x0008 : b === "middle" ? 0x0020 : 0x0002;
      const up = b === "right" ? 0x0010 : b === "middle" ? 0x0040 : 0x0004;
      const n = Math.max(1, Math.min(3, Number(a.clicks) || 1));
      const r = await ps(`
[void][H]::SetCursorPos(${Math.round(a.x)}, ${Math.round(a.y)})
Start-Sleep -Milliseconds 60
for ($i=0; $i -lt ${n}; $i++) {
  [H]::mouse_event(${down},0,0,0,[UIntPtr]::Zero)
  Start-Sleep -Milliseconds 40
  [H]::mouse_event(${up},0,0,0,[UIntPtr]::Zero)
  Start-Sleep -Milliseconds 90
}
Json @{ clicked=$true; x=${Math.round(a.x)}; y=${Math.round(a.y)}; button='${b}'; clicks=${n} }
`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  double_click: {
    description: "Double-click at screen coordinates.",
    inputSchema: { type: "object", properties: { x: { type: "number" }, y: { type: "number" } }, required: ["x", "y"] },
    async run(a) {
      const r = await ps(`
[void][H]::SetCursorPos(${Math.round(a.x)}, ${Math.round(a.y)})
Start-Sleep -Milliseconds 60
for ($i=0; $i -lt 2; $i++) {
  [H]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero); Start-Sleep -Milliseconds 30
  [H]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero); Start-Sleep -Milliseconds 60
}
Json @{ double_clicked=$true; x=${Math.round(a.x)}; y=${Math.round(a.y)} }`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  drag: {
    description: "Drag from one screen point to another with the left button held.",
    inputSchema: {
      type: "object",
      properties: { x1: { type: "number" }, y1: { type: "number" }, x2: { type: "number" }, y2: { type: "number" } },
      required: ["x1", "y1", "x2", "y2"]
    },
    async run(a) {
      const r = await ps(`
[void][H]::SetCursorPos(${Math.round(a.x1)}, ${Math.round(a.y1)})
Start-Sleep -Milliseconds 80
[H]::mouse_event(0x0002,0,0,0,[UIntPtr]::Zero)
$steps = 25
for ($i=1; $i -le $steps; $i++) {
  $nx = [int](${Math.round(a.x1)} + (${Math.round(a.x2)} - ${Math.round(a.x1)}) * $i / $steps)
  $ny = [int](${Math.round(a.y1)} + (${Math.round(a.y2)} - ${Math.round(a.y1)}) * $i / $steps)
  [void][H]::SetCursorPos($nx, $ny)
  Start-Sleep -Milliseconds 15
}
[H]::mouse_event(0x0004,0,0,0,[UIntPtr]::Zero)
Json @{ dragged=$true }`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  scroll: {
    description: "Scroll the mouse wheel at the current pointer. Positive is up, negative is down. One notch is 120.",
    inputSchema: { type: "object", properties: { amount: { type: "number" } }, required: ["amount"] },
    async run(a) {
      const d = Math.round(Number(a.amount) || 120);
      const r = await ps(`[H]::mouse_event(0x0800,0,0,${d},[UIntPtr]::Zero); Json @{ scrolled=${d} }`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  type: {
    description: "Type text into whatever window is focused. Works with any characters, including unicode. If title (or hwnd, or a 0xHWND title) is given, that window is focused first and the paste only happens after verifying it is the foreground window; otherwise the call fails without typing.",
    inputSchema: {
      type: "object",
      properties: {
        text: { type: "string" },
        title: { type: "string", description: "Optional window title (part of) or 0xHWND to focus and verify before typing." },
        hwnd: { type: "number", description: "Optional window handle to focus and verify before typing." }
      },
      required: ["text"]
    },
    async run(a) {
      const b64 = Buffer.from(String(a.text ?? ""), "utf8").toString("base64");
      const t = String(a.title || "").replace(/'/g, "''").trim();
      const hwndN = Math.round(Number(a.hwnd) || 0);
      const target = hwndN > 0 ? "'0x" + hwndN.toString(16) + "'" : (t ? "'" + t + "'" : "$null");
      const r = await ps(`
$target = ${target}
$focus = $null
if ($null -ne $target) {
  if ($target -match '^0[xX][0-9a-fA-F]+$') {
    $h = [IntPtr]([Convert]::ToInt64($target, 16))
    $len = [H]::GetWindowTextLength($h)
    if ($len -le 0) { Json @{ found=$false; typed=0; error=\"no window for handle $target\" }; return }
    $sb = New-Object System.Text.StringBuilder ($len + 2); [void][H]::GetWindowText($h, $sb, $sb.Capacity)
    $pid2 = 0; [void][H]::GetWindowThreadProcessId($h, [ref]$pid2)
    $focus = [pscustomobject]@{ hwnd=[int64]$h; pid=$pid2; title=$sb.ToString() }
  } else {
    $focus = FindWin $target
    if (-not $focus) { Json @{ found=$false; typed=0; error=\"no window matching $target\" }; return }
  }
  [void][H]::ShowWindow([IntPtr]$focus.hwnd, 9)
  try { [Microsoft.VisualBasic.Interaction]::AppActivate($focus.pid) } catch {}
  [void][H]::SetForegroundWindow([IntPtr]$focus.hwnd)
  $ok = $false
  for ($i=0; $i -lt 6; $i++) {
    Start-Sleep -Milliseconds 150
    if ([H]::GetForegroundWindow() -eq [IntPtr]$focus.hwnd) { $ok = $true; break }
    [void][H]::SetForegroundWindow([IntPtr]$focus.hwnd)
  }
  if (-not $ok) { Json @{ found=$false; typed=0; focused_title=$focus.title; error='foreground verification failed; not typing' }; return }
}
$text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${b64}'))
$old = Get-Clipboard -Raw -ErrorAction SilentlyContinue
Set-Clipboard -Value $text -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 120
[System.Windows.Forms.SendKeys]::SendWait('^v')
Start-Sleep -Milliseconds 250
if ($null -ne $old -and $old.Length -lt 100000) { Set-Clipboard -Value $old -ErrorAction SilentlyContinue }
if ($focus) { Json @{ typed=$text.Length; chars=$text.Length; found=$true; title=$focus.title; hwnd=$focus.hwnd; verified=$true } }
else { Json @{ typed=$text.Length; chars=$text.Length } }
`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  press_key: {
    description: "Press a single key: enter, tab, esc, space, backspace, delete, up/down/left/right, home, end, pageup, pagedown, f1-f12, or a single letter.",
    inputSchema: { type: "object", properties: { key: { type: "string" } }, required: ["key"] },
    async run(a) {
      const k = String(a.key || "").replace(/'/g, "");
      const r = await ps(`
$vk = Vk '${k}'
[H]::keybd_event($vk,0,0,[UIntPtr]::Zero)
Start-Sleep -Milliseconds 60
[H]::keybd_event($vk,0,2,[UIntPtr]::Zero)
Json @{ pressed='${k}' }`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  hotkey: {
    description: "Press a key combination, e.g. keys=['ctrl','s'] or ['alt','tab'] or ['win','d'].",
    inputSchema: {
      type: "object",
      properties: { keys: { type: "array", items: { type: "string" } } },
      required: ["keys"]
    },
    async run(a) {
      const keys = (a.keys || []).map(k => String(k).replace(/'/g, ""));
      if (!keys.length) return fail("keys is empty");
      const vks = keys.map(k => `Vk '${k}'`).join(", ");
      const r = await ps(`
$keys = @(${vks})
foreach ($k in $keys) { [H]::keybd_event($k,0,0,[UIntPtr]::Zero); Start-Sleep -Milliseconds 30 }
[array]::Reverse($keys)
foreach ($k in $keys) { [H]::keybd_event($k,0,2,[UIntPtr]::Zero); Start-Sleep -Milliseconds 30 }
Json @{ hotkey='${keys.join("+")}' }`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  clipboard_get: {
    description: "Read the current clipboard text.",
    inputSchema: { type: "object", properties: {} },
    async run() {
      const r = await ps(`$t = Get-Clipboard -Raw -ErrorAction SilentlyContinue; Json @{ text=[string]$t }`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  clipboard_set: {
    description: "Put text on the clipboard. The old text is saved first and can be put back with clipboard_restore.",
    inputSchema: {
      type: "object",
      properties: {
        text: { type: "string" },
        holdMs: { type: "number", description: "Put the old text back after this many milliseconds (for a paste). Default 0: keep the new text." }
      },
      required: ["text"]
    },
    async run(a) {
      const b64 = Buffer.from(String(a.text ?? ""), "utf8").toString("base64");
      const hold = Math.max(0, Number(a.holdMs || 0));
      const r = await ps(`
$text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${b64}'))
$dir = Join-Path (Join-Path $env:TEMP 'Vidact') 'clipboard'
if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
$old = Get-Clipboard -Raw -ErrorAction SilentlyContinue
if ($null -eq $old) { $old = '' }
$file = Join-Path $dir ('clip-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.txt')
[IO.File]::WriteAllText($file, [string]$old, [Text.Encoding]::UTF8)
Set-Content -LiteralPath (Join-Path $dir 'last.txt') -Value $file -Encoding UTF8
Set-Clipboard -Value $text
if (${hold} -gt 0) { Start-Sleep -Milliseconds ${hold}; Set-Clipboard -Value $old }
Json @{ ok=$true; length=$text.Length; backup=$file; restored=(${hold} -gt 0) }`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  clipboard_restore: {
    description: "Put back the clipboard text that the last clipboard_set replaced. Optional path picks an older backup.",
    inputSchema: { type: "object", properties: { path: { type: "string" } } },
    async run(a) {
      const b64 = Buffer.from(String(a.path || ""), "utf8").toString("base64");
      const r = await ps(`
$dir = Join-Path (Join-Path $env:TEMP 'Vidact') 'clipboard'
$want = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${b64}'))
if (-not $want) { $last = Join-Path $dir 'last.txt'; if (Test-Path $last) { $want = (Get-Content -LiteralPath $last -Raw).Trim() } }
if (-not $want -or -not (Test-Path $want)) { Json @{ ok=$false; error='no backup' }; return }
$old = [IO.File]::ReadAllText($want)
Set-Clipboard -Value $old
Json @{ ok=$true; length=$old.Length; from=$want }`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  launch: {
    description: "Start a program or open a file/URL. Examples: notepad, calc, explorer, 'ms-settings:', https://..., or a full path.",
    inputSchema: {
      type: "object",
      properties: {
        target: { type: "string" },
        args: { type: "string" },
        wait: { type: "boolean", description: "Wait for it to exit (default false)" }
      },
      required: ["target"]
    },
    async run(a) {
      const t = String(a.target || "");
      const arg = String(a.args || "");
      const tq = t.replace(/'/g, "''");
      const aq = arg.replace(/'/g, "''");
      const wait = a.wait === true ? " -Wait" : "";
      const r = await ps(`
$p = if ('${aq}'.Length -gt 0) { Start-Process -FilePath '${tq}' -ArgumentList '${aq}' -PassThru${wait} } else { Start-Process '${tq}' -PassThru${wait} }
Json @{ started=$true; pid=$p.Id; name=$p.ProcessName }
`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  processes: {
    description: "List running processes, optionally filtered by name.",
    inputSchema: { type: "object", properties: { filter: { type: "string" } } },
    async run(a) {
      const f = String(a.filter || "").replace(/'/g, "");
      const r = await ps(`
$list = Get-Process -ErrorAction SilentlyContinue | Where-Object { '${f}' -eq '' -or $_.ProcessName -like '*${f}*' } |
  Sort-Object ProcessName | Select-Object -First 200 Id, ProcessName, @{n='memMB';e={[math]::Round($_.WorkingSet64/1MB,1)}}, MainWindowTitle
$list | ConvertTo-Json -Compress -Depth 3`);
      if (!r.ok) return fail(r.error);
      return { content: [txt(typeof r.value === "string" ? r.value : JSON.stringify(r.value))] };
    }
  },

  kill_process: {
    description: "End a process by name (without .exe) or pid. Safety: confirm=true is required, critical system processes (csrss, wininit, winlogon, services, lsass, smss, System, Registry, Idle) are always refused, and ending this MCP server or its PowerShell session by pid is refused.",
    inputSchema: {
      type: "object",
      properties: {
        name: { type: "string" },
        pid: { type: "number" },
        confirm: { type: "boolean", description: "Must be true to actually kill. Without it the call fails and nothing is killed." }
      }
    },
    async run(a) {
      if (a.confirm !== true) return fail("kill_process requires confirm=true; nothing was killed. Re-call with confirm:true only if you really mean to end this process.");
      const name = String(a.name || "").replace(/'/g, "").replace(/\.exe$/i, "").trim();
      const pid = Math.round(Number(a.pid) || 0);
      if (!name && !(pid > 0)) return fail("kill_process needs a name or a pid; nothing was killed.");
      const critical = ["csrss", "wininit", "winlogon", "services", "lsass", "smss", "system", "registry", "idle", "memory compression", "secure system"];
      if (name && critical.includes(name.toLowerCase())) return fail("refused: '" + name + "' is a critical system process; nothing was killed.");
      const psPid = psChild && psChild.pid ? psChild.pid : 0;
      if (pid > 0 && (pid === process.pid || (psPid && pid === psPid))) return fail("refused: pid " + pid + " is this MCP server or its PowerShell session; nothing was killed.");
      const critList = critical.map(c => "'" + c + "'").join(",");
      const r = await ps(`
$critical = @(${critList})
$ownPid = ${process.pid}
$psPid = ${psPid}
if (${pid} -gt 0) {
  $p = Get-Process -Id ${pid} -ErrorAction SilentlyContinue
  if (-not $p) { Json @{ killed=${pid}; found=$false; error='no such process' }; return }
  if ($p.ProcessName.ToLower() -in $critical) { Json @{ killed=${pid}; refused=$true; error=\"critical system process: $($p.ProcessName)\" }; return }
  if (${pid} -eq $ownPid -or (${psPid} -gt 0 -and ${pid} -eq $psPid)) { Json @{ killed=${pid}; refused=$true; error='own pid' }; return }
  Stop-Process -Id ${pid} -Force
  Json @{ killed=${pid}; name=$p.ProcessName }
} else {
  $t = @(Get-Process -Name '${name}' -ErrorAction SilentlyContinue)
  if ($t.Count -eq 0) { Json @{ killed='${name}'; count=0 } ; return }
  if ($t[0].ProcessName.ToLower() -in $critical) { Json @{ killed='${name}'; refused=$true; error=\"critical system process: $($t[0].ProcessName)\" }; return }
  if ($t | Where-Object { $_.Id -eq $ownPid -or ($psPid -gt 0 -and $_.Id -eq $psPid) }) { Json @{ killed='${name}'; refused=$true; count=$t.Count; error='target includes own pid' }; return }
  Stop-Process -Name '${name}' -Force -ErrorAction SilentlyContinue
  Json @{ killed='${name}'; count=$t.Count }
}`);
      if (!r.ok) return fail(r.error);
      if (r.value && r.value.refused) return fail("refused: " + (r.value.error || "critical/own process") + "; nothing was killed.");
      return { content: [txt(JSON.stringify(r.value))] };
    }
  },

  wait: {
    description: "Pause for N milliseconds while an app loads or animates.",
    inputSchema: { type: "object", properties: { ms: { type: "number" } }, required: ["ms"] },
    async run(a) {
      const ms = Math.max(0, Math.min(600000, Number(a.ms) || 500));
      await new Promise(res => setTimeout(res, ms));
      return { content: [txt(`Waited ${ms} ms.`)] };
    }
  },

  send_keys_to: {    description: "Focus a window by title, then type text into it. Combines focus, wait and typing.",
    inputSchema: {
      type: "object",
      properties: { title: { type: "string" }, text: { type: "string" } },
      required: ["title", "text"]
    },
    async run(a) {
      const t = String(a.title || "").replace(/'/g, "''");
      const b64 = Buffer.from(String(a.text ?? ""), "utf8").toString("base64");
      const r = await ps(`
$w = FindWin '${t}'
if (-not $w) { Json @{ found=$false } } else {
  [void][H]::ShowWindow([IntPtr]$w.hwnd, 9)
  try { [Microsoft.VisualBasic.Interaction]::AppActivate($w.pid) } catch {}
  [void][H]::SetForegroundWindow([IntPtr]$w.hwnd)
  Start-Sleep -Milliseconds 300
  $verified = $false
  for ($i=0; $i -lt 5; $i++) {
    if ([H]::GetForegroundWindow() -eq [IntPtr]$w.hwnd) { $verified = $true; break }
    [void][H]::SetForegroundWindow([IntPtr]$w.hwnd); Start-Sleep -Milliseconds 200
  }
  if (-not $verified) { Json @{ found=$false; typed=0; verified=$false; error='foreground verification failed; not typing' }; return }
  $text = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${b64}'))
  $old = Get-Clipboard -Raw -ErrorAction SilentlyContinue
  Set-Clipboard -Value $text -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 120
  [System.Windows.Forms.SendKeys]::SendWait('^v')
  Start-Sleep -Milliseconds 250
  if ($null -ne $old -and $old.Length -lt 100000) { Set-Clipboard -Value $old -ErrorAction SilentlyContinue }
  Json @{ found=$true; title=$w.title; typed=$text.Length; verified=$verified }
}`);
      return r.ok ? { content: [txt(JSON.stringify(r.value))] } : fail(r.error);
    }
  },

  // ---------------------------------------------------------------- agent mode
  // One call, whole task: look -> act -> verify until it is done or it runs out
  // of steps. background=true detaches into a hidden worker (no focus stealing)
  // and returns a job id immediately; poll it with agent_status / agent_logs.
  agent_task: {
    description:
      "Give Vidact a whole desktop task to finish on its own (open an app, fill a form, read a window, save a file). " +
      "Set background=true to run it in a hidden worker that never steals focus and returns a job id right away.",
    inputSchema: {
      type: "object",
      properties: {
        task: { type: "string", description: "Plain-language task, e.g. 'open Notepad, type hello, save as hello.txt in Documents'" },
        background: { type: "boolean", description: "true = detached worker, returns immediately with a job id" },
        model: { type: "string", description: "Local model name (default: the configured one)" },
        engine: { type: "string", enum: ["auto", "ollama", "kilo"], description: "Which local engine to drive (default auto)" },
        max_steps: { type: "number", description: "Decision cap (default 12)" }
      },
      required: ["task"]
    },
    async run(a) {
      const args = ["run", String(a.task || "")];
      if (a.background) args.push("--bg");
      if (a.model) args.push("--model", String(a.model));
      if (a.engine) args.push("--engine", String(a.engine));
      if (a.max_steps) args.push("--max-steps", String(a.max_steps));
      const r = await agent(args, a.background ? 120000 : 1200000);
      return agentText(r);
    }
  },

  agent_subagents: {
    description:
      "Split work across subagents: one independent job per task, so several tasks run at once. " +
      "parallel=true starts them together; background=true detaches all of them.",
    inputSchema: {
      type: "object",
      properties: {
        tasks: { type: "array", items: { type: "string" }, description: "One task per subagent" },
        parallel: { type: "boolean" },
        background: { type: "boolean" },
        model: { type: "string" },
        engine: { type: "string", enum: ["auto", "ollama", "kilo"] }
      },
      required: ["tasks"]
    },
    async run(a) {
      const list = Array.isArray(a.tasks) ? a.tasks.map(String) : [String(a.tasks || "")];
      const args = ["sub", ...list];
      if (a.parallel) args.push("--parallel");
      if (a.background) args.push("--bg");
      if (a.model) args.push("--model", String(a.model));
      if (a.engine) args.push("--engine", String(a.engine));
      const r = await agent(args, a.background ? 120000 : 1200000);
      return agentText(r);
    }
  },

  agent_jobs: {
    description: "List agent jobs with status, step count and task, newest first.",
    inputSchema: { type: "object", properties: {} },
    async run() {
      return agentText(await agent(["list"], 60000));
    }
  },

  agent_status: {
    description: "Status and result of one agent job by id.",
    inputSchema: { type: "object", properties: { id: { type: "string" } }, required: ["id"] },
    async run(a) {
      return agentText(await agent(["status", String(a.id)], 60000));
    }
  },

  agent_logs: {
    description: "Tail an agent job's decision log (each step, its action and what the screen returned).",
    inputSchema: {
      type: "object",
      properties: { id: { type: "string" }, tail: { type: "number" } },
      required: ["id"]
    },
    async run(a) {
      const args = ["logs", String(a.id)];
      if (a.tail) args.push("--tail", String(a.tail));
      return agentText(await agent(args, 60000));
    }
  },

  agent_wait: {
    description: "Wait for a background job to finish and return its result.",
    inputSchema: {
      type: "object",
      properties: { id: { type: "string" }, timeout: { type: "number", description: "seconds, default 300" } },
      required: ["id"]
    },
    async run(a) {
      const args = ["wait", String(a.id)];
      if (a.timeout) args.push("--timeout", String(a.timeout));
      return agentText(await agent(args, ((a.timeout || 300) + 30) * 1000));
    }
  },

  agent_stop: {
    description: "Stop a running agent job by id.",
    inputSchema: { type: "object", properties: { id: { type: "string" } }, required: ["id"] },
    async run(a) {
      return agentText(await agent(["stop", String(a.id)], 60000));
    }
  },

  agent_models: {
    description: "List the local models Vidact can drive, from Ollama and Kilo's local model server, with loaded state.",
    inputSchema: { type: "object", properties: {} },
    async run() {
      return agentText(await agent(["models"], 120000));
    }
  },

  // ---------------------------------------------------------- verb-step jobs
  // jobs.ps1 (deterministic, no model): run an exact JSON program of win.ps1
  // verb steps. Background mode runs hidden; its input steps use --bg and
  // never take focus. Results are per-step verified evidence.
  job_run: {
    description: "Run a deterministic verb-step job (win/jobs.ps1): an exact JSON program of win.ps1 verbs, no model involved. tasks: {name?, mode?, steps:[{verb,args,mode?,expect?} | {run:'see Notepad'} | {do:'wait',seconds} | {agent:{steps}} | {agents:[...],parallel:true}]} or a bare steps array. mode 'foreground' blocks and uses focus/cursor verbs; 'background' (default) returns a job id immediately, runs hidden, and its steps post input with --bg without stealing focus. With wait:true in background mode, block until done and return the verified result.",
    inputSchema: {
      type: "object",
      properties: {
        tasks: { type: "object", description: "Job object with a steps array, or a JSON string of one." },
        mode: { type: "string", enum: ["foreground", "background"], description: "Default background." },
        wait: { type: "boolean", description: "Background only: wait for completion and return the result." },
        timeoutSec: { type: "number", description: "Wait timeout in seconds (default 600)." }
      },
      required: ["tasks"]
    },
    async run(a) {
      let tasks = a.tasks;
      if (typeof tasks === "string") { try { tasks = JSON.parse(tasks); } catch { return fail("tasks string is not valid JSON"); } }
      if (Array.isArray(tasks)) tasks = { steps: tasks };
      if (!tasks || typeof tasks !== "object" || !Array.isArray(tasks.steps)) return fail("tasks must be an object with a steps array (or an array of steps)");
      const mode = a.mode === "foreground" ? "foreground" : "background";
      const file = path.join(os.tmpdir(), "vidact-job-" + Date.now() + "-" + Math.random().toString(16).slice(2, 8) + ".json");
      try { fs.writeFileSync(file, JSON.stringify(tasks), "utf8"); }
      catch (e) { return fail("cannot write tasks file: " + e.message); }
      if (mode === "foreground") {
        const r = await agent(["-Tasks", file, "-Mode", "foreground"], 900000, JOBSPS1);
        const job = parseJobId(r.text);
        const result = job ? readJobResult(job) : null;
        if (result) return { content: [txt(JSON.stringify(result))] };
        return agentText(r);
      }
      const started = await agent(["-Tasks", file, "-Mode", "background"], 60000, JOBSPS1);
      const job = parseJobId(started.text);
      if (!job) return agentText(started);
      if (a.wait) {
        const timeoutSec = Math.max(5, Math.min(1800, Number(a.timeoutSec) || 600));
        const w = await agent(["-Wait", job, "-TimeoutSec", String(timeoutSec)], (timeoutSec + 60) * 1000, JOBSPS1);
        const result = readJobResult(job);
        if (result) return { content: [txt(JSON.stringify(result))] };
        return agentText(w);
      }
      return { content: [txt(JSON.stringify({ started: true, job, mode: "background", hint: "Poll with job_wait/job_status, read output with job_log, stop with job_stop." }))] };
    }
  },

  job_status: {
    description: "Show one verb-step job's status (jobs.ps1), or list recent jobs when job is omitted.",
    inputSchema: { type: "object", properties: { job: { type: "string" } } },
    async run(a) {
      const job = String(a.job || "");
      if (job && !/^[A-Za-z0-9-]+$/.test(job)) return fail("bad job id");
      return agentText(await agent(job ? ["-Status", job] : ["-ListJobs"], 60000, JOBSPS1));
    }
  },

  job_log: {
    description: "Read the log lines of a verb-step job (progress plus per-step evidence).",
    inputSchema: { type: "object", properties: { job: { type: "string" }, tail: { type: "number" } }, required: ["job"] },
    async run(a) {
      const job = String(a.job || "");
      if (!/^[A-Za-z0-9-]+$/.test(job)) return fail("bad job id");
      const tail = Math.max(1, Math.min(500, Number(a.tail) || 50));
      return agentText(await agent(["-Log", job, "-Tail", String(tail)], 60000, JOBSPS1));
    }
  },

  job_wait: {
    description: "Wait for a verb-step job to finish and return its result JSON (per-step ok/evidence).",
    inputSchema: { type: "object", properties: { job: { type: "string" }, timeoutSec: { type: "number" } }, required: ["job"] },
    async run(a) {
      const job = String(a.job || "");
      if (!/^[A-Za-z0-9-]+$/.test(job)) return fail("bad job id");
      const timeoutSec = Math.max(5, Math.min(1800, Number(a.timeoutSec) || 600));
      const w = await agent(["-Wait", job, "-TimeoutSec", String(timeoutSec)], (timeoutSec + 60) * 1000, JOBSPS1);
      const result = readJobResult(job);
      if (result) return { content: [txt(JSON.stringify(result))] };
      return agentText(w);
    }
  },

  job_stop: {
    description: "Stop a running verb-step job (kills its worker process tree).",
    inputSchema: { type: "object", properties: { job: { type: "string" } }, required: ["job"] },
    async run(a) {
      const job = String(a.job || "");
      if (!/^[A-Za-z0-9-]+$/.test(job)) return fail("bad job id");
      return agentText(await agent(["-Stop", job], 60000, JOBSPS1));
    }
  }
};

// ------------------------------------------------------------------ MCP glue
function send(msg) { process.stdout.write(JSON.stringify(msg) + "\n"); }
function reply(id, result) { send({ jsonrpc: "2.0", id, result }); }
function replyErr(id, code, message) { send({ jsonrpc: "2.0", id, error: { code, message } }); }

async function handle(msg) {
  const { id, method, params } = msg;
  if (method === "initialize") {
    return reply(id, {
      protocolVersion: (params && params.protocolVersion) || "2024-11-05",
      capabilities: { tools: {} },
      serverInfo: { name: "vidact", version: "1.5.0" }
    });
  }
  if (method === "notifications/initialized" || method === "initialized") return;
  if (method === "ping") return reply(id, {});
  if (method === "tools/list") {
    return reply(id, {
      tools: Object.entries(tools).map(([name, t]) => ({
        name, description: t.description, inputSchema: t.inputSchema
      }))
    });
  }
  if (method === "tools/call") {
    const name = params && params.name;
    const args = (params && params.arguments) || {};
    const t = tools[name];
    if (!t) return replyErr(id, -32602, "unknown tool: " + name);
    try {
      const res = await t.run(args);
      return reply(id, res);
    } catch (e) {
      return reply(id, { content: [txt("error: " + (e && e.message || e))], isError: true });
    }
  }
  if (id !== undefined) return replyErr(id, -32601, "method not found: " + method);
}

let buf = "";
let pending = 0;
let ended = false;
function maybeExit() { if (ended && pending === 0) process.exit(0); }

process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buf += chunk;
  let i;
  while ((i = buf.indexOf("\n")) >= 0) {
    const line = buf.slice(0, i).trim();
    buf = buf.slice(i + 1);
    if (!line) continue;
    let msg;
    try { msg = JSON.parse(line); } catch { continue; }
    pending++;
    handle(msg)
      .catch(e => {
        if (msg && msg.id !== undefined) reply(msg.id, { content: [txt("error: " + (e && e.message || e))], isError: true });
      })
      .finally(() => { pending--; maybeExit(); });
  }
});
process.stdin.on("end", () => { ended = true; maybeExit(); });
process.on("uncaughtException", (e) => { /* keep serving */ });
