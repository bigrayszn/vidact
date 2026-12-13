# jobs.ps1 - run deterministic multi-step Vidact jobs (verb steps, no model),
# with optional subagents. This complements agent.ps1 (the model-driven
# agent loop): jobs.ps1 executes an exact JSON program and verifies every
# step against its evidence line.
#
# Foreground:  powershell -File jobs.ps1 -Tasks job.json -Mode foreground
# Background:  powershell -File jobs.ps1 -Tasks job.json -Mode background
#   Returns immediately with a job id; the work runs hidden and never takes
#   focus. Poll it with -Wait / -Status / -Log, stop it with -Stop.
#
# Job file (JSON): { "name": "nightly", "mode": "background", "steps": [ ... ] }
#   Step forms:
#     { "verb": "type", "args": ["hwnd:0x123", "hello"], "mode": "background" }
#     { "verb": "findtext", "args": ["Notepad", "Save", "--click"], "expect": "click=" }
#     { "run": "see Notepad" }                           (same, as one line)
#     { "do": "wait", "seconds": 2 }
#     { "agent":  { "name": "sub", "steps": [ ... ] } }  (one subagent)
#     { "agents": [ {...}, {...} ], "parallel": true }   (parallel subagents)
#   A top-level JSON array is treated as the steps list.
#
# Modes: a job-level "mode" is the default for every step; a step's own "mode"
# ("foreground" | "background") overrides it. Background steps pass --bg to
# win.ps1, so they post input instead of taking focus. Foreground steps use
# the classic focus/SendInput/cursor verbs and block the caller.
#
# Job control:
#   jobs.ps1 -ListJobs
#   jobs.ps1 -Status <jobid>
#   jobs.ps1 -Log <jobid> [-Tail 50]
#   jobs.ps1 -Wait <jobid> [-TimeoutSec 600]
#   jobs.ps1 -Stop <jobid>
# Jobs live in %TEMP%\vidact-jobs\<jobid>\ (log.txt, result.json, meta.json).

param(
    [string]$Tasks,
    [ValidateSet('foreground', 'background')][string]$Mode,
    [switch]$Worker,
    [string]$JobId,
    [int]$Depth = 0,
    [switch]$ListJobs,
    [string]$Status,
    [string]$Log,
    [int]$Tail = 50,
    [string]$Wait,
    [int]$TimeoutSec = 600,
    [string]$Stop
)

$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path $here 'win.ps1'
$jobsRoot = Join-Path $env:TEMP 'vidact-jobs'
$bgVerbs = @('type', 'keys', 'click', 'findtext')
$summaryVerbs = @('see', 'uia', 'ocr')

function Log-Line {
    param([string]$Text)
    # Progress lines must bypass the pipeline: callers capture function
    # return values, and Write-Output inside a function would be swallowed
    # into that capture instead of reaching the console/job log.
    [System.Console]::Out.WriteLine($Text)
}

