#!/usr/bin/env powershell
<#
  Vidact agent runner  -  agents, subagents, background jobs, job control.

  One local model loop drives the proven win.ps1 verbs, with a schema-locked
  tool choice so a small model cannot hallucinate verbs, plus screen truth
  (see / ocr) every turn.  Foreground streams here; background detaches
  into a hidden worker and never steals focus.

  Usage
    agent.ps1 run  "<task>" [--bg|--fg] [--model M] [--max-steps N] [--name X]
    agent.ps1 sub  "<task1>" "<task2>" ... [--bg|--fg] [--parallel]
    agent.ps1 list
    agent.ps1 status <id>
    agent.ps1 logs   <id> [--tail N]
    agent.ps1 wait   <id> [--timeout S]
    agent.ps1 stop   <id>
    agent.ps1 models
    agent.ps1 check [--model M] [--task T] [--max-steps N]

  Jobs live in %LOCALAPPDATA%\Vidact\jobs\<id>\  (meta.json, log.txt, result.json)
  Override the toolkit with VIDACT_PS1, the model with VIDACT_MODEL.
#>

$ErrorActionPreference = 'Stop'
Set-StrictMode -Off
$script:WinPs1 = if ($env:VIDACT_PS1) { $env:VIDACT_PS1 } else { Join-Path $PSScriptRoot 'win.ps1' }
$script:JobsRoot = Join-Path $env:LOCALAPPDATA 'Vidact\jobs'
$script:DefaultModel = if ($env:VIDACT_MODEL) { $env:VIDACT_MODEL } else { 'huihui_ai/qwen3-abliterated:8b' }$script:Ollama = if ($env:OLLAMA_HOST) { $env:OLLAMA_HOST.TrimEnd('/') } else { 'http://127.0.0.1:11434' }
$script:DefaultEngine = if ($env:VIDACT_ENGINE) { $env:VIDACT_ENGINE } else { 'auto' }
$script:KiloRuntime = Join-Path $env:APPDATA 'Kilo Desktop\plugins\kilo.local-inference\runtime'

function Say([string]$m) { Write-Host $m }
function Fail([string]$m) { throw $m }

# ------------------------------------------------------------------ jobs
function New-JobId { (Get-Date -Format 'yyyyMMddHHmmss') + ([guid]::NewGuid().ToString('N').Substring(0,6)) }
function JobDir([string]$id) { Join-Path $script:JobsRoot $id }

function New-Job([string]$task, [string]$mode, [string]$parent, [string]$name) {
  $id = New-JobId
  $dir = JobDir $id
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $meta = [ordered]@{
    id = $id; task = $task; mode = $mode; parent = $parent; name = $name
    status = 'queued'; pid = 0; created = (Get-Date).ToString('o')
    started = $null; finished = $null; steps = 0; result = $null; error = $null
  }
  $meta | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $dir 'meta.json') -Encoding UTF8
  return $meta
}

function Read-Meta([string]$id) {
  $p = Join-Path (JobDir $id) 'meta.json'
  if (-not (Test-Path $p)) { Fail "No such job: $id" }
  Get-Content $p -Raw | ConvertFrom-Json
}
function Write-Meta($meta) {
  $meta | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path (JobDir $meta.id) 'meta.json') -Encoding UTF8
}
function Log([string]$id, [string]$line) {
  Add-Content -Path (Join-Path (JobDir $id) 'log.txt') -Value $line -Encoding UTF8
}

# ------------------------------------------------------------------ win.ps1
# One win.ps1 session per agent: every verb runs in one PowerShell process,
# and the window one verb picked is reused by the next with '@'.
$script:Session = $null

function Start-Session {
  if ($script:Session) { return }
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = 'powershell.exe'
  $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" --session' -f $script:WinPs1
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $script:Session = [System.Diagnostics.Process]::Start($psi)
  # Skip the banner and any start-up text, but never wait forever.
  $deadline = (Get-Date).AddSeconds(30)
  while ($true) {
    $left = [int]($deadline - (Get-Date)).TotalMilliseconds
    if ($left -le 0) { Stop-Session; throw 'win.ps1 session did not start' }
    $t = $script:Session.StandardOutput.ReadLineAsync()
    if (-not $t.Wait($left)) { Stop-Session; throw 'win.ps1 session did not start' }
    $l = $t.Result
    if ($null -eq $l -or $l -eq '__READY__') { break }
  }
}

function Stop-Session {
  if (-not $script:Session) { return }
  try { $script:Session.StandardInput.WriteLine('quit'); $script:Session.StandardInput.Flush() } catch { }
  try { [void]$script:Session.WaitForExit(2000) } catch { }
  try { if (-not $script:Session.HasExited) { $script:Session.Kill() } } catch { }
  $script:Session = $null
}

function Invoke-Win([string[]]$VerbArgs, [int]$TimeoutMs = 60000) {
  Start-Session
  $line = ($VerbArgs | ForEach-Object { if ([string]$_ -match '[\s"]') { '"' + [string]$_ + '"' } else { [string]$_ } }) -join ' '
  # A command is one line. Use keys for Enter.
  $line = $line -replace "`r?`n", ' '
  $script:Session.StandardInput.WriteLine($line)
  $script:Session.StandardInput.Flush()
  $out = New-Object System.Collections.Generic.List[string]
  $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
  while ($true) {
    $left = [int]($deadline - (Get-Date)).TotalMilliseconds
    if ($left -le 0) {
      # UI Automation can block forever on a window that stopped pumping
      # messages. Kill that session and report the verb as failed; a job must
      # never hang on one window.
      Stop-Session
      return @{ ok = $false; out = ''; err = "timed out after $([int]($TimeoutMs / 1000))s" }
    }
    $t = $script:Session.StandardOutput.ReadLineAsync()
    if (-not $t.Wait($left)) {
      Stop-Session
      return @{ ok = $false; out = ''; err = "timed out after $([int]($TimeoutMs / 1000))s" }
    }
    $l = $t.Result
    if ($null -eq $l) { break }
    if ($l -eq '__END__') { break }
    $out.Add($l)
  }
  if ($out.Count -gt 0 -and $out[0].StartsWith('__ERR ')) {
    return @{ ok = $false; out = ''; err = $out[0].Substring(6) }
  }
  return @{ ok = $true; out = ($out -join "`n").Trim(); err = '' }
}

# ------------------------------------------------------------------ model
function Invoke-SeeWindow([string]$title, [string]$hwnd = '') {
  # A named window must stay named. Never let a missing/blank title degrade
  # into a whole-screen read: that fills the context with the covering app and
  # makes a small model repeat the same "window" action forever.
  # Once a handle is known, use it: several windows can share a title (every
  # Notepad is "Untitled - Notepad"), and a title lookup can land on another one.
  $sel = if ($hwnd) { "hwnd:$hwnd" } else { $title }
  if ([string]::IsNullOrWhiteSpace($sel)) {
    return @{ ok = $false; out = ''; err = 'window action requires a non-empty title' }
  }
  $r = Invoke-Win @('see', $sel, '--behind') 30000
  # A process can expose many windows with the same title (Windows Terminal
  # does: one per tab). The guard refuses to guess, so take the first match and
  # let the readback prove which one it is.
  if (-not $hwnd -and -not $r.ok -and $r.err -match 'matched \d+ windows') {
    $r = Invoke-Win @('see', $sel, '--behind', '--first') 30000
  }
  $words = 0
  if ($r.ok -and $r.out -match 'words=(\d+)') { $words = [int]$Matches[1] }
  if ($r.ok -and $words -gt 0) { return $r }
  # PrintWindow can be stale/blank for some WinUI/Electron windows. Auto uses
  # live pixels for a foreground window and PrintWindow for a covered one.
  $auto = Invoke-Win @('see', $sel) 30000
  if (-not $hwnd -and -not $auto.ok -and $auto.err -match 'matched \d+ windows') {
    $auto = Invoke-Win @('see', $sel, '--first') 30000
  }
  $autoWords = 0
  if ($auto.ok -and $auto.out -match 'words=(\d+)') { $autoWords = [int]$Matches[1] }
  if ($auto.ok -and $autoWords -gt 0) { return $auto }
  if ($r.ok) { return $r }
  return $auto
}

function Get-ActiveTitle {
  # The screen text alone does not say which window is in front; a small model
  # then guesses or reads the wrong window. Ask Win32 directly, once per turn.
  $r = Invoke-Win @('active') 15000
  if (-not $r.ok -or -not $r.out) { return '' }
  $line = ($r.out -split "`r?`n")[0].Trim()
  if ($line -match '\| ([^|]+)$') { return $Matches[1].Trim() }
  return $line
}

function Get-WindowSnapshot {
  # hwnd -> title for everything visible right now, so a launch can name the
  # window that did not exist a moment ago.
  $map = @{}
  $r = Invoke-Win @('list') 20000
  if (-not $r.ok) { return $map }
  foreach ($line in ($r.out -split "`r?`n")) {
    if ($line -match '^(0x[0-9A-Fa-f]+) \|.*\| ([^|]+)$') { $map[$Matches[1]] = $Matches[2].Trim() }
  }
  return $map
}

function Get-NewWindow($before, [int]$TimeoutMs = 10000) {
  # Start-Process can return a launcher that is not the process owning the
  # window (Notepad's app alias does this), so diff the window list instead of
  # trusting the pid.
  $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
  while ((Get-Date) -lt $deadline) {
    $now = Get-WindowSnapshot
    foreach ($h in $now.Keys) {
      if (-not $before.ContainsKey($h)) {
        $t = $now[$h]
        if ($t -and $t -notmatch '^(Program Manager|Default IME|MSCTFIME UI)$') {
          return @{ hwnd = $h; title = $t }
        }
      }
    }
    Start-Sleep -Milliseconds 300
  }
  return $null
}

function Get-LaunchedWindow([int]$procId, [int]$TimeoutMs = 8000) {
  # After launch, bind the new process's own window. Otherwise "Untitled -
  # Notepad" can resolve to a window that was already open and the type lands
  # in the wrong one.
  $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
  while ((Get-Date) -lt $deadline) {
    $l = Invoke-Win @('list', "pid:$procId") 15000
    if ($l.ok) {
      foreach ($line in ($l.out -split "`r?`n")) {
        if ($line -match '^(0x[0-9A-Fa-f]+) \|.*\| ([^|]+)$') {
          $t = $Matches[2].Trim()
          if ($t -and $t -notmatch '^(Program Manager|Default IME|MSCTFIME UI)$') {
            return @{ hwnd = $Matches[1]; title = $t }
          }
        }
      }
    }
    Start-Sleep -Milliseconds 300
  }
  return $null
}

function Get-ScreenContext([string]$title, [string]$hwnd = '', [int]$MaxLines = 60) {
  $r = if ($hwnd -or $title) { Invoke-SeeWindow $title $hwnd } else { Invoke-Win @('see', '--screen') 30000 }
  if (-not $r.ok) { return "SCREEN: (unavailable: $($r.err))" }
  $lines = @($r.out -split "`r?`n")
  if ($lines.Count -gt $MaxLines) { $lines = $lines[0..($MaxLines - 1)] }
  return ($lines -join "`n")
}

function Get-KiloEndpoint {
  # Kilo's local model server is an OpenAI-compatible llama.cpp router. Its port
  # changes on every launch and its key lives beside models.ini, so both are
  # discovered, never hard-coded.
  $keyFile = Join-Path $script:KiloRuntime 'api-key'
  if (-not (Test-Path $keyFile)) { return $null }
  $proc = Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -match 'kilo-desktop' -and $_.CommandLine -match '--models-preset' } |
    Sort-Object CreationDate -Descending | Select-Object -First 1
  if (-not $proc) { return $null }
  $m = [regex]::Match($proc.CommandLine, '--port (\d+)')
  if (-not $m.Success) { return $null }
  return @{
    base = "http://127.0.0.1:$($m.Groups[1].Value)"
    key  = (Get-Content $keyFile -Raw).Trim()
    hdr  = @{ Authorization = 'Bearer ' + (Get-Content $keyFile -Raw).Trim() }
  }
}

function Connect-KiloModel($ep, [string]$model) {
  # --no-models-autoload means an unloaded model answers 400, so load it first
  # and wait for the router to report it resident.
  $list = Invoke-RestMethod "$($ep.base)/v1/models" -Headers $ep.hdr -TimeoutSec 15
  $m = @($list.data | Where-Object { $_.id -eq $model })[0]
  if (-not $m) {
    throw ("Kilo has no model '{0}'. Known: {1}" -f $model, (($list.data | ForEach-Object { $_.id }) -join ', '))
  }
  if ($m.status.value -eq 'loaded') { return }
  # Another subagent may be loading the same model at this instant. Kilo runs one
  # model at a time (--models-max 1) and answers "model limit reached"; that is
  # not a failure, it means "wait until the other load finishes".
  $loadErr = $null
  try {
    $body = @{ model = $model } | ConvertTo-Json
    Invoke-RestMethod -Method Post "$($ep.base)/models/load" -Headers $ep.hdr -ContentType 'application/json' -Body $body -TimeoutSec 300 | Out-Null
  } catch { $loadErr = $_.Exception.Message }
  for ($i = 0; $i -lt 120; $i++) {
    Start-Sleep -Seconds 2
    try {
      $s = @((Invoke-RestMethod "$($ep.base)/v1/models" -Headers $ep.hdr -TimeoutSec 10).data |
        Where-Object { $_.id -eq $model })[0]
      if ($s -and $s.status.value -eq 'loaded') { return }
    } catch { }
  }
  if ($loadErr) { throw ("Kilo model '{0}' did not load: {1}" -f $model, $loadErr) }
  throw "Kilo model '$model' did not finish loading"
}

