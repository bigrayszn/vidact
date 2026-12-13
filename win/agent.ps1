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

  Jobs live in %LOCALAPPDATA%\Vidact\jobs\<id>\  (meta.json, log.txt, result.json)
  Override the toolkit with VIDACT_PS1, the model with VIDACT_MODEL.
#>

$ErrorActionPreference = 'Stop'
Set-StrictMode -Off
$script:WinPs1 = if ($env:VIDACT_PS1) { $env:VIDACT_PS1 } else { Join-Path $PSScriptRoot 'win.ps1' }
$script:JobsRoot = Join-Path $env:LOCALAPPDATA 'Vidact\jobs'
$script:DefaultModel = if ($env:VIDACT_MODEL) { $env:VIDACT_MODEL } else { 'huihui_ai/qwen3-abliterated:8b' }
$script:Ollama = if ($env:OLLAMA_HOST) { $env:OLLAMA_HOST.TrimEnd('/') } else { 'http://127.0.0.1:11434' }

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
  # Skip the banner and any start-up text.
  while ($true) {
    $l = $script:Session.StandardOutput.ReadLine()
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
  while ($true) {
    $l = $script:Session.StandardOutput.ReadLine()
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
function Get-ScreenContext([string]$title, [int]$MaxLines = 45) {
  $args = if ($title) { @('see', $title) } else { @('see', '--screen') }
  $r = Invoke-Win $args 30000
  if (-not $r.ok) { return "SCREEN: (unavailable: $($r.err))" }
  $lines = @($r.out -split "`r?`n")
  if ($lines.Count -gt $MaxLines) { $lines = $lines[0..($MaxLines - 1)] }
  return ($lines -join "`n")
}

function Invoke-Model([string]$model, [string]$system, [string]$user) {
  $schema = @{
    type = 'object'
    properties = @{
      thought = @{ type = 'string' }
      done = @{ type = 'boolean' }
      action = @{ type = 'string'; enum = @('see','window','find','click','type','keys','wait','uia','uia-text','launch','close','none') }
      text = @{ type = 'string' }
      word = @{ type = 'string' }
      key = @{ type = 'string' }
      title = @{ type = 'string' }
      ms = @{ type = 'integer' }
    }
    required = @('thought','done','action')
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
    options = @{ temperature = 0; num_ctx = 8192; num_predict = 320 }
    keep_alive = -1
  } | ConvertTo-Json -Depth 12
  $resp = Invoke-RestMethod -Method Post -Uri "$script:Ollama/api/chat" -ContentType 'application/json' -Body $body -TimeoutSec 180
  $txt = [string]$resp.message.content
  $txt = ($txt -replace '^```(json)?', '' -replace '```$', '').Trim()
  try { return $txt | ConvertFrom-Json } catch { return [pscustomobject]@{ thought = "unparseable: $txt"; done = $false; action = 'none' } }
}

function Get-SystemPrompt {
  @"
You are Vidact, an agent with real eyes and hands on a Windows PC.
Each turn you see the screen as OCR lines, each prefixed [x,y] = screen pixel of the first word.
Call exactly one action per turn, then look again. Prefer text actions; never guess pixels.

Actions (action field):
  see             - read the whole screen (no args)
  window          - read one window and make it the working window; set title
  find            - find where a phrase is; set word (returns coordinates). Does not click.
  click           - click a phrase with the real mouse; set word
  type            - type text into the working window; set text
  keys            - press a key combo in the working window; set key e.g. ctrl+s or enter
  wait            - pause; set ms
  uia             - press a control by name in the working window; set word
  uia-text        - read the control text of the working window
  launch          - start an app or open a path/URL; set text
  close           - close the working window
  none            - nothing useful to do this turn

The working window is the last one you read with 'window', 'see', 'find' or 'click'.
Do that first, then type, keys, uia and close land in it.
Set done=true only when the task is verified complete (you saw the result on screen).
Be literal: open the thing, click the thing, type the thing, then confirm with see.
"@
}

# ------------------------------------------------------------------ worker
function Invoke-AgentWorker([string]$id) {
  try { $meta = Read-Meta $id } catch { Write-Host "no such job: $id"; return 1 }
  $meta.status = 'running'; $meta.pid = $PID; $meta.started = (Get-Date).ToString('o'); Write-Meta $meta
  $log = { param($t) Log $id $t; Say $t }
  $code = 0
  try {
    & $log "[$id] task: $($meta.task)"
    $model = if ($meta.model) { $meta.model } else { $script:DefaultModel }
    $maxSteps = if ($meta.maxSteps) { [int]$meta.maxSteps } else { 12 }
    # Background jobs deliver type/keys/click through win.ps1 --bg (posted
    # messages): the worker is hidden AND the target windows are never focused.
    $bgMode = ($meta.mode -eq 'background') -or ($meta.bg -eq $true)
    $system = Get-SystemPrompt
    $history = New-Object System.Collections.ArrayList
    $title = ''
    $finish = $null
    for ($step = 1; $step -le $maxSteps; $step++) {
      $screen = Get-ScreenContext $title
      $ctx = "TASK: $($meta.task)`n`nSCREEN:`n$screen`n`nRECENT ACTIONS:`n" + (($history | Select-Object -Last 5) -join "`n")
      $d = Invoke-Model $model $system $ctx
      $meta.steps = $step; Write-Meta $meta
      & $log ("[{0}] step {1}: {2} {3}" -f $id, $step, $d.action, $(if ($d.done) { '(done)' } else { '' }))
      & $log ("    thought: {0}" -f $d.thought)
      if ($d.done -or $d.action -eq 'none') { $finish = $d.thought; break }

      $r = $null
      switch ($d.action) {
        'see'       { $r = Invoke-Win @('see', '--screen') 30000 }
        'window'    { $title = $d.title; $r = Invoke-Win @('see', $d.title) 30000 }
        'find'      { $r = Invoke-Win @('findtext', '--screen', $d.word) 30000 }
        'click'     { $a = @('findtext', '--screen', $d.word, '--click'); if ($bgMode) { $a += '--bg' }; $r = Invoke-Win $a 30000 }
        'type'      { $a = @('type', '@', $d.text); if ($bgMode) { $a += '--bg' }; $r = Invoke-Win $a 30000 }
        'keys'      { $a = @('keys', '@', $d.key); if ($bgMode) { $a += '--bg' }; $r = Invoke-Win $a 30000 }
        'wait'      { Start-Sleep -Milliseconds ([int]$(if ($d.ms) { $d.ms } else { 500 })); $r = @{ ok = $true; out = 'waited' } }
        'uia'       { $r = Invoke-Win @('uia-click', '@', $d.word) 30000 }
        'uia-text'  { $r = Invoke-Win @('uia-text', '@') 30000 }
        'launch'    { try { Start-Process $d.text; $r = @{ ok = $true; out = "launched $($d.text)" } } catch { $r = @{ ok = $false; out = ''; err = "$_" } } }
        'close'     { $r = Invoke-Win @('close', '@') 30000 }
        default     { $r = @{ ok = $false; out = ''; err = "unknown action $($d.action)" } }
      }
      $res = if ($r.ok) { $r.out } else { 'ERR: ' + $r.err }
      $argtxt = (@($d.word, $d.text, $d.key, $d.title) | Where-Object { $_ }) -join ' '
      [void]$history.Add(("- {0} {1} => {2}" -f $d.action, $argtxt, ($res -replace "`r?`n", ' ')))
      & $log ("    -> {0}" -f (($res -replace "`r?`n", ' ')))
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
  $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '_worker', ('"' + $id + '"'))
  $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -WindowStyle Hidden -PassThru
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
    $parsed = Get-Flags $rest @('model', 'max-steps', 'name')
    $task = ($parsed.pos -join ' ').Trim()
    if (-not $task) { Fail 'Give a task: agent.ps1 run "open notepad and type hello"' }
    $bg = $parsed.flags.ContainsKey('bg') -or ($parsed.flags.ContainsKey('background'))
    $model = $parsed.flags['model']; $name = $parsed.flags['name']; $ms = $parsed.flags['max-steps']
    $meta = New-Job $task $(if ($bg) { 'background' } else { 'foreground' }) '' $name
    if ($bg) { $meta | Add-Member -NotePropertyName bg -NotePropertyValue $true -Force }
    if ($model) { $meta | Add-Member -NotePropertyName model -NotePropertyValue $model -Force }
    if ($ms) { $meta | Add-Member -NotePropertyName maxSteps -NotePropertyValue ([int]$ms) -Force }
    Write-Meta $meta
    if ($bg) {
      Start-Worker $meta.id
      Say "started $($meta.id) in background (pid $(Read-Meta $meta.id | ForEach-Object { $_.pid }))"
      Say "  agent.ps1 status $($meta.id)   |   agent.ps1 logs $($meta.id)   |   agent.ps1 stop $($meta.id)"
      break
    }
    Invoke-AgentWorker $meta.id | Out-Null
  }
  'sub' {
    $parsed = Get-Flags $rest @('model', 'max-steps')
    $tasks = @($parsed.pos)
    if ($tasks.Count -eq 0) { Fail 'Give one or more tasks: agent.ps1 sub "task a" "task b" --parallel' }
    $bg = $parsed.flags.ContainsKey('bg')
    $parallel = $parsed.flags.ContainsKey('parallel')
    $ids = @()
    foreach ($t in $tasks) {
      $meta = New-Job $t 'subagent' '' $null
      if ($parsed.flags['model']) { $meta | Add-Member -NotePropertyName model -NotePropertyValue $parsed.flags['model'] -Force }
      if ($parsed.flags['max-steps']) { $meta | Add-Member -NotePropertyName maxSteps -NotePropertyValue ([int]$parsed.flags['max-steps']) -Force }
      if ($bg) { $meta | Add-Member -NotePropertyName bg -NotePropertyValue $true -Force }
      Write-Meta $meta
      $ids += $meta.id
      if ($bg -or $parallel) { Start-Worker $meta.id }
      else { Invoke-AgentWorker $meta.id | Out-Null }
    }
    Say ("subagents: " + ($ids -join ', '))
    if ($parallel -and -not $bg) {
      foreach ($id in $ids) { Wait-JobDone $id 1200 }
    }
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