function Join-ArgLine {
    param([string[]]$ArgList)
    # Start-Process joins an ArgumentList array with plain spaces, breaking
    # paths/text that contain spaces. Quote anything that needs it.
    (($ArgList | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' ')
}

function New-JobId {
    return ((Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
}

function Get-JobDir {
    param([string]$Id)
    return (Join-Path $jobsRoot $Id)
}

function Write-JsonFile {
    param([string]$Path, $Obj)
    $json = $Obj | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-JsonFile {
    param([string]$Path)
    return ([System.IO.File]::ReadAllText($Path) | ConvertFrom-Json)
}

function Get-Prop {
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $null }
    $p = $Obj.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

function Split-Line {
    param([string]$Line)
    $parts = New-Object System.Collections.ArrayList
    $cur = ''
    $inQuotes = $false
    foreach ($ch in $Line.ToCharArray()) {
        if ($ch -eq '"') { $inQuotes = -not $inQuotes; continue }
        if (-not $inQuotes -and ($ch -eq ' ' -or $ch -eq "`t")) {
            if ($cur.Length -gt 0) { [void]$parts.Add($cur); $cur = '' }
            continue
        }
        $cur += $ch
    }
    if ($cur.Length -gt 0) { [void]$parts.Add($cur) }
    return @($parts)
}

function Normalize-Tasks {
    param($Parsed)
    if ($Parsed -is [System.Array]) {
        return @{ steps = @($Parsed); name = $null; mode = $null }
    }
    $stepsProp = Get-Prop $Parsed 'steps'
    if ($null -ne $stepsProp) {
        return @{ steps = @($stepsProp); name = (Get-Prop $Parsed 'name'); mode = (Get-Prop $Parsed 'mode') }
    }
    return @{ steps = @($Parsed); name = (Get-Prop $Parsed 'name'); mode = (Get-Prop $Parsed 'mode') }
}

function Read-TasksFile {
    param([string]$Path)
    return (Normalize-Tasks (Read-JsonFile $Path))
}

function Start-AgentWorker {
    param([string]$TasksFile, [string]$StepMode, [string]$Id, [int]$SubDepth, [string]$OutLog, [string]$ErrLog)
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath,
        '-Tasks', $TasksFile, '-Mode', $StepMode, '-Worker', '-JobId', $Id, '-Depth', [string]$SubDepth)
    $p = Start-Process powershell.exe -WindowStyle Hidden -PassThru `
        -RedirectStandardOutput $OutLog -RedirectStandardError $ErrLog `
        -ArgumentList (Join-ArgLine $args)
    return $p
}

function Wait-JobProcess {
    param($Proc, [string]$Dir)
    while (-not $Proc.HasExited) { Start-Sleep -Milliseconds 400 }
    $resultPath = Join-Path $Dir 'result.json'
    if (Test-Path -LiteralPath $resultPath) {
        try { return (Read-JsonFile $resultPath) } catch { return $null }
    }
    return $null
}

function Invoke-Subagent {
    param($Sub, [string]$DefaultMode, [int]$SubDepth)
    # $Sub: a normalized tasks object, or a path to a tasks file.
    $subId = New-JobId
    $subDir = Get-JobDir $subId
    New-Item -ItemType Directory -Force -Path $subDir | Out-Null
    if ($Sub -is [string]) {
        $tasksFile = $Sub
        $subNorm = Read-TasksFile $Sub
    } else {
        $subNorm = Normalize-Tasks $Sub
        $tasksFile = Join-Path $subDir 'tasks.json'
        Write-JsonFile $tasksFile ([pscustomobject]@{ name = $subNorm.name; mode = $subNorm.mode; steps = $subNorm.steps })
    }
    $subMode = $subNorm.mode
    if ($subMode -notin @('foreground', 'background')) { $subMode = $DefaultMode }
    $outLog = Join-Path $subDir 'log.txt'
    $errLog = Join-Path $subDir 'err.txt'
    $proc = Start-AgentWorker -TasksFile $tasksFile -StepMode $subMode -Id $subId -SubDepth $SubDepth -OutLog $outLog -ErrLog $errLog
    $result = Wait-JobProcess $proc $subDir
    $status = if ($result) { [string]$result.status } else { 'failed' }
    return @{
        job    = $subId
        name   = $subNorm.name
        ok     = ($status -eq 'done')
        status = $status
        evidence = "subagent job=$subId status=$status log=$outLog"
    }
}

function Invoke-WinVerb {
    param([string[]]$VerbArgs)
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @VerbArgs 2>&1 | ForEach-Object { [string]$_ }
    $code = $LASTEXITCODE
    $lines = @($out | Where-Object { $_ -and $_.Trim().Length -gt 0 })
    return @{ code = $code; lines = $lines }
}

function Invoke-OneStep {
    param($Step, [string]$JobMode, [int]$StepDepth, [int]$Index)

    $agents = Get-Prop $Step 'agents'
    if ($null -ne $agents) {
        if ($StepDepth -ge 3) {
            return @{ index = $Index; kind = 'agents'; ok = $false; evidence = 'depth_exceeded (max subagent depth 3)' }
        }
        $parallel = [bool](Get-Prop $Step 'parallel')
        $mode = Get-Prop $Step 'mode'
        if ($mode -notin @('foreground', 'background')) { $mode = $JobMode }
        $subs = @()
        if ($parallel) {
            # Start every subagent first, then wait: they run at the same time.
            $running = New-Object System.Collections.ArrayList
            foreach ($sub in @($agents)) {
                $subId = New-JobId
                $subDir = Get-JobDir $subId
                New-Item -ItemType Directory -Force -Path $subDir | Out-Null
                if ($sub -is [string]) {
                    $tasksFile = $sub
                    $subNorm = Read-TasksFile $sub
                } else {
                    $subNorm = Normalize-Tasks $sub
                    $tasksFile = Join-Path $subDir 'tasks.json'
                    Write-JsonFile $tasksFile ([pscustomobject]@{ name = $subNorm.name; mode = $subNorm.mode; steps = $subNorm.steps })
                }
                $subMode = $subNorm.mode
                if ($subMode -notin @('foreground', 'background')) { $subMode = $mode }
                $outLog = Join-Path $subDir 'log.txt'
                $proc = Start-AgentWorker -TasksFile $tasksFile -StepMode $subMode -Id $subId -SubDepth ($StepDepth + 1) -OutLog $outLog -ErrLog (Join-Path $subDir 'err.txt')
                [void]$running.Add(@{ job = $subId; name = $subNorm.name; proc = $proc; dir = $subDir; log = $outLog })
            }
            $allOk = $true
            $parts = New-Object System.Collections.ArrayList
            foreach ($r in $running) {
                $result = Wait-JobProcess $r.proc $r.dir
                $st = if ($result) { [string]$result.status } else { 'failed' }
                if ($st -ne 'done') { $allOk = $false }
                $label = if ($r.name) { $r.name } else { $r.job }
                [void]$parts.Add("$label`:$st (job=$($r.job) log=$($r.log))")
            }
            return @{ index = $Index; kind = 'agents'; name = (Get-Prop $Step 'name'); mode = $mode; ok = $allOk; evidence = ($parts -join ' ') }
        }
        $allOk = $true
        $parts = New-Object System.Collections.ArrayList
        foreach ($sub in @($agents)) {
            $one = Invoke-Subagent $sub $mode ($StepDepth + 1)
            if (-not $one.ok) { $allOk = $false }
            [void]$parts.Add($one.evidence)
        }
        return @{ index = $Index; kind = 'agents'; name = (Get-Prop $Step 'name'); mode = $mode; ok = $allOk; evidence = ($parts -join ' ') }
    }

    $agentObj = Get-Prop $Step 'agent'
    if ($null -eq $agentObj) { $agentObj = Get-Prop $Step 'subagent' }
    if ($null -eq $agentObj) { $agentObj = Get-Prop $Step 'tasks' }
    if ($null -ne $agentObj) {
        if ($StepDepth -ge 3) {
            return @{ index = $Index; kind = 'subagent'; ok = $false; evidence = 'depth_exceeded (max subagent depth 3)' }
        }
        $mode = Get-Prop $Step 'mode'
        if ($mode -notin @('foreground', 'background')) { $mode = $JobMode }
        $one = Invoke-Subagent $agentObj $mode ($StepDepth + 1)
        return @{ index = $Index; kind = 'subagent'; name = $one.name; mode = $mode; ok = $one.ok; evidence = $one.evidence }
    }

    $do = Get-Prop $Step 'do'
    if ($do -eq 'wait') {
        $seconds = Get-Prop $Step 'seconds'
        if (-not $seconds) { $seconds = 1 }
        Start-Sleep -Seconds ([double]$seconds)
        return @{ index = $Index; kind = 'wait'; ok = $true; evidence = "waited=$seconds" }
    }

    $verb = Get-Prop $Step 'verb'
    $verbArgs = @()
    if ($verb) {
        $verbArgs = @([string]$verb)
    } else {
        $runLine = Get-Prop $Step 'run'
        if (-not $runLine) {
            return @{ index = $Index; kind = 'verb'; ok = $false; evidence = 'bad_step (no verb, run, agent, agents or do)' }
        }
        $verbArgs = @(Split-Line ([string]$runLine))
        $verb = $verbArgs[0]
    }
    $rawArgs = Get-Prop $Step 'args'
    if ($null -ne $rawArgs) {
        foreach ($a in @($rawArgs)) { $verbArgs += [string]$a }
    }

    $stepMode = Get-Prop $Step 'mode'
    if ($stepMode -notin @('foreground', 'background')) { $stepMode = $JobMode }
    if ($stepMode -eq 'background') {
        if ($verb -in $bgVerbs -and ($verbArgs -notcontains '--bg')) { $verbArgs += '--bg' }
        if ($verb -eq 'see' -and ($verbArgs -notcontains '--behind')) { $verbArgs += '--behind' }
    }

    $res = Invoke-WinVerb $verbArgs
    $lines = $res.lines
    if ($lines.Count -eq 0) {
        $evidence = "no output (exit=$($res.code))"
    } elseif ($verb -in $summaryVerbs) {
        $evidence = $lines[0]
    } else {
        $evidence = $lines[$lines.Count - 1]
    }
    $ok = ($res.code -eq 0)
    if ($ok) {
        $expect = Get-Prop $Step 'expect'
        if ($expect) {
            $ok = ($evidence -match [string]$expect)
        } else {
            $joined = ($lines -join "`n")
            if ($joined -match '=(failed|refused|blocked|outside|differs|small|empty|sent|delivered)\b' -or $joined -match 'effect=none' -or $joined -match 'verified=no') {
                $ok = $false
            }
        }
    }
    return @{ index = $Index; kind = 'verb'; verb = [string]$verb; mode = $stepMode; ok = $ok; evidence = $evidence }
}

function Invoke-JobSteps {
    param($Steps, [string]$JobMode, [int]$StepDepth)
    $records = New-Object System.Collections.ArrayList
    $allOk = $true
    $i = 0
    foreach ($step in @($Steps)) {
        $i++
        $rec = Invoke-OneStep $step $JobMode $StepDepth $i
        [void]$records.Add($rec)
        $label = if ($rec.verb) { $rec.verb } elseif ($rec.name) { $rec.name } else { $rec.kind }
        Log-Line ("[$i] $label mode=$($rec.mode) ok=$($rec.ok) $($rec.evidence)")
        if (-not $rec.ok) { $allOk = $false }
    }
    return @{ ok = $allOk; records = $records }
}

function Invoke-AgentJob {
    param([string]$TasksFile, [string]$RequestedMode, [string]$Id, [int]$StepDepth)
    $norm = Read-TasksFile $TasksFile
    $effectiveMode = $RequestedMode
    if ($effectiveMode -notin @('foreground', 'background')) { $effectiveMode = $norm.mode }
    if ($effectiveMode -notin @('foreground', 'background')) { $effectiveMode = 'foreground' }
    $name = $norm.name
    if (-not $name) { $name = [System.IO.Path]::GetFileNameWithoutExtension($TasksFile) }
    $dir = Get-JobDir $Id
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $started = (Get-Date).ToUniversalTime().ToString('o')
    $meta = [pscustomobject]@{
        job = $Id; name = $name; mode = $effectiveMode; status = 'running'
        pid = $PID; depth = $StepDepth; started = $started
        dir = $dir; tasks = $TasksFile
    }
    Write-JsonFile (Join-Path $dir 'meta.json') $meta
    Log-Line "agent=start job=$Id name=$name mode=$effectiveMode steps=$(@($norm.steps).Count) pid=$PID"
    $run = Invoke-JobSteps $norm.steps $effectiveMode $StepDepth
    $status = if ($run.ok) { 'done' } else { 'failed' }
    $finished = (Get-Date).ToUniversalTime().ToString('o')
    $result = [pscustomobject]@{
        job = $Id; name = $name; mode = $effectiveMode; status = $status
        started = $started; finished = $finished; steps = @($run.records)
    }
    Write-JsonFile (Join-Path $dir 'result.json') $result
    $meta.status = $status
    $meta | Add-Member -NotePropertyName finished -NotePropertyValue $finished -Force
    Write-JsonFile (Join-Path $dir 'meta.json') $meta
    Log-Line "agent_result job=$Id status=$status dir=$dir"
    return $status
}

function Show-JobStatus {
    param([string]$Id)
    if (-not $Id) {
        if (-not (Test-Path -LiteralPath $jobsRoot)) { Write-Output 'jobs=0'; return }
        $dirs = @(Get-ChildItem -LiteralPath $jobsRoot -Directory | Sort-Object LastWriteTime -Descending)
        foreach ($d in $dirs) {
            $metaPath = Join-Path $d.FullName 'meta.json'
            if (Test-Path -LiteralPath $metaPath) {
                $m = Read-JsonFile $metaPath
                Write-Output "job=$($m.job) status=$($m.status) mode=$($m.mode) name='$($m.name)' pid=$($m.pid) started=$($m.started)"
            } else {
                Write-Output "job=$($d.Name) status=unknown"
            }
        }
        Write-Output "jobs=$($dirs.Count)"
        return
    }
    $dir = Get-JobDir $Id
    if (-not (Test-Path -LiteralPath $dir)) { throw "No such job '$Id'. Use -ListJobs." }
    $metaPath = Join-Path $dir 'meta.json'
    if (Test-Path -LiteralPath $metaPath) {
        $m = Read-JsonFile $metaPath
        $alive = [bool](Get-Process -Id $m.pid -ErrorAction SilentlyContinue)
        Write-Output "job=$($m.job) status=$($m.status) mode=$($m.mode) name='$($m.name)' pid=$($m.pid) alive=$alive started=$($m.started) dir=$dir"
    }
    $resultPath = Join-Path $dir 'result.json'
    if (Test-Path -LiteralPath $resultPath) {
        $r = Read-JsonFile $resultPath
        $okCount = @($r.steps | Where-Object { $_.ok }).Count
        Write-Output "result status=$($r.status) steps=$($okCount)/$(@($r.steps).Count) ok"
    }
}

function Show-JobLog {
    param([string]$Id, [int]$Lines)
    $dir = Get-JobDir $Id
    $logPath = Join-Path $dir 'log.txt'
    if (-not (Test-Path -LiteralPath $logPath)) { throw "No log for job '$Id' yet (it may still be starting)." }
    Get-Content -LiteralPath $logPath -Tail $Lines
    $errPath = Join-Path $dir 'err.txt'
    if (Test-Path -LiteralPath $errPath) {
        $err = Get-Content -LiteralPath $errPath -ErrorAction SilentlyContinue
        if ($err) { Write-Output '--- stderr ---'; $err }
    }
}

function Wait-Job {
    param([string]$Id, [int]$Timeout)
    $dir = Get-JobDir $Id
    if (-not (Test-Path -LiteralPath $dir)) { throw "No such job '$Id'. Use -ListJobs." }
    $deadline = (Get-Date).AddSeconds($Timeout)
    while ($true) {
        $metaPath = Join-Path $dir 'meta.json'
        $status = $null
        $pidVal = $null
        if (Test-Path -LiteralPath $metaPath) {
            $m = Read-JsonFile $metaPath
            $status = [string]$m.status
            $pidVal = $m.pid
        }
        if ($status -in @('done', 'failed', 'stopped')) { break }
        $alive = $pidVal -and [bool](Get-Process -Id $pidVal -ErrorAction SilentlyContinue)
        if (-not $alive -and $status) { break }
        if ((Get-Date) -gt $deadline) {
            Write-Output "wait=timeout job=$Id status=running"
            exit 2
        }
        Start-Sleep -Seconds 1
    }
    $resultPath = Join-Path $dir 'result.json'
    if (Test-Path -LiteralPath $resultPath) {
        Write-Output ([System.IO.File]::ReadAllText($resultPath))
    }
    $m2 = Read-JsonFile (Join-Path $dir 'meta.json')
    Write-Output "wait=finished job=$Id status=$($m2.status)"
    if ($m2.status -eq 'done') { exit 0 } else { exit 1 }
}

function Stop-Job {
    param([string]$Id)
    $dir = Get-JobDir $Id
    if (-not (Test-Path -LiteralPath $dir)) { throw "No such job '$Id'. Use -ListJobs." }
    $metaPath = Join-Path $dir 'meta.json'
    $m = Read-JsonFile $metaPath
    if ($m.pid) {
        & taskkill.exe /PID ([string]$m.pid) /T /F 2>&1 | Out-Null
    }
    Start-Sleep -Milliseconds 800
    $m.status = 'stopped'
    $m | Add-Member -NotePropertyName finished -NotePropertyValue ((Get-Date).ToUniversalTime().ToString('o')) -Force
    Write-JsonFile $metaPath $m
    Write-Output "stop=ok job=$Id pid=$($m.pid)"
}

# --- main dispatch ---
if ($ListJobs) { Show-JobStatus $null; return }
if ($Status) { Show-JobStatus $Status; return }
if ($Log) { Show-JobLog $Log $Tail; return }
if ($Wait) { Wait-Job $Wait $TimeoutSec; return }
if ($Stop) { Stop-Job $Stop; return }

if (-not $Tasks) {
    throw 'Give -Tasks <job.json>, or a job control flag: -ListJobs, -Status <id>, -Log <id>, -Wait <id>, -Stop <id>.'
}
$tasksAbs = $Tasks
if (-not [System.IO.Path]::IsPathRooted($tasksAbs)) { $tasksAbs = Join-Path (Get-Location) $tasksAbs }
if (-not (Test-Path -LiteralPath $tasksAbs)) { throw "Tasks file not found: $tasksAbs" }

if ($Worker) {
    if (-not $JobId) { $JobId = New-JobId }
    $finalStatus = Invoke-AgentJob $tasksAbs $Mode $JobId $Depth
    if ($finalStatus -eq 'done') { exit 0 } else { exit 1 }
}

if ($Mode -eq 'background') {
    if (-not $JobId) { $JobId = New-JobId }
    $dir = Get-JobDir $JobId
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $outLog = Join-Path $dir 'log.txt'
    $errLog = Join-Path $dir 'err.txt'
    $proc = Start-AgentWorker -TasksFile $tasksAbs -StepMode 'background' -Id $JobId -SubDepth $Depth -OutLog $outLog -ErrLog $errLog
    Write-Output "agent=started job=$JobId pid=$($proc.Id) mode=background log=$outLog"
    return
}

# Foreground: run here, in this console, and block until done.
if (-not $JobId) { $JobId = New-JobId }
$finalStatus = Invoke-AgentJob $tasksAbs $Mode $JobId $Depth
if ($finalStatus -eq 'done') { exit 0 } else { exit 1 }