function Resolve-Engine([string]$engine, [string]$model) {
  if ($engine -and $engine -ne 'auto') { return $engine }
  # Ollama tags carry a tag or a namespace (name:tag, ns/name); Kilo ids do not.
  if ($model -match ':' -or $model -match '/') { return 'ollama' }
  if (Get-KiloEndpoint) { return 'kilo' }
  return 'ollama'
}

function Get-DefaultModel {
  # No per-task setup: if the user named nothing, use the fastest model already
  # reachable. Kilo's own server is preferred because its preset keeps the whole
  # model on the GPU; a 4B is picked before an 8B so it stays fast.
  if ($env:VIDACT_MODEL) { return $env:VIDACT_MODEL }
  $ep = Get-KiloEndpoint
  if ($ep) {
    try {
      $list = @((Invoke-RestMethod "$($ep.base)/v1/models" -Headers $ep.hdr -TimeoutSec 5).data)
      if ($list.Count) {
        $pick = @($list | Where-Object { $_.id -match '4b' })[0]
        if (-not $pick) { $pick = @($list | Where-Object { $_.status.value -eq 'loaded' })[0] }
        if (-not $pick) { $pick = $list[0] }
        if ($pick) { return [string]$pick.id }
      }
    } catch { }
  }
  return $script:DefaultModel
}

function Repair-Text([string]$s) {
  # OCR occasionally yields an unpaired surrogate or a control byte. A lone
  # surrogate cannot be encoded as UTF-8, and llama.cpp rejects the whole request
  # ("ill-formed UTF-8 byte"), so strip them before the JSON is built.
  if (-not $s) { return '' }
  $sb = New-Object System.Text.StringBuilder
  for ($i = 0; $i -lt $s.Length; $i++) {
    $c = $s[$i]
    if ([char]::IsHighSurrogate($c)) {
      if ($i + 1 -lt $s.Length -and [char]::IsLowSurrogate($s[$i + 1])) {
        [void]$sb.Append($c).Append($s[$i + 1]); $i++
      }
      continue
    }
    if ([char]::IsLowSurrogate($c)) { continue }
    if ([char]::IsControl($c) -and $c -ne "`n" -and $c -ne "`r" -and $c -ne "`t") { continue }
    [void]$sb.Append($c)
  }
  return $sb.ToString()
}

function Invoke-Chat([string]$engine, [string]$model, [string]$system, [string]$user) {
  $system = Repair-Text $system
  $user = Repair-Text $user
  $schema = @{
    type = 'object'
    properties = @{
      thought = @{ type = 'string' }
      answer = @{ type = 'string' }
      done = @{ type = 'boolean' }
action = @{ type = 'string'; enum = @('see','window','find','click','type','keys','wait','uia','uia-text','launch','close','file','none') }
text = @{ type = 'string' }
word = @{ type = 'string' }
key = @{ type = 'string' }
title = @{ type = 'string' }
ms = @{ type = 'integer' }
path = @{ type = 'string' }
path2 = @{ type = 'string' }
file_action = @{ type = 'string'; enum = @('list','search','read','write','copy','move','delete') }
content = @{ type = 'string' }
pattern = @{ type = 'string' }
    }
    required = @('thought','done','action','answer')
  }
  if ($engine -eq 'kilo') {
    $ep = Get-KiloEndpoint
    if (-not $ep) { throw 'Kilo is not running a local model server (no llama-server with --models-preset).' }
    Connect-KiloModel $ep $model
    $body = @{
      model = $model
      messages = @(
        @{ role = 'system'; content = $system },
        @{ role = 'user'; content = $user }
      )
      stream = $false
      temperature = 0
      max_tokens = 512
      response_format = @{
        type = 'json_schema'
        json_schema = @{ name = 'vidact_action'; strict = $true; schema = $schema }
      }
    } | ConvertTo-Json -Depth 20
    # Send bytes: PowerShell 5.1 otherwise encodes a JSON string body as ASCII
    # and mangles every non-ASCII glyph the OCR saw.
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    $resp = $null
    for ($try = 0; $try -lt 3; $try++) {
      try {
        $resp = Invoke-RestMethod -Method Post -Uri "$($ep.base)/v1/chat/completions" -Headers $ep.hdr -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 300
        break
      } catch {
        $msg = $_.Exception.Message
        if ($try -lt 2 -and $msg -match 'model limit|loading|try again') {
          Start-Sleep -Seconds 5
          Connect-KiloModel $ep $model
          continue
        }
        throw
      }
    }
    return [string]$resp.choices[0].message.content
  }
  $body = @{
    model = $model
    messages = @(
      @{ role = 'system'; content = $system },
      @{ role = 'user'; content = $user }
    )
    stream = $false
    think = $false
    format = $schema
    options = @{ temperature = 0; num_ctx = 8192; num_predict = 512 }
    keep_alive = -1
  } | ConvertTo-Json -Depth 12
  $bytes = [Text.Encoding]::UTF8.GetBytes($body)
  $resp = Invoke-RestMethod -Method Post -Uri "$script:Ollama/api/chat" -ContentType 'application/json; charset=utf-8' -Body $bytes -TimeoutSec 180
  return [string]$resp.message.content
}

# Read the JSON object out of a reply. Models add prose or cut the tail, so take
# the outer {...} and parse that. A reply with no object gives $null.
function ConvertFrom-ModelText([string]$txt) {
  if (-not $txt) { return $null }
  $clean = ($txt -replace '^```(json)?', '' -replace '```\s*$', '').Trim()
  $a = $clean.IndexOf('{')
  if ($a -lt 0) { return $null }
  # Try the last brace first, then walk back while the JSON will not parse.
  $b = $clean.LastIndexOf('}')
  while ($b -gt $a) {
    try { return ($clean.Substring($a, $b - $a + 1) | ConvertFrom-Json) } catch { }
    $b = $clean.LastIndexOf('}', $b - 1)
  }
  return $null
}

function Set-ModelField($obj, [string]$name, $value) {
  if ($obj.PSObject.Properties[$name]) { $obj.$name = $value }
  else { $obj | Add-Member -NotePropertyName $name -NotePropertyValue $value -Force }
}

# A reply that carries a thought or an answer but omits `action` is a finish
# with the action left blank, not broken JSON. Default it (and `done`) here so
# the loop's none/done handling sees one consistent shape.
function Complete-ModelTurn($d) {
  if (-not $d.PSObject.Properties['action']) { Set-ModelField $d 'action' 'none' }
  if (-not $d.PSObject.Properties['done']) { Set-ModelField $d 'done' $false }
  return $d
}

# One model turn. A reply that does not parse gets one short retry, then a hard
# failure. It never becomes a result: broken JSON must not look like success.
function Invoke-Model([string]$engine, [string]$model, [string]$system, [string]$user) {
  $txt = Invoke-Chat $engine $model $system $user
  $d = ConvertFrom-ModelText $txt
  if ($d -and ($d.PSObject.Properties['action'] -or $d.PSObject.Properties['thought'] -or $d.PSObject.Properties['answer'])) { return (Complete-ModelTurn $d) }
  $nudge = $user + "`n`nAnswer at once. Compact JSON only. thought: at most 15 words. Populate the field your action needs (title/word/text/key); never leave it empty. If you are finished, use action=none, done=true and put the one result sentence in answer."
  $txt2 = Invoke-Chat $engine $model $system $nudge
  $d = ConvertFrom-ModelText $txt2
  if ($d -and ($d.PSObject.Properties['action'] -or $d.PSObject.Properties['thought'] -or $d.PSObject.Properties['answer'])) { return (Complete-ModelTurn $d) }
  $shown = if ($txt2) { $txt2 } else { $txt }
  if ($shown.Length -gt 160) { $shown = $shown.Substring(0, 160) + '...' }
  throw "model returned no usable JSON: $shown"
}

function Get-SystemPrompt {
  @"
You are Vidact, an agent with real eyes and hands on a Windows PC.
Each turn you see the screen as OCR lines, each prefixed [x,y] = screen pixel of the first word.
The context starts with ACTIVE WINDOW: the title of the window in front right now.
If a task asks which window is active/in front, answer from that line; do not read a window to find out.
Call exactly one action per turn, then look again. Prefer text actions; never guess pixels.

Actions (action field):
  see             - read the working window if one is set, otherwise the whole screen (no args)
  window          - read one window and make it the working window; title MUST be the exact title fragment, never empty
  find            - find where a phrase is; word MUST be the phrase (returns coordinates). Does not click.
  click           - click a phrase with the real mouse; word MUST be the phrase
  type            - type text into the working window; text MUST be the exact text
  keys            - press a key combo in the working window; key MUST be e.g. ctrl+s or enter
  wait            - pause; ms
  uia             - press a control by name in the working window; word MUST be the control name
  uia-text        - read the control text of the working window
  launch          - start an app or open a path/URL; text MUST be the program/path/URL. Its new window becomes the working window; do not open it twice.
  close           - close the working window
  file            - file system action; file_action MUST be list/search/read/write/copy/move/delete, path MUST be the full path
  none            - nothing useful to do this turn

IMPORTANT: For ANY task involving files (read, write, copy, move, delete, search, list),
use the 'file' action. Do NOT try to open a text editor or use type/keys for file tasks.
File tasks are done with one 'file' action, then finish.

Turn shapes (copy the shape, fill the field; an empty field means the turn is rejected):
  read a titled window : {"thought":"<why>","answer":"","done":false,"action":"window","title":"<exact title>"}
  read screen/working  : {"thought":"<why>","answer":"","done":false,"action":"see"}
  type into window     : {"thought":"<why>","answer":"","done":false,"action":"type","text":"<exact text>"}
  press keys           : {"thought":"<why>","answer":"","done":false,"action":"keys","key":"<e.g. ctrl+s>"}
  find/click by phrase : {"thought":"<why>","answer":"","done":false,"action":"click","word":"<exact phrase>"}
  finish               : {"thought":"<why>","answer":"<one verified sentence>","done":true,"action":"none"}

File actions (no window needed):
  list files       : {"thought":"<why>","answer":"","done":false,"action":"file","file_action":"list","path":"C:\\folder"}
  read file        : {"thought":"<why>","answer":"","done":false,"action":"file","file_action":"read","path":"C:\\folder\\file.txt"}
  write file       : {"thought":"<why>","answer":"","done":false,"action":"file","file_action":"write","path":"C:\\folder\\file.txt","content":"text to write"}
  search files     : {"thought":"<why>","answer":"","done":false,"action":"file","file_action":"search","path":"C:\\folder","pattern":"*.txt"}
  copy file        : {"thought":"<why>","answer":"","done":false,"action":"file","file_action":"copy","path":"C:\\src.txt","path2":"C:\\dst.txt"}
  move file        : {"thought":"<why>","answer":"","done":false,"action":"file","file_action":"move","path":"C:\\src.txt","path2":"C:\\dst.txt"}
  delete file      : {"thought":"<why>","answer":"","done":false,"action":"file","file_action":"delete","path":"C:\\file.txt"}

First, bind the working window: if the task names a window and none is bound
yet, your first action must be 'window' with that exact title. type/keys/uia/
close with no bound window are refused. If a launched file opens a blank
Untitled window, bind the window titled with the file name instead.

The working window is the last one you read with 'window', 'see', 'find' or 'click'.
Do that first, then type, keys, uia and close land in it.
A successful 'window' read already made the window the working window. Do not
repeat 'window' for the same title; act next (type/keys/click/uia), then verify.
Never leave the field your action needs empty. If an action returns screen text
for the wrong window, use 'window' again with the exact title from the task.
type adds text at the cursor. Do not type the same text twice. After a
verified type the loop reads the window back for you in the same turn; if the
result shows the text present, finish instead of asking to read again.
When the task gives exact text to type, copy it character for character. Never
"correct" a version number, name or filename from memory.
find and click look in the working window when one is set.
Finish: set done=true and put ONE short verified result sentence in answer.
thought is a private scratchpad; nobody reads it as a result. The moment you
know the answer, copy it into answer. A reply with done=true or action=none
and an empty answer is rejected and you are asked again.
Keep thought short (at most 15 words). Never copy the screen into thought or answer.
Set done=true only when the task is verified complete (you saw the result on screen).
On the final turn use exactly: {"action":"none","done":true,"answer":"<one concrete verified sentence>"}.
If the task only asks you to read or report something, finish on the very next
turn after reading with that exact shape. Read-only answers belong in answer,
never only in thought.
If you are still working, set done=false and give one action.
Be literal: open the thing, click the thing, type the thing, then read the same
window back with see/window/uia-text and finish only if the result is visible.
"@
}

# ------------------------------------------------------------------ task brain
# Deterministic helpers that understand a task before and during the model loop.
# The model still chooses what to do; this layer fills in an argument a small
# model leaves empty, resolves an app name to a real install, and finishes a
# file task from verified tool output instead of looping on an empty answer.

function Get-TaskPaths([string]$task) {
  $out = New-Object System.Collections.ArrayList
  $t = [string]$task
  foreach ($m in [regex]::Matches($t, '"([A-Za-z]:\\[^"]+)"')) { [void]$out.Add($m.Groups[1].Value.Trim()) }
  $tmp = [regex]::Replace($t, '"([A-Za-z]:\\[^"]+)"', ' ')
  foreach ($m in [regex]::Matches($tmp, '(?<![A-Za-z0-9])[A-Za-z]:\\[^\s''"<>|,;]+')) {
    [void]$out.Add($m.Value.TrimEnd('.', ',', ';', ':'))
  }
  return @($out | Select-Object -Unique)
}

function Get-TaskGlob([string]$task) {
  $t = [string]$task
  $g = [regex]::Match($t, '(?i)(\*\.[A-Za-z0-9]+|\*\.\*)')
  if ($g.Success) { return $g.Groups[1].Value.ToLowerInvariant() }
  $e = [regex]::Match($t, '(?i)\b(?:all\s+)?(?:the\s+)?(?:files?\s+with\s+(?:extension|ext)\s+)?([A-Za-z0-9]+)\s+files?\b')
  if ($e.Success) {
    $w = $e.Groups[1].Value.ToLowerInvariant()
    if ($w -eq 'text') { return '*.txt' }
    if ($w -notin @('the', 'these', 'those', 'some', 'my', 'all', 'any', 'many', 'new', 'old')) { return "*.$w" }
  }
  $d = [regex]::Match($t, '(?i)(?<![A-Za-z0-9])\.([A-Za-z0-9]{2,5})\b')
  if ($d.Success) { return '*.' + $d.Groups[1].Value.ToLowerInvariant() }
  return ''
}

function Get-TaskFilePlan([string]$task) {
  # Read the intent of a file task once. It gives the model a concrete hint and
  # lets an unambiguous single-step file task run without a wasted model turn.
  $plan = @{ action = ''; path = ''; path2 = ''; pattern = ''; content = ''; single = $false }
  $t = [string]$task
  $paths = @(Get-TaskPaths $t)
  if ($paths.Count -eq 0) { return $plan }
  $low = $t.ToLowerInvariant()
  # A GUI task that names a file path (open in Notepad, type into a dialog) is not a file task.
  $gui = [bool]($low -match '\b(notepad|typing|press\s+|click\s+|window|browser|web\s*page|spreadsheet|excel|word\s+document)\b' -or $low -match '\btype\s')
  $fa = ''
  if ($low -match '\bcopy\b') { $fa = 'copy' }
  elseif ($low -match '\b(move|rename)\b') { $fa = 'move' }
  elseif ($low -match '\b(delete|remove|recycle)\b') { $fa = 'delete' }
  elseif ($low -match '\b(search|find)\b') { $fa = 'search' }
  elseif ($low -match '\b(list|enumerate|show\s+(?:me\s+)?(?:the\s+)?files|which\s+files|what\s+files)\b') { $fa = 'list' }
  elseif ((-not $gui) -and $low -match '\b(write|create|save)\b') { $fa = 'write' }
  elseif ($low -match '\b(read|show|display|summarize|summarise|cat|contents?|what\s+is\s+in)\b') { $fa = 'read' }
  if (-not $fa) { return $plan }

  $p1 = $paths[0]
  $p2 = if ($paths.Count -gt 1) { $paths[1] } else { '' }
  switch ($fa) {
    'search' {
      $dir = ''
      foreach ($p in $paths) { if (Test-Path -LiteralPath $p -PathType Container) { $dir = $p; break } }
      if (-not $dir) { foreach ($p in $paths) { if (-not [IO.Path]::HasExtension($p.TrimEnd('\'))) { $dir = $p; break } } }
      if (-not $dir) { $dir = $paths[-1] }
      $p1 = $dir; $p2 = ''
    }
    'list' {
      $dir = ''
      foreach ($p in $paths) { if (Test-Path -LiteralPath $p -PathType Container) { $dir = $p; break } }
      if (-not $dir) { $dir = $paths[0] }
      $p1 = $dir; $p2 = ''
    }
    'read' {
      if ((Test-Path -LiteralPath $p1 -PathType Container) -and -not [IO.Path]::HasExtension($p1.TrimEnd('\'))) { $fa = 'list'; $p2 = '' }
    }
    'write' {
      foreach ($p in $paths) { if ([IO.Path]::HasExtension($p)) { $p1 = $p } }
      $p2 = ''
    }
  }
  if ($fa -in @('copy', 'move') -and -not $p2) {
    $m = [regex]::Match($t, '(?i)\b(?:to|into|destination|over)\s+["'']?([A-Za-z]:\\[^\s"'']+)["'']?')
    if ($m.Success) { $p2 = $m.Groups[1].Value.TrimEnd('.', ',', ';') }
  }
  if ($fa -in @('copy', 'move') -and -not $p2) { $fa = '' }
  $plan.action = $fa
  $plan.path = $p1
  $plan.path2 = $p2
  if ($fa -eq 'search') { $plan.pattern = Get-TaskGlob $t; if (-not $plan.pattern) { $plan.pattern = '*' } }
  if ($fa -eq 'write') {
    $content = ''
    $q = [regex]::Match($t, '"([^"]+)"|''([^'']+)''')
    if ($q.Success) { $content = if ($q.Groups[1].Success) { $q.Groups[1].Value } else { $q.Groups[2].Value } }
    elseif ($low -match '\bwith\s+(?:content|text)\s+(.+)$') { $content = $Matches[1].Trim() }
    $plan.content = $content
  }
  # Single-step: no GUI action verbs outside the file operation itself.
  $single = -not ($low -match '\b(open|launch|start|run|type|typing|press|click|scroll|window|notepad|browser|excel|word)\b')
  $plan.single = [bool]$single
  return $plan
}

$script:AppAlias = @{
  'notepad' = 'notepad.exe'; 'calculator' = 'calc.exe'; 'calc' = 'calc.exe'
  'file explorer' = 'explorer.exe'; 'explorer' = 'explorer.exe'
  'command prompt' = 'cmd.exe'; 'cmd' = 'cmd.exe'; 'powershell' = 'powershell.exe'
  'terminal' = 'wt.exe'; 'windows terminal' = 'wt.exe'; 'paint' = 'mspaint.exe'
  'task manager' = 'taskmgr.exe'; 'control panel' = 'control.exe'
  'snipping tool' = 'snippingtool.exe'; 'registry editor' = 'regedit.exe'; 'regedit' = 'regedit.exe'
  'settings' = 'ms-settings:'; 'wordpad' = 'write.exe'
  'microsoft edge' = 'msedge.exe'; 'edge' = 'msedge.exe'; 'chrome' = 'chrome.exe'
  'google chrome' = 'chrome.exe'; 'firefox' = 'firefox.exe'; 'mozilla firefox' = 'firefox.exe'
}
$script:Shortcuts = $null

function Get-StartShortcuts {
  # Every Start Menu shortcut, once per worker process. Shortcut names are the
  # human names a task uses ("ExpressVPN", "Proton VPN", "Calculator").
  if ($null -ne $script:Shortcuts) { return $script:Shortcuts }
  $roots = @("$env:APPDATA\Microsoft\Windows\Start Menu\Programs", "$env:ProgramData\Microsoft\Windows\Start Menu\Programs")
  $list = New-Object System.Collections.ArrayList
  $seen = @{}
  foreach ($r in $roots) {
    if (-not (Test-Path -LiteralPath $r)) { continue }
    foreach ($f in @(Get-ChildItem -LiteralPath $r -Recurse -Filter *.lnk -ErrorAction SilentlyContinue)) {
      $stem = [IO.Path]::GetFileNameWithoutExtension($f.Name)
      if ($stem -match '(?i)(\buninstall|\bunins|\bhelp\b|\breadme\b|\bwebsite\b|\bdocs?\b|\bdiagnostics?\b|\bmanual\b|\blicense\b|\brelease notes\b|\bcommand line\b|\bstartup\b|\bmanage remote\b)') { continue }
      $k = $stem.ToLowerInvariant()
      if ($seen.ContainsKey($k)) { continue }
      $seen[$k] = $true
      [void]$list.Add([pscustomobject]@{ stem = $stem; full = $f.FullName })
    }
  }
  $script:Shortcuts = @($list)
  return $script:Shortcuts
}

function Resolve-AppTarget([string]$name) {
  # Turn the words a task uses for an app into something Start-Process can run:
  # a known alias, a Start Menu shortcut, or a packaged-app AppID. A name that
  # matches several installed apps is reported, never guessed.
  $raw = ([string]$name).Trim().Trim('"', [char]39)
  if (-not $raw) { return @{ ok = $false; kind = 'empty'; candidates = @() } }
  $low = $raw.ToLowerInvariant()
  if ($low -match '^(https?://|shell:|ms-[a-z]+:|[a-z]+://)' -or $low -match '\\' -or $low -match '\.(exe|bat|cmd|lnk|msc)$') {
    return @{ ok = $true; target = $raw; arg = ''; display = $raw; kind = 'direct'; candidates = @() }
  }
  $low = ($low -replace '^(the|my|a|an)\s+', '').Trim()
  if ($script:AppAlias.ContainsKey($low)) {
    return @{ ok = $true; target = $script:AppAlias[$low]; arg = ''; display = $script:AppAlias[$low]; kind = 'alias'; candidates = @() }
  }
  $want = ($low -replace '\s+(client|app|application|program|software|tool|browser|editor|viewer|player)$', '').Trim()
  $words = @($want -split '[^a-z0-9]+' | Where-Object { $_ })
  $wantCompact = $want -replace '[^a-z0-9]', ''
  $found = New-Object System.Collections.ArrayList
  foreach ($s in (Get-StartShortcuts)) {
    $stem = $s.stem.ToLowerInvariant()
    $compact = $stem -replace '[^a-z0-9]', ''
    $score = 0
    if ($want -and ($stem -eq $want -or ($wantCompact -and $compact -eq $wantCompact))) { $score = 100 }
    elseif ($words.Count -gt 0 -and @($words | Where-Object { $stem -match ('(?<![a-z0-9])' + [regex]::Escape($_) + '(?![a-z0-9])') }).Count -eq $words.Count) { $score = 80 }
    elseif ($wantCompact.Length -ge 3 -and $compact -match ('^' + [regex]::Escape($wantCompact))) { $score = 60 }
    elseif ($want -and $stem -match [regex]::Escape($want)) { $score = 50 }
    else {
      $hit = @($words | Where-Object { $_.Length -ge 3 -and $compact.Contains($_) }).Count
      if ($words.Count -gt 0 -and $hit -eq $words.Count) { $score = 40 }
    }
    if ($score -gt 0) { [void]$found.Add([pscustomobject]@{ cmd = $s.full; arg = ''; display = $s.stem; score = $score; kind = 'shortcut' }) }
  }
  try {
    foreach ($a in @(Get-StartApps -ErrorAction SilentlyContinue)) {
      $n = ([string]$a.Name).Trim()
      if (-not $n -or -not $a.AppID) { continue }
      if ($n -match '(?i)(\buninstall|\bunins|\bhelp\b|\breadme\b|\bwebsite\b|\bdocs?\b|\bdiagnostics?\b|\bmanual\b|\blicense\b|\brelease notes\b|\bcommand line\b|\bstartup\b|\bmanage remote\b)') { continue }
      $nl = $n.ToLowerInvariant()
      $score = 0
      if ($want -and $nl -eq $want) { $score = 99 }
      elseif ($want.Length -ge 3 -and $nl -match [regex]::Escape($want)) { $score = 55 }
      else {
        $hit = @($words | Where-Object { $_.Length -ge 3 -and $nl.Contains($_) }).Count
        if ($words.Count -gt 0 -and $hit -eq $words.Count) { $score = 39 }
      }
      if ($score -gt 0) { [void]$found.Add([pscustomobject]@{ cmd = 'explorer.exe'; arg = ('shell:AppsFolder\' + $a.AppID); display = $n; score = $score; kind = 'appid' }) }
    }
  } catch { }
  $uniq = @{}
  foreach ($m in @($found | Sort-Object @{ Expression = 'score'; Descending = $true }, @{ Expression = 'display'; Ascending = $true })) {
    $k = $m.display.ToLowerInvariant()
    if (-not $uniq.ContainsKey($k)) { $uniq[$k] = $m }
  }
  $cands = @($uniq.Values | Sort-Object @{ Expression = 'score'; Descending = $true }, @{ Expression = 'display'; Ascending = $true })
  if ($cands.Count -eq 0) { return @{ ok = $false; kind = 'none'; candidates = @() } }
  $top = $cands[0]
  $second = if ($cands.Count -gt 1) { $cands[1] } else { $null }
  $names = @($cands | ForEach-Object { $_.display })
  if ($top.score -ge 99 -or -not $second -or $top.score -gt $second.score) {
    return @{ ok = $true; target = $top.cmd; arg = $top.arg; display = $top.display; kind = $top.kind; candidates = $names }
  }
  return @{ ok = $false; kind = 'ambiguous'; candidates = @($names | Sort-Object) }
}

function Get-TaskFirstClause([string]$task) {
  $t = ([string]$task).Trim()
  $t = $t -replace '^(?i)(please\s+)', ''
  $m = [regex]::Match($t, '(?i)^(?:open|launch|start|run)\s+(.+)$')
  if (-not $m.Success) { return '' }
  $rest = $m.Groups[1].Value
  $rest = ($rest -split '[,;]')[0]
  $rest = $rest -replace '(?i)\s+and\s+(?:then\s+)?(?:type|click|press|wait|save|read|write|close|check|make|select|enter|go|use|then)\b.*$', ''
  $rest = $rest -replace '(?i)\s+then\s+.*$', ''
  $rest = ($rest -split '\.\s')[0]
  $rest = $rest.Trim().Trim('"', [char]39)
  $rest = $rest -replace '(?i)^(the\s+|my\s+|a\s+|an\s+)', ''
  $rest = ($rest -replace '(?i)\s+(app|application|program|client)\s*$', '').Trim()
  return $rest
}

function Get-QuotedPhrase([string]$task) {
  $m = [regex]::Match([string]$task, '"([^"]{2,160})"|''([^'']{2,160})''')
  if ($m.Success) { if ($m.Groups[1].Success) { return $m.Groups[1].Value } else { return $m.Groups[2].Value } }
  return ''
}

function Get-TypedTextFromTask([string]$task) {
  $q = Get-QuotedPhrase $task
  if ($q) { return $q }
  $m = [regex]::Match([string]$task, '(?i)\btype\s+(?:the\s+(?:words?|text|line|phrase)\s*[:\-]?\s*|:\s*)?(.+?)(?=\s*(?:\.\s|\s+then\s+|\s+and\s+(?:then\s+)?(?:read|press|click|save|close|verify|confirm)\b|$))')
  if ($m.Success) { return $m.Groups[1].Value.Trim().Trim('"', [char]39) }
  return ''
}

function Get-KeysFromTask([string]$task) {
  $m = [regex]::Match([string]$task, '(?i)\b(?:press|hit|send|use)\s+(?:the\s+)?(?:key(?:s)?\s+)?((?:ctrl|alt|shift|win)\s*\+\s*[A-Za-z0-9]+|enter|escape|esc|tab|space|backspace|delete|f\d{1,2}|up|down|left|right|home|end|pageup|pagedown)')
  if ($m.Success) { return ($m.Groups[1].Value -replace '\s+', '').ToLowerInvariant() }
  return ''
}

function ConvertTo-SendKeys([string]$key) {
  # win.ps1 keys speaks SendKeys syntax (^s, {ENTER}); small models and tasks
  # write ctrl+s / enter. Accept both and always hand win.ps1 a real combo.
  $k = ([string]$key).Trim()
  if (-not $k) { return '' }
  if ($k -match '^[\^%+]' -or $k -match '^\{[^}]+\}$') { return $k }
  $map = @{
    'ctrl' = '^'; 'control' = '^'; 'alt' = '%'; 'shift' = '+'; 'win' = '#'; 'windows' = '#'; 'cmd' = '#'
    'enter' = '{ENTER}'; 'return' = '{ENTER}'; 'esc' = '{ESC}'; 'escape' = '{ESC}'; 'tab' = '{TAB}'
    'space' = ' '; 'backspace' = '{BACKSPACE}'; 'delete' = '{DELETE}'; 'del' = '{DELETE}'
    'insert' = '{INSERT}'; 'home' = '{HOME}'; 'end' = '{END}'; 'pageup' = '{PAGEUP}'; 'pgup' = '{PAGEUP}'
    'pagedown' = '{PAGEDOWN}'; 'pgdn' = '{PAGEDOWN}'; 'up' = '{UP}'; 'down' = '{DOWN}'; 'left' = '{LEFT}'; 'right' = '{RIGHT}'
  }
  $parts = @($k -split '\s*\+\s*' | Where-Object { $_ })
  if ($parts.Count -eq 0) { return $k }
  $mods = ''
  if ($parts.Count -gt 1) {
    for ($i = 0; $i -lt $parts.Count - 1; $i++) {
      $p = $parts[$i].ToLowerInvariant()
      if ($map.ContainsKey($p) -and @('^','%','+','#') -contains $map[$p]) { $mods += $map[$p] }
      else { return $k }
    }
  }
  $last = $parts[-1].ToLowerInvariant()
  if ($map.ContainsKey($last) -and @('^','%','+','#') -notcontains $map[$last]) { return $mods + $map[$last] }
  if ($last -match '^f([1-9]|1[0-2])$') { return $mods + '{' + $last.ToUpperInvariant() + '}' }
  if ($last.Length -eq 1) { return $mods + $last }
  return $k
}

function Get-ClickPhraseFromTask([string]$task) {
  $t = [string]$task
  $m = [regex]::Match($t, '(?i)\b(?:click|press|tap|select|choose)\s+(?:on\s+)?(?:the\s+)?(?:button|link|option|tab|menu|item|control|label)?\s*(?:labeled|labelled|called|named|titled)?\s*["'']([^"'']{1,80})["'']')
  if ($m.Success) { return $m.Groups[1].Value.Trim() }
  $m = [regex]::Match($t, '(?i)\b(?:button|label|control|link)\s+(?:labeled|labelled|called|named|titled)?\s*([A-Za-z0-9][A-Za-z0-9 _\-]{1,40}?)(?=\s*(?:,|\.|;|\s+then\b|\s+and\s+(?:then\s+)?(?:read|verify|confirm|wait|check)\b|$))')
  if ($m.Success) { return $m.Groups[1].Value.Trim() }
  return ''
}

function Get-WindowTitleFromTask([string]$task) {
  $t = [string]$task
  $m = [regex]::Match($t, '(?i)(?:titled|called|named)\s+["'']?([^"'',.;]+?)(?=\s+(?:is|are|was|were|that|which|to|and|then|in|with|has|contains)\b|[,.;]|$)')
  if ($m.Success -and $m.Groups[1].Value.Trim()) {
    $v = $m.Groups[1].Value.Trim()
    if ($v -notmatch '^(?i)(the|a|an|it|this|that)$') { return $v }
  }
  $m = [regex]::Match($t, '(?i)\b(?:in|of|for)\s+the\s+window\s+["'']?([A-Za-z0-9_\-\.]+)')
  if ($m.Success) { return $m.Groups[1].Value.Trim() }
  $m = [regex]::Match($t, '(?i)\bwindow\s+["'']([^"'']+)["'']')
  if ($m.Success) { return $m.Groups[1].Value.Trim() }
  $q = Get-QuotedPhrase $t
  if ($q -and $t -match '(?i)\bwindow\b') { return $q }
  if ($t -match '(?i)\bnotepad\b') { return 'Notepad' }
  if ($t -match '(?i)\bcalculator\b') { return 'Calculator' }
  if ($t -match '(?i)\bfile explorer\b') { return 'File Explorer' }
  return ''
}

function Get-TaskHints([string]$task, $plan) {
  $h = ''
  if ($plan -and $plan.action) {
    $a = "file_action=$($plan.action), path=`"$($plan.path)`""
    if ($plan.path2) { $a += ", path2=`"$($plan.path2)`"" }
    if ($plan.pattern) { $a += ", pattern=`"$($plan.pattern)`"" }
    if ($plan.content) { $a += ", content=`"$($plan.content)`"" }
    $h += "TASK HINT: this is a file task; one action=file does it: $a. Do not use see/window/type for files.`n"
  }
  if ($task -match '(?i)\b(read|say|list|which|what|who|where|when|count|name|tell|describe|report|check|identify|find out|look at|show me|give me|summarize|summarise|print|output)\b') {
    $h += "TASK HINT: read-only/report task. After ONE successful read, finish at once with action=none, done=true, answer=<one concrete sentence from the read result>. Never repeat the same read.`n"
  }
  return $h
}

function Get-FileAnswer($plan, [string]$res) {
  # The honest result sentence for a verified file action, used when the model
  # does not produce one. It never invents data: it only restates $res.
  $a = [string]$plan.action
  $p = [string]$plan.path
  $flat = (([string]$res) -replace "`r?`n", ' ').Trim()
  switch ($a) {
    'search' {
      if ($flat -match '^No files matching') { return $flat }
      $lines = @(([string]$res) -split "`r?`n" | Where-Object { $_.Trim() })
      return ("Found {0} file(s) matching '{1}' in {2}: {3}" -f $lines.Count, $plan.pattern, $p, ($lines -join ', '))
    }
    'list' { return ("Files in {0}: {1}" -f $p, $flat) }
    'read' {
      $txt = ([string]$res).Trim()
      if (-not $txt) { return "The file $p is empty." }
      $excerpt = if ($txt.Length -gt 400) { $txt.Substring(0, 400).TrimEnd() + '...' } else { $txt }
      return ("Read {0} ({1} chars): {2}" -f $p, $txt.Length, ($excerpt -replace "`r?`n", ' '))
    }
    default { return $flat }
  }
}

function Get-TaskSavePath([string]$task) {
  # "save as Test.txt in Documents" / "save it to C:\folder\file.txt" -> the full
  # destination path, used to reject a premature done and to fill a Save As box.
  $t = [string]$task
  $m = [regex]::Match($t, '(?i)\bsave\s+(?:it\s+|this\s+|the\s+file\s+)?(?:as|to)\s+(.+)$')
  if (-not $m.Success) { return '' }
  $rest = $m.Groups[1].Value.Trim()
  $rest = ($rest -split '[.;](?:\s|$)')[0].Trim()
  $rest = ($rest -split '(?i)\s+(?:and|then)\s+')[0].Trim()
  $name = ''; $folder = ''
  $mi = [regex]::Match($rest, '^(.+?)\s+in\s+([A-Za-z0-9 _:\\]+)$')
  if ($mi.Success) { $name = $mi.Groups[1].Value.Trim(); $folder = $mi.Groups[2].Value.Trim() }
  else { $name = $rest }
  $name = $name.Trim().Trim('"', [char]39).Trim()
  if (-not $name) { return '' }
  if ($name -match '^[A-Za-z]:\\') { return $name }
  if (-not $folder) { return '' }
  if ($folder -match '^[A-Za-z]:\\') { return (Join-Path $folder $name) }
  $map = @{
    'documents' = [Environment]::GetFolderPath('MyDocuments')
    'my documents' = [Environment]::GetFolderPath('MyDocuments')
    'downloads' = (Join-Path $env:USERPROFILE 'Downloads')
    'desktop' = [Environment]::GetFolderPath('Desktop')
    'pictures' = [Environment]::GetFolderPath('MyPictures')
  }
  $fl = $folder.Trim().ToLowerInvariant()
  if ($map.ContainsKey($fl)) { return (Join-Path $map[$fl] $name) }
  return ''
}

function Invoke-FileAction([string]$fa, [string]$fp, [string]$fp2, [string]$fpat, [string]$fc) {
  # Executes one file operation and returns @{ ok; out; err }.
  # Shared by the agent loop and brain.ps1 so both behave identically.
  try {
    switch ($fa) {
      'list' {
        $items = Get-ChildItem -Path $fp -ErrorAction Stop | Select-Object -First 50 Name, @{n='Type';e={if($_.PSIsContainer){'DIR'}else{'FILE'}}}, Length, LastWriteTime
        return @{ ok = $true; out = ($items | Format-Table -AutoSize | Out-String).Trim() }
      }
      'search' {
        $found = Get-ChildItem -Path $fp -Recurse -Filter $fpat -ErrorAction SilentlyContinue | Select-Object -First 30 FullName
        $out = ($found | ForEach-Object { $_.FullName }) -join "`n"
        if (-not $found) { $out = "No files matching '$fpat' found in $fp" }
        return @{ ok = $true; out = $out }
      }
      'read' {
        if (-not (Test-Path $fp)) { return @{ ok = $false; out = ''; err = "File not found: $fp" } }
        $txt = [IO.File]::ReadAllText($fp)
        if ($txt.Length -gt 2000) { $txt = $txt.Substring(0, 2000) + '...[truncated]' }
        return @{ ok = $true; out = $txt }
      }
      'write' {
        $dir = Split-Path $fp -Parent
        if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        [IO.File]::WriteAllText($fp, $fc, [Text.Encoding]::UTF8)
        return @{ ok = $true; out = "Written $($fc.Length) chars to $fp" }
      }
      'copy' {
        Copy-Item -Path $fp -Destination $fp2 -Force
        return @{ ok = $true; out = "Copied $fp to $fp2" }
      }
      'move' {
        Move-Item -Path $fp -Destination $fp2 -Force
        return @{ ok = $true; out = "Moved $fp to $fp2" }
      }
      'delete' {
        # Move to Recycle Bin
        $shell = New-Object -ComObject Shell.Application
        $folder = $shell.Namespace((Split-Path $fp -Parent))
        $item = $folder.ParseName((Split-Path $fp -Leaf))
        if ($item) { $item.InvokeVerb('delete') } else { Remove-Item $fp -Force }
        return @{ ok = $true; out = "Deleted to Recycle Bin: $fp" }
      }
      default { return @{ ok = $false; out = ''; err = "Unknown file_action: $fa" } }
    }
  } catch { return @{ ok = $false; out = ''; err = "$_" } }
}

function Resolve-ActionArgs($d, [string]$task, $plan) {
  # Fill an action's required field from what the model put elsewhere, or from
  # the task itself. Returns the same object; validation still checks it after.
  $act = [string]$d.action
  $gv = { param($n) if ($d.PSObject.Properties[$n] -and $null -ne $d.$n) { ([string]$d.$n).Trim() } else { '' } }
  $note = ''

  switch ($act) {
    'window' {
      $title = & $gv 'title'
      if (-not $title) {
        foreach ($alt in @('word', 'text', 'pattern', 'content')) { if (-not $title) { $title = & $gv $alt } }
        if (-not $title) { $title = Get-WindowTitleFromTask $task }
        if ($title) { Set-ModelField $d 'title' $title; $note = "title from task: '$title'" }
      }
    }
    'type' {
      $text = & $gv 'text'
      if (-not $text) { foreach ($alt in @('word', 'content')) { if (-not $text) { $text = & $gv $alt } } }
      if (-not $text) { $text = Get-TypedTextFromTask $task }
      if ($text) { Set-ModelField $d 'text' $text; if (-not $note) { $note = 'text from task' } }
    }
    'keys' {
      $key = & $gv 'key'
      if (-not $key) { foreach ($alt in @('text', 'word')) { if (-not $key) { $key = & $gv $alt } } }
      if (-not $key) { $key = Get-KeysFromTask $task }
      if ($key) {
        $conv = ConvertTo-SendKeys $key
        if ($conv) { Set-ModelField $d 'key' $conv }
      }
    }
    'find' {
      $word = & $gv 'word'
      if (-not $word) { foreach ($alt in @('text', 'pattern', 'title')) { if (-not $word) { $word = & $gv $alt } } }
      if (-not $word) { $word = Get-QuotedPhrase $task }
      if ($word) { Set-ModelField $d 'word' $word }
    }
    'click' {
      $word = & $gv 'word'
      if (-not $word) { foreach ($alt in @('text', 'pattern', 'title')) { if (-not $word) { $word = & $gv $alt } } }
      if (-not $word) { $word = Get-ClickPhraseFromTask $task }
      if (-not $word) { $word = Get-QuotedPhrase $task }
      if ($word) { Set-ModelField $d 'word' $word }
    }
    'uia' {
      $word = & $gv 'word'
      if (-not $word) { foreach ($alt in @('text', 'pattern', 'title')) { if (-not $word) { $word = & $gv $alt } } }
      if (-not $word) { $word = Get-ClickPhraseFromTask $task }
      if ($word) { Set-ModelField $d 'word' $word }
    }
    'launch' {
      $text = & $gv 'text'
      $clause = Get-TaskFirstClause $task
      # A task that starts with "open ..." names the app in its first clause; a
      # drive path the model copied from a later "save as C:\..." clause is not it.
      if ($clause -and (-not $text -or ($text -match '^[A-Za-z]:\\' -and $text -notmatch '\.(exe|lnk|bat|cmd|msc)$'))) { $text = $clause }
      if (-not $text) { foreach ($alt in @('word', 'title', 'path', 'content')) { if (-not $text) { $text = & $gv $alt } } }
      if (-not $text) { $text = $clause }
      if ($text) {
        $res = Resolve-AppTarget $text
        if ($res.ok) {
          Set-ModelField $d 'text' $res.target
          if ($res.arg) { Set-ModelField $d '_launch_arg' $res.arg }
          if ($res.target -ne $text) { $note = "launch resolved '$text' -> '$($res.target)'" } else { $note = "launch '$text'" }
        } elseif ($res.kind -eq 'ambiguous') {
          $top = @($res.candidates | Select-Object -First 12)
          throw ("ambiguous app name '{0}': it matches {1}. Name the one you want explicitly (for example: open ExpressVPN)." -f $text, ($top -join ', '))
        } else {
          Set-ModelField $d 'text' $text
        }
      }
    }
    'file' {
      $fa = ((& $gv 'file_action')).ToLowerInvariant()
      $p1 = & $gv 'path'
      $p2 = & $gv 'path2'
      $pat = & $gv 'pattern'
      $con = & $gv 'content'
      if ($plan -and $plan.action) {
        if (-not $fa) { $fa = [string]$plan.action }
        if (-not $p1) { $p1 = [string]$plan.path }
        if (-not $p2) { $p2 = [string]$plan.path2 }
        if (-not $pat) { $pat = [string]$plan.pattern }
        if (-not $con) { $con = [string]$plan.content }
      }
      if ($fa -notin @('list', 'search', 'read', 'write', 'copy', 'move', 'delete')) {
        $ip = Get-TaskFilePlan $task
        if ($ip.action) {
          $fa = [string]$ip.action
          if (-not $p1) { $p1 = [string]$ip.path }
          if (-not $p2) { $p2 = [string]$ip.path2 }
          if (-not $pat) { $pat = [string]$ip.pattern }
          if (-not $con) { $con = [string]$ip.content }
        }
      }
      $tp = @(Get-TaskPaths $task)
      if (-not $p1) {
        if ($tp.Count -gt 0) { $p1 = $tp[0] }
        elseif (-not [string]::IsNullOrWhiteSpace((& $gv 'title'))) { $p1 = & $gv 'title' }
      }
      if (-not $p2 -and $tp.Count -gt 1) { $p2 = $tp[1] }
      if (-not $pat) { $pat = Get-TaskGlob $task }
      if (-not $con -and $fa -eq 'write') { $con = Get-QuotedPhrase $task }
      if ($fa -eq 'read' -and $p1 -and (Test-Path -LiteralPath $p1 -PathType Container)) { $fa = 'list' }
      if ($fa -eq 'search' -and -not $pat) { $pat = '*' }
      if ($fa -in @('copy', 'move') -and -not $p2) {
        $mm = [regex]::Match($task, '(?i)\b(?:to|into|destination|over)\s+["'']?([A-Za-z]:\\[^\s"'']+)["'']?')
        if ($mm.Success) { $p2 = $mm.Groups[1].Value.TrimEnd('.', ',', ';') }
      }
      if ($fa) { Set-ModelField $d 'file_action' $fa }
      if ($p1) { Set-ModelField $d 'path' $p1 }
      if ($p2) { Set-ModelField $d 'path2' $p2 }
      if ($pat) { Set-ModelField $d 'pattern' $pat }
      if ($con) { Set-ModelField $d 'content' $con }
      if ($fa -and $p1) {
        $extra = ''
        if ($pat) { $extra += " pattern=$pat" }
        if ($p2) { $extra += " -> $p2" }
        $note = "file $fa $p1$extra"
      }
    }
  }
  if ($note) { Set-ModelField $d '_note' $note }
  return $d
}

# ------------------------------------------------------------------ worker
function Invoke-AgentWorker([string]$id) {
  try { $meta = Read-Meta $id }
  catch {
    Write-Host "no such job: $id"
    try {
      New-Item -ItemType Directory -Force -Path (JobDir $id) | Out-Null
      Log $id "[$id] FAILED: no such job: $id"
      (([ordered]@{ id = $id; status = 'failed'; error = "no such job: $id"; steps = 0 }) | ConvertTo-Json) | Set-Content (Join-Path (JobDir $id) 'result.json') -Encoding UTF8
      Set-Content -Path (Join-Path (JobDir $id) 'exit.code') -Value 1 -Encoding ASCII
    } catch { }
    return 1
  }
  $meta.status = 'running'; $meta.pid = $PID; $meta.started = (Get-Date).ToString('o'); Write-Meta $meta
  $log = { param($t) Log $id $t; Say $t }
  $code = 0
  try {
    & $log "[$id] task: $($meta.task)"
    $model = if ($meta.model) { $meta.model } else { Get-DefaultModel }
    $engine = Resolve-Engine $(if ($meta.engine) { [string]$meta.engine } else { $script:DefaultEngine }) $model
    $maxSteps = if ($meta.maxSteps) { [int]$meta.maxSteps } else { 12 }
    # Read-only tasks are answered from what is already on screen; a small model
    # often puts that sentence in `thought` and leaves `answer` empty. Knowing
    # the task is read-only lets the loop accept it instead of looping.
    $readOnlyTask = [bool]([string]$meta.task -match '\b(read|say|list|which|what|who|where|when|count|name|tell|describe|report|check|identify|find out|look at|show me|give me)\b')
    & $log "[$id] engine=$engine model=$model max-steps=$maxSteps"
    # Background jobs deliver type/keys/click through win.ps1 --bg (posted
    # messages): the worker is hidden AND the target windows are never focused.
    $bgMode = ($meta.mode -eq 'background') -or ($meta.bg -eq $true)
    $system = Get-SystemPrompt
    # Task brain: understand an unambiguous file task or an "open <app>" task up
    # front, give the model a concrete hint, and remember what was planned.
    $plan = Get-TaskFilePlan $meta.task
    $launchPhrase = ''
    if (-not $plan.action) {
      $lf = Get-TaskFirstClause $meta.task
      if ($lf -and $lf -notmatch '[A-Za-z]:\\') { $launchPhrase = $lf }
    }
    $launchPlan = $null
    if ($launchPhrase) {
      $lp = Resolve-AppTarget $launchPhrase
      if ($lp.ok -or $lp.kind -eq 'ambiguous') { $launchPlan = $lp }
      else { $launchPlan = @{ ok = $true; target = $launchPhrase; arg = ''; display = $launchPhrase; kind = 'literal'; candidates = @() } }
    }
    $hint = Get-TaskHints $meta.task $plan
    $savePath = Get-TaskSavePath $meta.task
    $saveStage = 0
    $planUsed = $false; $planDone = $false; $planResult = ''; $launchRouted = $false; $lastResultForCtx = ''
    $history = New-Object System.Collections.ArrayList
    $title = ''
    $workHwnd = ''
    $finish = $null
    $lastSig = ''
    $sameCount = 0
    $invalidCount = 0
    $lastTypedText = ''
    $lastTypedKey = ''
    $verifiedText = ''
    $duplicateBlocked = 0
    $noneNoAnswer = 0
$readNudges = 0
$consecReads = 0
$fileNudges = 0
    # Screen cache: the eyes re-read the window every turn, but when the last
    # action was itself a read and nothing mutated since, the cached OCR is
    # still true. Reusing it skips one OCR per turn. Explicit 'see' actions
    # always read fresh; mutations (and a changed working window) invalidate.
    $screenCache = ''
    $screenCacheKey = ''
    $screenDirty = $true
    for ($step = 1; $step -le $maxSteps; $step++) {
      $saveStageAct = ($saveStage -ge 1 -and $saveStage -le 3)
      $skipScreen = ($saveStageAct -or ($plan.action -and $plan.single -and -not $planUsed) -or
                     ($plan.action -eq 'read' -and $plan.single -and $planDone) -or
                     ($launchPlan -and -not $launchRouted))
      if ($skipScreen) {
        $screen = 'SCREEN: (not needed this turn; the hint and LAST RESULT below have what matters)'
      } else {
        $sKey = "$workHwnd|$title"
        if (-not $screenDirty -and $screenCache -and $screenCacheKey -eq $sKey) {
          $screen = $screenCache
        } else {
          $screen = Get-ScreenContext $title $workHwnd
          if ($workHwnd -and $screen -like 'SCREEN: (unavailable*') {
            # The working window was closed or replaced. Forget the dead handle and
            # look at the desktop instead of repeating an impossible read.
            $workHwnd = ''; $title = ''
            $screen = Get-ScreenContext '' ''
            $sKey = "$workHwnd|$title"
          }
          $screenCache = $screen; $screenCacheKey = $sKey; $screenDirty = $false
        }
      }
      $active = Get-ActiveTitle
      $activeLine = if ($active) { "ACTIVE WINDOW: $active`n`n" } else { '' }
      $ctx = "TASK: $($meta.task)`n`n$activeLine$hint" + "SCREEN:`n$screen`n`nRECENT ACTIONS:`n" + (($history | Select-Object -Last 5) -join "`n")
      if ($lastResultForCtx) { $ctx += "`n`nLAST RESULT:`n$lastResultForCtx" }
      if ($savePath -and -not (Test-Path -LiteralPath $savePath)) {
        $ctx += "`n`nSAVE REQUIREMENT: the task also says to save the file as '$savePath'. That file does not exist yet, so the task is NOT finished. If the working window is a Save As dialog, type the full path '$savePath' into the File name box and press enter; otherwise press ctrl+s first. Finish only after the file exists."
      }
      if ($sameCount -ge 2) { $ctx += "`n`nNOTE: you repeated '$lastSig' $sameCount times. Stop repeating it: act on the window you already read next, or (only if the result is verified on screen) finish with done=true and answer=<verified result>." }
      if ($verifiedText) { $ctx += "`n`nVERIFIED READBACK: the working window now contains '$verifiedText'. Finish now: action=none, done=true, answer=<one sentence saying the text is present>." }
      elseif ($lastTypedText) { $ctx += "`n`nPENDING VERIFY: '$lastTypedText' was already typed and win.ps1 reported verified=yes. Next, read the same window back with see/window/uia-text. Do not type the same text again unless that readback shows it is absent." }
      # Near the end, a small model keeps working and never answers. Say it plainly.
      $left = $maxSteps - $step + 1
      if ($left -le 3 -and -not $verifiedText) { $ctx += "`n`nNOTE: $left turn(s) left. If the task is done and verified, answer now: done=true, answer=<result>." }
      $autoNote = ''
      if ($saveStageAct) {
        # Deterministic save pipeline, used when the model answers "done" before
        # the required file exists: ctrl+s -> type the full destination path ->
        # enter, each step verified against disk.
        if ($saveStage -eq 1) {
          $d = [pscustomobject]@{ thought = 'save plan: press ctrl+s'; answer = ''; done = $false; action = 'keys'; key = 'ctrl+s' }
          $autoNote = '    (save plan: press ctrl+s)'
        } elseif ($saveStage -eq 2) {
          $d = [pscustomobject]@{ thought = "save plan: type $savePath"; answer = ''; done = $false; action = 'type'; text = $savePath }
          $autoNote = "    (save plan: type '$savePath' into the Save As dialog)"
        } else {
          $d = [pscustomobject]@{ thought = 'save plan: press enter'; answer = ''; done = $false; action = 'keys'; key = 'enter' }
          $autoNote = '    (save plan: press enter to confirm the save)'
        }
      } elseif ($plan.action -and $plan.single -and -not $planUsed) {
        # Unambiguous single-step file task: run the file action directly instead
        # of letting a small model pick see/window/find for a file path.
        $planUsed = $true
        $d = [pscustomobject]@{ thought = "plan: file $($plan.action) $($plan.path)"; answer = ''; done = $false; action = 'file'; file_action = $plan.action; path = $plan.path; path2 = $plan.path2; pattern = $plan.pattern; content = $plan.content }
        $pp = if ($plan.pattern) { " pattern=$($plan.pattern)" } else { '' }
        $autoNote = "    (task plan: file $($plan.action) '$($plan.path)'$pp)"
      } elseif ($launchPlan -and -not $launchRouted) {
        # "open <app>" as the first step: resolve the name once and launch it.
        $launchRouted = $true
        if (-not $launchPlan.ok -and $launchPlan.kind -eq 'ambiguous') {
          $top = @($launchPlan.candidates | Select-Object -First 12)
          throw ("ambiguous app name '{0}': it matches {1}. Name the one you want explicitly (for example: open ExpressVPN)." -f $launchPhrase, ($top -join ', '))
        }
        $d = [pscustomobject]@{ thought = "open $($launchPlan.display)"; answer = ''; done = $false; action = 'launch'; text = $launchPlan.target }
        if ($launchPlan.arg) { Set-ModelField $d '_launch_arg' $launchPlan.arg }
        $lpa = if ($launchPlan.arg) { ' ' + $launchPlan.arg } else { '' }
        $autoNote = "    (task plan: launch '$launchPhrase' -> '$($launchPlan.target)'$lpa)"
      } else {
        $d = Invoke-Model $engine $model $system $ctx
      }
      $meta.steps = $step; Write-Meta $meta
      & $log ("[{0}] step {1}: {2} {3}" -f $id, $step, $d.action, $(if ($d.done) { '(done)' } else { '' }))
      & $log ("    thought: {0}" -f $d.thought)
      if ($autoNote) { & $log $autoNote }

      $ans = ''
      if ($d.PSObject.Properties['answer'] -and $d.answer) { $ans = ([string]$d.answer).Trim() }
      $thoughtTxt = ''
      if ($d.PSObject.Properties['thought'] -and $d.thought) { $thoughtTxt = ([string]$d.thought).Trim() }
      # A read plan gets exactly one model turn to summarize the file content
      # that was just read. If it does not answer (or wastes the turn on another
      # action), finish with the verified file content instead of looping.
      if ($planDone -and $plan.action -eq 'read' -and $plan.single) {
        if ($ans) { $finish = $ans; break }
        $finish = Get-FileAnswer $plan $planResult
        & $log '    (read plan: model did not answer; finished with verified file content)'
        break
      }
      # A result sentence hiding in `thought` counts only when it reads like a
      # result (not "task complete" or "I will now...") and a read backs it.
      # Small models put correct read-only answers there; accepting them when
      # the last real action was a read stops pointless none-turn loops.
      $thoughtConcrete = $false
      if ($thoughtTxt) {
        $tWords = @($thoughtTxt -split '\s+' | Where-Object { $_ })
        $metaThought = ($thoughtTxt -match '^(i\s+)?(have\s+)?(completed|finished|done)\b') -or
                       ($thoughtTxt -match '^(the\s+)?(task|it)\s+is\s+(complete|completed|done|finished)\b') -or
                       ($thoughtTxt -match '^i\s+(will|need to|should|am going to)\b')
        $thoughtConcrete = ($tWords.Count -ge 3) -and (-not $metaThought)
      }
      $actionEntries = @($history | Where-Object { $_ -match '^- (see|window|find|click|type|keys|wait|uia|uia-text|launch|close|file) ' })
      $lastActionEntry = if ($actionEntries.Count) { $actionEntries[-1] } else { '' }
      $lastWasRead = [bool]($lastActionEntry -match '^- (see|window|uia-text|find) ')
      if ($d.done) {
        if ($ans) {
          if ($savePath -and -not (Test-Path -LiteralPath $savePath)) {
            & $log "    (done rejected: task says save as '$savePath', but that file does not exist yet)"
            [void]$history.Add("- invalid: NOT finished. The task also says to save the file as '$savePath'. Use action=keys key=ctrl+s to open Save As, then type the full path '$savePath' into the File name box and press enter. Finish only when the file exists.")
            if ($saveStage -eq 0) { $saveStage = 1 }
            continue
          }
          $finish = $ans; break
        }
        if ($thoughtConcrete -and ($lastWasRead -or $readOnlyTask -or $verifiedText)) {
          if ($savePath -and -not (Test-Path -LiteralPath $savePath)) {
            & $log "    (done rejected: save requirement not met yet)"
            [void]$history.Add("- invalid: NOT finished. Save the file as '$savePath' first: action=keys key=ctrl+s, then type '$savePath' into the File name box and press enter.")
            if ($saveStage -eq 0) { $saveStage = 1 }
            continue
          }
          $finish = $thoughtTxt
          & $log '    (done with no answer; accepted the concrete thought as the result)'
          break
        }
        & $log '    (done with no answer; asking again)'
        [void]$history.Add('- invalid: done=true but answer was empty. Put the one concrete result sentence in answer.')
        continue
      }
      if ($d.action -eq 'none') {
        if ($ans) {
          if ($savePath -and -not (Test-Path -LiteralPath $savePath)) {
            & $log "    (none rejected: task says save as '$savePath', but that file does not exist yet)"
            [void]$history.Add("- invalid: NOT finished. The task also says to save the file as '$savePath'. Use action=keys key=ctrl+s to open Save As, then type the full path '$savePath' into the File name box and press enter. Finish only when the file exists.")
            if ($saveStage -eq 0) { $saveStage = 1 }
            continue
          }
          $finish = $ans; break
        }
        # Read-only task answered straight from context (no action yet) counts
        # too; otherwise give one nudge to move the sentence into `answer`.
        if ($thoughtConcrete -and ($lastWasRead -or ($readOnlyTask -and $actionEntries.Count -ge 1 -and $noneNoAnswer -ge 1))) {
          $finish = $thoughtTxt
          & $log '    (none with no answer; accepted the concrete thought after a read)'
          break
        }
        $noneNoAnswer++
        & $log '    (none with no answer; asking for the sentence)'
        [void]$history.Add('- invalid: action=none, done=false, and answer was empty. Put one concrete result sentence in answer, taken from ACTIVE WINDOW or SCREEN.')
        continue
      }

      # Small models often put the needed value in a neighbouring field. Accept
      # the obvious alias instead of executing a blank/invalid verb.
      if ($d.action -eq 'window' -and [string]::IsNullOrWhiteSpace([string]$d.title)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$d.word)) { Set-ModelField $d 'title' $d.word }
        elseif (-not [string]::IsNullOrWhiteSpace([string]$d.text)) { Set-ModelField $d 'title' $d.text }
      }
      if ($d.action -eq 'type' -and [string]::IsNullOrWhiteSpace([string]$d.text) -and -not [string]::IsNullOrWhiteSpace([string]$d.word)) { Set-ModelField $d 'text' $d.word }
      if ($d.action -eq 'keys' -and [string]::IsNullOrWhiteSpace([string]$d.key)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$d.text)) { Set-ModelField $d 'key' $d.text }
        elseif (-not [string]::IsNullOrWhiteSpace([string]$d.word)) { Set-ModelField $d 'key' $d.word }
      }
      if ($d.action -in @('find','click','uia') -and [string]::IsNullOrWhiteSpace([string]$d.word) -and -not [string]::IsNullOrWhiteSpace([string]$d.text)) { Set-ModelField $d 'word' $d.text }
      if ($d.action -eq 'launch' -and [string]::IsNullOrWhiteSpace([string]$d.text) -and -not [string]::IsNullOrWhiteSpace([string]$d.word)) { Set-ModelField $d 'text' $d.word }
      # Tasks usually name the target ("window titled X"). If the model still
      # left `title` blank, take it from the task instead of failing the turn.
      if ($d.action -eq 'window' -and [string]::IsNullOrWhiteSpace([string]$d.title)) {
        $tm = [regex]::Match([string]$meta.task, "(?i)(?:titled|called|named)\s+'?([^'\.,;]+)'?")
        if ($tm.Success) { Set-ModelField $d 'title' $tm.Groups[1].Value.Trim() }
      }

      # Fill any required field the model left empty from its own other fields
      # or from the task text; resolve app names; infer file action/path/pattern.
      $d = Resolve-ActionArgs $d $meta.task $plan
      if ($d.PSObject.Properties['_note'] -and $d._note) { & $log ("    ({0})" -f $d._note) }
      # In a bound Save As dialog, the filename box must get the full destination
      # path, not the document text the model saw in the task.
      if ($d.action -eq 'type' -and $savePath -and -not (Test-Path -LiteralPath $savePath) -and $title -match '(?i)\bsave\b') {
        Set-ModelField $d 'text' $savePath
        & $log "    (Save As dialog is bound: typing the full path '$savePath')"
      }

      # Conditional arguments are not in the JSON schema (it is shared by every
      # action), so enforce them here. An empty title used to become a bare
      # "see" and read the whole desktop; never execute an invalid action.
      $missing = ''
# Extract path2 from task text for copy/move if model didn't provide it
if ($d.action -eq 'file' -and $d.file_action -in @('copy','move')) {
    $fp2test = [string]$d.path2
    if (-not $fp2test) {
        $tm = [regex]::Match([string]$meta.task, '(?i)(?:to|into|destination)\s+[''"]?([A-Za-z]:\\[^\s''"]+)[''"]?')
        if ($tm.Success) { $d | Add-Member -NotePropertyName 'path2' -NotePropertyValue $tm.Groups[1].Value -Force }
    }
}
      switch ($d.action) {
        'window' { if ([string]::IsNullOrWhiteSpace([string]$d.title)) { $missing = 'title' } }
        'find'   { if ([string]::IsNullOrWhiteSpace([string]$d.word)) { $missing = 'word' } }
        'click'  { if ([string]::IsNullOrWhiteSpace([string]$d.word)) { $missing = 'word' } }
        'type'   { if ([string]::IsNullOrWhiteSpace([string]$d.text)) { $missing = 'text' } }
        'keys'   { if ([string]::IsNullOrWhiteSpace([string]$d.key)) { $missing = 'key' } }
        'uia'    { if ([string]::IsNullOrWhiteSpace([string]$d.word)) { $missing = 'word' } }
        'launch' { if ([string]::IsNullOrWhiteSpace([string]$d.text)) { $missing = 'text' } }
        'file'   { if ([string]::IsNullOrWhiteSpace([string]$d.path)) { $missing = 'path' } elseif ($d.file_action -in @('copy','move') -and [string]::IsNullOrWhiteSpace([string]$d.path2)) { $missing = 'path2' } }
      }
      if ($missing) {
        $invalidCount++
        & $log ("    invalid: action '{0}' requires {1}; not executed" -f $d.action, $missing)
        [void]$history.Add(("- invalid: action '{0}' was NOT executed because {1} was empty. Next turn MUST repeat the action WITH {1} filled, e.g. action={0} {1}=<value>. Never leave the field your action needs empty." -f $d.action, $missing))
        if ($invalidCount -ge 3) { throw "model repeatedly omitted required '$missing' for action '$($d.action)'" }
        continue
      }
      $invalidCount = 0

      if ($d.action -eq 'type') {
        $typeKey = "$title|$($d.text)"
        if ($lastTypedText -and $typeKey -eq $lastTypedKey) {
          $duplicateBlocked++
          & $log '    duplicate: this exact text was already typed and verified in this window; not executed'
          [void]$history.Add('- invalid: duplicate type of already-verified text; read the window back or finish')
          if ($duplicateBlocked -ge 2) { throw "stuck: model repeatedly tried to retype already-verified text '$($d.text)'" }
          continue
        }
      }

      # Cross-verb read loop: a model that alternates see/uia-text never trips
      # the exact-signature counter below, so count consecutive reads of any
      # kind. After 3, the answer is already on screen: force a finish turn.
      $isRead = $d.action -in @('see','window','uia-text','find','uia','file')
      if ($isRead) { $consecReads++ } else { $consecReads = 0 }
      if ($isRead -and $consecReads -ge 3) {
        if ($readNudges -lt 3) {
          $readNudges++
          $consecReads = 0
          $sameCount = 0
          & $log '    (3 reads in a row; forcing a finish turn)'
          [void]$history.Add('- invalid: you have already read the window 3 times in a row. STOP reading now. Finish with action=none, done=true, answer=<one sentence from what you just read>.')
          continue
        }
        throw "stuck: model repeated reads (see/window/uia-text/find) without acting or finishing"
      }
      $sig = "$($d.action)|$($d.word)|$($d.text)|$($d.key)|$($d.title)"
      if ($sig -eq $lastSig) { $sameCount++ } else { $lastSig = $sig; $sameCount = 1 }
      if ($sameCount -ge 3) {
        # A model that re-reads the same window three times usually already
        # HAS the answer on screen. Force a finish turn (the last read is
        # still in context) instead of failing the whole job.
        if ($d.action -in @('see','window','uia-text','find','file') -and $readNudges -lt 2) {
          $readNudges++
          $sameCount = 0
          if ($d.action -eq 'file') {
            & $log '    (same file action 3 times; forcing finish with last result)'
            [void]$history.Add("- invalid: you repeated the same file action 3 times. The result is already available. FINISH NOW with action=none, done=true, answer=<the result from the last action>.")
          } else {
            & $log '    (same read 3 times; forcing a finish turn)'
            [void]$history.Add('- invalid: you repeated the same read 3 times. STOP reading now. Finish with action=none, done=true, answer=<one sentence from what you just read>.')
          }
          continue
        }
        throw "stuck: model repeated action '$($d.action)' with the same arguments 3 times ($sig)"
      }

      # Brain shortcut: hands actions need a bound window. If the model asks
      # to type/keys/uia/close with none bound and the task names the window
      # ("titled X"), bind it by reading it now instead of burning a turn on
      # a refused '@' action.
      if (-not $workHwnd -and -not $title -and $d.action -in @('type','keys','uia','close')) {
        $tm2 = [regex]::Match([string]$meta.task, "(?i)(?:titled|called|named)\s+'?([^'\.,;]+)'?")
        if ($tm2.Success) {
          $bindTitle = $tm2.Groups[1].Value.Trim()
          $br = Invoke-SeeWindow $bindTitle
          if ($br.ok) {
            if ($br.out -match "title='([^']*)'") { $title = $Matches[1] } else { $title = $bindTitle }
            $hm2 = [regex]::Match([string]$br.out, 'hwnd=(0x[0-9A-Fa-f]+)')
            $workHwnd = if ($hm2.Success) { $hm2.Groups[1].Value } else { '' }
            & $log ("    (bound working window '{0}' hwnd={1} before {2})" -f $title, $workHwnd, $d.action)
            [void]$history.Add(("- window {0} => {1}" -f $bindTitle, (($br.out -split "`r?`n")[0])))
          }
        }
      }

      $r = $null
      $autoVerifiedText = ''
      # Once a handle is known, every verb targets that exact window. A title is
      # only a lookup hint and several live windows can share one.
      $target = if ($workHwnd) { "hwnd:$workHwnd" } else { '@' }
      switch ($d.action) {
        'see'       { $r = if ($workHwnd) { Invoke-SeeWindow $title $workHwnd } elseif ($title) { Invoke-SeeWindow $title } else { Invoke-Win @('see', '--screen') 30000 } }
        'window'    {
            $r = Invoke-SeeWindow $d.title
            if ($r.ok -and $r.out -match "title='([^']*)'") { $title = $Matches[1] } else { $title = $d.title }
            # Remember the handle: a bare title is refused for find and click.
            $hm = [regex]::Match([string]$r.out, 'hwnd=(0x[0-9A-Fa-f]+)')
            $workHwnd = if ($hm.Success) { $hm.Groups[1].Value } else { '' }
        }
        # Find and click stay inside the working window when one is known, by
        # handle when available. A screen-wide match can land in a user window.
        'find'      { $a = if ($workHwnd) { @('findtext', "hwnd:$workHwnd", $d.word) } elseif ($title) { @('findtext', '@', $d.word) } else { @('findtext', '--screen', $d.word) }; $r = Invoke-Win $a 30000 }
        'click'     { $a = if ($workHwnd) { @('findtext', "hwnd:$workHwnd", $d.word, '--click') } elseif ($title) { @('findtext', '@', $d.word, '--click') } else { @('findtext', '--screen', $d.word, '--click') }; if ($bgMode) { $a += '--bg' }; $r = Invoke-Win $a 30000 }
        'type'      {
            $a = @('type', $target, $d.text); if ($bgMode) { $a += '--bg' }; $r = Invoke-Win $a 30000
            # Eyes verify hands in the same turn: read the control text back
            # now (fast UIA, no OCR and no extra model turn) so the next turn
            # can finish instead of spending a step on a manual readback.
            if ($r.ok -and $r.out -match 'verified=yes') {
              $rb = Invoke-Win @('uia-text', $target) 30000
              if ($rb.ok) {
                $r.out += "`nreadback: " + (($rb.out -replace "`r?`n", ' ').Trim())
                if ($rb.out -match [regex]::Escape([string]$d.text)) { $autoVerifiedText = [string]$d.text }
              }
            }
        }
        'keys'      {
            $kc = ConvertTo-SendKeys ([string]$d.key)
            if ($kc) { $d.key = $kc }
            $kb = if ("$($d.key)" -match '(?i)\^s$|^\{F12\}$') { Get-WindowSnapshot } else { $null }
            $a = @('keys', $target, $d.key); if ($bgMode) { $a += '--bg' }; $r = Invoke-Win $a 30000
            # Ctrl+S often opens a Save As dialog as a new window. Bind it so the
            # next turn reads and fills the dialog instead of the old window.
            if ($kb -and $r.ok) {
              $nw = Get-NewWindow $kb 4000
              if ($nw -and $nw.hwnd -and $nw.hwnd -ne $workHwnd) {
                $workHwnd = $nw.hwnd; $title = $nw.title
                $r.out += " newwindow=$($nw.hwnd) title='$($nw.title)'"
                $screenDirty = $true
              }
            }
          }
        'wait'      { Start-Sleep -Milliseconds ([int]$(if ($d.ms) { $d.ms } else { 500 })); $r = @{ ok = $true; out = 'waited' } }
        'uia'       { $a = @('uia-click', $target, $d.word); if ($bgMode) { $a += '--bg' }; $r = Invoke-Win $a 30000 }
        'uia-text'  { $r = Invoke-Win @('uia-text', $target) 30000 }
        'launch'    {
            try {
              $before = Get-WindowSnapshot
              $lt = [string]$d.text
              $larg = if ($d.PSObject.Properties['_launch_arg']) { [string]$d._launch_arg } else { '' }
              if ($lt -match '^shell:AppsFolder\\') { $larg = $lt; $lt = 'explorer.exe' }
              if ($larg) { $p = Start-Process $lt -ArgumentList $larg -PassThru }
              else { $p = Start-Process $lt -PassThru }
              $r = @{ ok = $true; out = "launched $($d.text) pid=$($p.Id)" }
              $lw = Get-NewWindow $before 10000
              if (-not $lw) { $lw = Get-LaunchedWindow $p.Id 3000 }
              if ($lw) {
                $workHwnd = $lw.hwnd; $title = $lw.title
                $r.out += " window=$($lw.hwnd) title='$($lw.title)'"
              }
              # Single-instance apps (Notepad) hand the file to an existing
              # window whose pid differs from the launcher stub, which shows
              # up as a blank Untitled window. When launching a real file,
              # prefer the window actually titled with the file name.
              if (Test-Path $d.text) {
                $leaf = Split-Path $d.text -Leaf
                $cand = $null
                for ($pi = 0; $pi -lt 10 -and -not $cand; $pi++) {
                  $cand = @((Get-WindowSnapshot) | Where-Object { $_.title -like "*$leaf*" }) | Select-Object -First 1
                  if (-not $cand) { Start-Sleep -Milliseconds 300 }
                }
                if ($cand) {
                  $workHwnd = $cand.hwnd; $title = $cand.title
                  $r.out += " filewindow=$($cand.hwnd) title='$($cand.title)'"
                }
              }
            } catch { $r = @{ ok = $false; out = ''; err = "$_" } }
          }
        'close'     { $r = Invoke-Win @('close', $target) 30000 }
        'file'      {
            $fc = [string]$d.content
            if (-not $fc -and $d.text) { $fc = [string]$d.text }
            $r = Invoke-FileAction ([string]$d.file_action) ([string]$d.path) ([string]$d.path2) ([string]$d.pattern) $fc
        }
        default     { $r = @{ ok = $false; out = ''; err = "unknown action $($d.action)" } }
      }
      $res = if ($r.ok) { $r.out } else { 'ERR: ' + $r.err }
      $argtxt = if ($d.action -eq 'file') { ("{0} {1} {2}" -f $d.file_action, $d.path, $d.pattern).Trim() } else { (@($d.word, $d.text, $d.key, $d.title) | Where-Object { $_ }) -join ' ' }
      # The fresh screen is already in the next turn's context. Keeping whole
      # screen dumps in the history only bloats the prompt and slows the model,
      # so store the first line of a screen read and a short result for other
      # actions. A file result keeps more: it is the data the model must answer from.
      $histRes = $res
      if ($d.action -in @('see','window','uia-text')) { $histRes = ($res -split "`r?`n")[0] }
      $histMax = if ($d.action -eq 'file') { 700 } else { 240 }
      if ($histRes.Length -gt $histMax) { $histRes = $histRes.Substring(0, $histMax) + '...' }
      [void]$history.Add(("- {0} {1} => {2}" -f $d.action, $argtxt, ($histRes -replace "`r?`n", ' ')))
      if ($d.action -in @('see', 'window')) { $lastResultForCtx = '' }
      else {
        $lastResultForCtx = [string]$res
        if ($lastResultForCtx.Length -gt 1500) { $lastResultForCtx = $lastResultForCtx.Substring(0, 1500) + '...' }
      }
# After a successful file action, if the model doesn't finish, nudge it
      if ($d.action -eq 'file' -and $r.ok) {
        $fileNudges++
      } else { $fileNudges = 0 }
      if ($fileNudges -ge 2 -and $readNudges -lt 3) {
        $readNudges++
        $fileNudges = 0
        $sameCount = 0
        & $log '    (file action succeeded twice; forcing finish turn)'
        [void]$history.Add("- invalid: the file action succeeded. FINISH NOW with action=none, done=true, answer=<the result>.")
        continue
      }
      & $log ("    -> {0}" -f (($res -replace "`r?`n", ' ')))
      # Deterministic save pipeline: advance only on a successful action and
      # finish the moment the required file is on disk.
      if ($saveStageAct) {
        if ($r.ok) {
          if ($savePath) {
            for ($w = 0; $w -lt 8; $w++) {
              if (Test-Path -LiteralPath $savePath) { break }
              Start-Sleep -Milliseconds 250
            }
          }
          if ($savePath -and (Test-Path -LiteralPath $savePath)) {
            $finish = "Saved the text to '$savePath'."
            & $log "    (save plan complete: '$savePath' now exists on disk)"
            break
          }
          if ($saveStage -eq 1) {
            if ($title -match '(?i)\bsave\b|save as|另存') { $saveStage = 2 }
            else {
              $saveStage = 0
              [void]$history.Add("- invalid: ctrl+s did not open a Save As dialog. Open the save dialog and save as '$savePath'.")
            }
          } elseif ($saveStage -eq 2) { $saveStage = 3 }
          else {
            # Enter did not produce the file. If the dialog is still open let
            # the model see it and finish; otherwise stop the pipeline.
            if ($workHwnd -and $title -match '(?i)\bsave\b|save as|另存') { $saveStage = 2 }
            else { $saveStage = 0 }
          }
        } else {
          $saveStage = 0
        }
      }
      # A planned single-step file action: reads get one summary turn from the
      # model; every other file action already produced its own answer sentence.
      if ($d.action -eq 'file' -and $r.ok -and $plan.single -and $planUsed) {
        if ($plan.action -eq 'read') {
          $planDone = $true; $planResult = [string]$r.out
        } else {
          $finish = Get-FileAnswer $plan ([string]$r.out)
          & $log "    (file plan complete; answer from verified result)"
          break
        }
      }
      if ($d.action -eq 'type' -and $r.ok -and $r.out -match 'verified=yes') {
        $lastTypedText = [string]$d.text
        $lastTypedKey = "$title|$($d.text)"
        $verifiedText = ''
      }
      elseif ($d.action -in @('window','see','uia-text') -and $lastTypedText) {
        if ($res -match [regex]::Escape($lastTypedText)) {
          $verifiedText = $lastTypedText
        } else {
          # A named-window readback that does not contain the text is the one
          # case where typing the same text again is legitimate.
          $lastTypedText = ''
          $lastTypedKey = ''
          $verifiedText = ''
        }
      }
      if ($autoVerifiedText) { $verifiedText = $autoVerifiedText }
    }
    if (-not $finish) {
      if ($planDone -and $plan.action -eq 'read' -and $plan.single -and $planResult) {
        $finish = Get-FileAnswer $plan $planResult
        & $log '    (no summary turn left: finished with verified file content)'
      } else {
        throw "incomplete: no verified answer in $maxSteps step(s)"
      }
    }
    $meta.status = 'done'; $meta.result = $finish; $meta.finished = (Get-Date).ToString('o'); Write-Meta $meta
    (([ordered]@{ id = $id; status = 'done'; result = $finish; steps = $meta.steps }) | ConvertTo-Json) | Set-Content (Join-Path (JobDir $id) 'result.json') -Encoding UTF8
    & $log "[$id] DONE after $($meta.steps) step(s): $finish"
  }
  catch {
    $code = 1
    $meta.status = 'failed'; $meta.error = "$_"; $meta.finished = (Get-Date).ToString('o'); Write-Meta $meta
    (([ordered]@{ id = $id; status = 'failed'; error = "$_"; steps = $meta.steps }) | ConvertTo-Json) | Set-Content (Join-Path (JobDir $id) 'result.json') -Encoding UTF8
    & $log "[$id] FAILED: $_"
  }
  Stop-Session
  # child writes its own exit code (Start-Process -PassThru ExitCode is unreliable in PS 5.1)
  Set-Content -Path (Join-Path (JobDir $id) 'exit.code') -Value $code -Encoding ASCII
  return $code
}

function Wait-JobDone([string]$id, [int]$timeoutSec = 300) {
  $deadline = (Get-Date).AddSeconds($timeoutSec)
  while ((Get-Date) -lt $deadline) {
    try { $m = Read-Meta $id } catch { return }
    if (@('done','failed','stopped') -contains $m.status) {
      "id=$($m.id) status=$($m.status) result=$($m.result) error=$($m.error)"
      return
    }
    Start-Sleep -Milliseconds 500
  }
  "timeout waiting for $id"
}

function Start-Worker([string]$id) {
  # Quote both paths: the clone may live under a directory with spaces, and an
  # unquoted -File path makes the hidden worker exit before it can log anything.
  $argLine = '-NoProfile -ExecutionPolicy Bypass -File "{0}" _worker "{1}"' -f $PSCommandPath, $id
  $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -WindowStyle Hidden -PassThru
  $meta = Read-Meta $id; $meta.pid = $p.Id; $meta.status = 'running'; $meta.started = (Get-Date).ToString('o'); Write-Meta $meta
}

# ------------------------------------------------------------------ cli
function Get-Flags($rest, [string[]]$withValue) {
  $flags = @{}; $positional = @()
  for ($i = 0; $i -lt $rest.Count; $i++) {
    $a = [string]$rest[$i]
    if ($a -like '--*') {
      $key = $a.Substring(2)
      if ($withValue -contains $key -and ($i + 1) -lt $rest.Count) { $flags[$key] = [string]$rest[$i + 1]; $i++ }
      else { $flags[$key] = $true }
    } else { $positional += $a }
  }
  return @{ flags = $flags; pos = $positional }
}

$argv = @($args)
$cmd = if ($argv.Count -ge 1) { [string]$argv[0] } else { 'help' }
# NOTE: assign inside branches. `$rest = if (...) { @(...) }` unrolls a
# one-element array to a bare string, so $rest[0] would be a single char.
$rest = @()
if ($argv.Count -ge 2) { $rest = @($argv[1..($argv.Count - 1)]) }

switch ($cmd) {
  'run' {
    $parsed = Get-Flags $rest @('model', 'max-steps', 'name', 'engine')
    $task = ($parsed.pos -join ' ').Trim()
    if (-not $task) { Fail 'Give a task: agent.ps1 run "open notepad and type hello"' }
    $bg = $parsed.flags.ContainsKey('bg') -or ($parsed.flags.ContainsKey('background'))
    $model = $parsed.flags['model']; $name = $parsed.flags['name']; $ms = $parsed.flags['max-steps']
    $meta = New-Job $task $(if ($bg) { 'background' } else { 'foreground' }) '' $name
    if ($bg) { $meta | Add-Member -NotePropertyName bg -NotePropertyValue $true -Force }
    if ($model) { $meta | Add-Member -NotePropertyName model -NotePropertyValue $model -Force }
    if ($parsed.flags['engine']) { $meta | Add-Member -NotePropertyName engine -NotePropertyValue $parsed.flags['engine'] -Force }
    if ($ms) { $meta | Add-Member -NotePropertyName maxSteps -NotePropertyValue ([int]$ms) -Force }
    Write-Meta $meta
    if ($bg) {
      Start-Worker $meta.id
      Say "started $($meta.id) in background (pid $(Read-Meta $meta.id | ForEach-Object { $_.pid }))"
      Say "  agent.ps1 status $($meta.id)   |   agent.ps1 logs $($meta.id)   |   agent.ps1 stop $($meta.id)"
      break
    }
    # A failed job must fail the caller too, so a script can tell the difference.
    $code = Invoke-AgentWorker $meta.id
    if ($code) { exit $code }
  }
  'sub' {
    $parsed = Get-Flags $rest @('model', 'max-steps', 'engine')
    $tasks = @($parsed.pos)
    if ($tasks.Count -eq 0) { Fail 'Give one or more tasks: agent.ps1 sub "task a" "task b" --parallel' }
    $bg = $parsed.flags.ContainsKey('bg')
    $parallel = $parsed.flags.ContainsKey('parallel')
    $ids = @(); $failed = $false
    foreach ($t in $tasks) {
      $meta = New-Job $t 'subagent' '' $null
      if ($parsed.flags['model']) { $meta | Add-Member -NotePropertyName model -NotePropertyValue $parsed.flags['model'] -Force }
      if ($parsed.flags['engine']) { $meta | Add-Member -NotePropertyName engine -NotePropertyValue $parsed.flags['engine'] -Force }
      if ($parsed.flags['max-steps']) { $meta | Add-Member -NotePropertyName maxSteps -NotePropertyValue ([int]$parsed.flags['max-steps']) -Force }
      if ($bg) { $meta | Add-Member -NotePropertyName bg -NotePropertyValue $true -Force }
      Write-Meta $meta
      $ids += $meta.id
      if ($bg -or $parallel) { Start-Worker $meta.id }
      else { $c = Invoke-AgentWorker $meta.id; if ($c) { $failed = $true } }
    }
    Say ("subagents: " + ($ids -join ', '))
    if ($parallel -and -not $bg) {
      foreach ($id in $ids) {
        $r = Wait-JobDone $id 1200
        Say $r
        if ($r -notmatch 'status=done') { $failed = $true }
      }
    }
    if ($failed) { exit 1 }
  }
  'list' {
    if (-not (Test-Path $script:JobsRoot)) { Say 'no jobs yet'; break }
    Get-ChildItem $script:JobsRoot -Directory | Sort-Object Name -Descending | ForEach-Object {
      try { $m = Read-Meta $_.Name; "{0}  {1,-10}  steps={2,-3}  {3}" -f $m.id, $m.status, $m.steps, $m.task } catch {}
    }
  }
  'status' {
    $id = $rest[0]; if (-not $id) { Fail 'Give a job id: agent.ps1 status <id>' }
    $m = Read-Meta $id
    "id     : $($m.id)"; "status : $($m.status)"; "mode   : $($m.mode)"; "pid    : $($m.pid)"
    "task   : $($m.task)"; "steps  : $($m.steps)"; "result : $($m.result)"; "error  : $($m.error)"
    $log = Join-Path (JobDir $id) 'log.txt'
    if (Test-Path $log) { "--- tail ---"; Get-Content $log -Tail 8 }
  }
  'logs' {
    $parsed = Get-Flags $rest @('tail')
    $id = $parsed.pos[0]; if (-not $id) { Fail 'Give a job id: agent.ps1 logs <id>' }
    $n = if ($parsed.flags['tail']) { [int]$parsed.flags['tail'] } else { 40 }
    $log = Join-Path (JobDir $id) 'log.txt'
    if (-not (Test-Path $log)) { Say 'no log yet'; break }
    Get-Content $log -Tail $n
  }
  'wait' {
    $parsed = Get-Flags $rest @('timeout')
    $id = $parsed.pos[0]; if (-not $id) { Fail 'Give a job id: agent.ps1 wait <id>' }
    $sec = if ($parsed.flags['timeout']) { [int]$parsed.flags['timeout'] } else { 300 }
    Wait-JobDone $id $sec
  }
  'models' {
    # Every local model this PC can drive: Ollama tags and Kilo's own server.
    $n = 0
    try {
      $list = Invoke-RestMethod -Method Get -Uri "$script:Ollama/api/tags" -TimeoutSec 10
      Say 'Ollama:'
      foreach ($m in $list.models) { Say ("  {0,-38} {1,6:N1} GB" -f $m.name, ($m.size / 1GB)); $n++ }
    } catch { Say 'Ollama: not reachable' }
    $ep = Get-KiloEndpoint
    if ($ep) {
      try {
        $km = Invoke-RestMethod "$($ep.base)/v1/models" -Headers $ep.hdr -TimeoutSec 10
        Say 'Kilo local model server:'
        foreach ($m in $km.data) { Say ("  {0,-38} {1}" -f $m.id, $m.status.value); $n++ }
      } catch { Say "Kilo: $($_.Exception.Message)" }
    } else {
      Say 'Kilo local model server: not running'
    }
    Say "total: $n"
  }
  'check' {
    # Drive Vidact with one model, or with every local model, and say pass or fail.
    $parsed = Get-Flags $rest @('model', 'task', 'max-steps', 'engine')
    $task = $parsed.flags['task']
    if (-not $task) { $task = 'Read the active window and say its title in one sentence.' }
    $ms = if ($parsed.flags['max-steps']) { [int]$parsed.flags['max-steps'] } else { 5 }
    if ($parsed.flags['model']) {
      $models = @($parsed.flags['model'])
    } elseif ($parsed.flags['engine'] -eq 'kilo') {
      $ep = Get-KiloEndpoint
      if (-not $ep) { Fail 'Kilo is not running a local model server.' }
      $models = @((Invoke-RestMethod "$($ep.base)/v1/models" -Headers $ep.hdr -TimeoutSec 10).data | ForEach-Object { $_.id })
    } else {
      $list = Invoke-RestMethod -Method Get -Uri "$script:Ollama/api/tags" -TimeoutSec 10
      $models = @($list.models | ForEach-Object { $_.name })
    }
    $pass = 0; $fail = 0
    foreach ($m in $models) {
      $meta = New-Job $task 'check' '' $null
      $meta | Add-Member -NotePropertyName model -NotePropertyValue $m -Force
      if ($parsed.flags['engine']) { $meta | Add-Member -NotePropertyName engine -NotePropertyValue $parsed.flags['engine'] -Force }
      $meta | Add-Member -NotePropertyName maxSteps -NotePropertyValue $ms -Force
      Write-Meta $meta
      [void](Invoke-AgentWorker $meta.id)
      $meta = Read-Meta $meta.id
      $ok = ($meta.status -eq 'done' -and $meta.result)
      if ($ok) { $pass++ } else { $fail++ }
      $why = if ($ok) { $meta.result } else { $meta.error }
      Say ("{0} {1} steps={2} {3}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $m, $meta.steps, $why)
    }
    Say ("models: {0} pass: {1} fail: {2}" -f $models.Count, $pass, $fail)
    if ($fail -gt 0) { exit 1 }
  }
  'stop' {
    $id = $rest[0]; if (-not $id) { Fail 'Give a job id: agent.ps1 stop <id>' }
    $m = Read-Meta $id
    if ($m.pid) { try { Stop-Process -Id $m.pid -Force -ErrorAction SilentlyContinue } catch {} }
    $m.status = 'stopped'; $m.finished = (Get-Date).ToString('o'); Write-Meta $m
    Say "stopped $id"
  }
  '_worker' { $c = Invoke-AgentWorker $rest[0]; exit $c }
  default {
    Say 'Vidact agent runner'
    Say '  agent.ps1 run "<task>" [--bg|--fg] [--model M] [--max-steps N]   run an agent (foreground or background)'
    Say '  agent.ps1 sub "<t1>" "<t2>" [--parallel] [--bg]                 run subagents'
    Say '  agent.ps1 list | status <id> | logs <id> | wait <id> | stop <id>'
  }
}
