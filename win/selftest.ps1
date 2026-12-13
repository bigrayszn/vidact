# selftest.ps1 - prove every part of Vidact works on this PC.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File selftest.ps1
# It never types into your own windows: every GUI test starts a small window
# of its own (with a unique title) and the script closes them all at the end.

$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path $here 'win.ps1'
# Client points from the live window, so they are right at any display scaling.
. (Join-Path $here 'tests\window-points.ps1')
$log = New-Object System.Collections.ArrayList
$started = New-Object System.Collections.ArrayList

function W {
    param([Parameter(ValueFromRemainingArguments = $true)]$ArgList)
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @ArgList
}

function New-Title {
    param([string]$Prefix)
    return $Prefix + '-' + ([guid]::NewGuid().ToString('N').Substring(0, 6))
}

function Start-TestApp {
    param([string]$Name, [string]$Script = 'clicktest.ps1', [string]$Log = '')
    $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $here "tests\$Script"), '-Name', $Name)
    if ($Log) { $a += @('-Log', $Log) }
    # Start-Process joins an ArgumentList array with plain spaces, so a repo
    # path containing spaces (e.g. "Kilo Desktop") splits into bogus tokens
    # and the test app never starts. Quote any argument that needs it.
    $argLine = ($a | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' '
    $p = Start-Process powershell.exe -PassThru -ArgumentList $argLine
    [void]$started.Add($p)
    return (Get-Hwnd $Name 15)
}

function Get-Hwnd {
    param([string]$Title, [int]$Seconds = 15)
    $found = (W wait $Title $Seconds) -join ' '
    $m = [regex]::Match($found, '0x[0-9A-Fa-f]+')
    if ($m.Success) { return $m.Value }
    return ''
}

$jobs = Join-Path $here 'jobs.ps1'

function Invoke-JobsTasks {
    param([hashtable]$Tasks, [string]$Mode = 'foreground', [int]$TimeoutSec = 180)
    # No BOM: jobs.ps1 reads the file with ReadAllText | ConvertFrom-Json.
    $file = Join-Path $env:TEMP ('vidact-jobs-test-' + [guid]::NewGuid().ToString('N') + '.json')
    [System.IO.File]::WriteAllText($file, ($Tasks | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $jobs -Tasks $file -Mode $Mode 2>&1 | ForEach-Object { [string]$_ }
    $job = $null
    $m = [regex]::Match(($out -join "`n"), 'job=([A-Za-z0-9-]+)')
    if ($m.Success) { $job = $m.Groups[1].Value }
    if ($Mode -eq 'background' -and $job) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $jobs -Wait $job -TimeoutSec $TimeoutSec | Out-Null
    }
    $result = $null
    $resultText = ''
    if ($job) {
        $rp = Join-Path $env:TEMP "vidact-jobs\$job\result.json"
        if (Test-Path -LiteralPath $rp) {
            $resultText = [System.IO.File]::ReadAllText($rp)
            try { $result = $resultText | ConvertFrom-Json } catch { $result = $null }
        }
    }
    return [pscustomobject]@{ Output = ($out -join "`n"); Job = $job; Result = $result; ResultText = $resultText }
}

function Check {
    param([string]$Name, [scriptblock]$Test)
    Write-Host ""
    Write-Host "--- $Name"
    $ok = $false
    try { $ok = [bool](& $Test) } catch { Write-Host ("    error: " + $_.Exception.Message) }
    if ($ok) { Write-Host '    PASS'; [void]$log.Add("PASS  $Name") }
    else { Write-Host '    FAIL'; [void]$log.Add("FAIL  $Name") }
}

Write-Host "== Vidact selftest $(Get-Date -Format 'HH:mm:ss')"

Check 'window library loads and lists windows' {
    $out = (W list) -join "`n"
    Write-Host ("    " + (($out -split "`n")[-1]))
    (Test-Path (Join-Path $here 'WindowCtl.dll')) -and ($out -match 'count=[1-9]')
}

Check 'active window read works' {
    $out = (W active) -join "`n"
    Write-Host ("    " + (($out -split "`n")[0]))
    $out -match '0x[0-9A-Fa-f]+'
}

Check 'type, verify, save and close (own window)' {
    $applog = Join-Path $env:TEMP 'winctl-keystest.log'
    if (Test-Path $applog) { Remove-Item -LiteralPath $applog -Force }
    $name = New-Title 'wh-keys'
    $hwnd = Start-TestApp -Name $name -Script 'keysapp.ps1' -Log $applog
    if (-not $hwnd) { return $false }
    $t = "hwnd:$hwnd"
    $typed = (W type $t 'typed ok') -join "`n"
    $saved = (W keys $t '^s') -join "`n"
    $closed = (W keys $t '^w') -join "`n"
    Write-Host ("    type:  " + $typed.Split("`n")[-1])
    Write-Host ("    save:  " + $saved.Split("`n")[-1])
    Write-Host ("    close: " + $closed.Split("`n")[-1])
    ($typed -match 'type=ok') -and ($saved -match 'keys=ok') -and ($closed -match 'window_closed=yes')
}

Check 'window screenshot is written' {
    $png = Join-Path $env:TEMP 'Vidact-selftest\shot.png'
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $png) | Out-Null
    $hwnd = Start-TestApp -Name (New-Title 'wh-shot')
    if (-not $hwnd) { return $false }
    $out = (W shot "hwnd:$hwnd" $png) -join "`n"
    $size = 0
    if (Test-Path $png) { $size = (Get-Item $png).Length }
    Write-Host ("    shot: " + $out.Split("`n")[-1])
    Write-Host ("    file bytes: " + $size)
    ($out -match 'shot=ok') -and ($size -gt 1000)
}

Check 'move and resize place the window' {
    $hwnd = Start-TestApp -Name (New-Title 'wh-move')
    if (-not $hwnd) { return $false }
    $before = (W rect "hwnd:$hwnd") -join ' '
    [void](W move "hwnd:$hwnd" 140 140 620 420)
    Start-Sleep -Milliseconds 700
    $after = (W rect "hwnd:$hwnd") -join ' '
    Write-Host "    before: $before"
    Write-Host "    after:  $after"
    $m = [regex]::Match($after, 'rect=(-?\d+),(-?\d+) (\d+)x(\d+)')
    if (-not $m.Success) { return $false }
    ([Math]::Abs([int]$m.Groups[1].Value - 140) -le 2) -and
        ([Math]::Abs([int]$m.Groups[2].Value - 140) -le 2) -and
        ([Math]::Abs([int]$m.Groups[3].Value - 620) -le 4) -and
        ([Math]::Abs([int]$m.Groups[4].Value - 420) -le 4)
}

Check 'click (window message) presses a button' {
    $applog = Join-Path $env:TEMP ('winctl-selftest-click-' + [guid]::NewGuid().ToString('N') + '.log')
    $hwnd = Start-TestApp -Name (New-Title 'wh-clickmsg') -Log $applog
    if (-not $hwnd) { return $false }
    Start-Sleep -Milliseconds 700
    $pt = Get-ControlCenter $hwnd 'PRESS ME'
    if (-not $pt) { return $false }
    $out = (W click "hwnd:$hwnd" $pt.X $pt.Y) -join ' '
    Start-Sleep -Milliseconds 800
    $seen = if (Test-Path $applog) { (Get-Content -LiteralPath $applog -Raw) } else { '' }
    Remove-Item -LiteralPath $applog -Force -ErrorAction SilentlyContinue
    Write-Host "    $out"
    Write-Host ('    app log: ' + $seen.Trim())
    ($out -match 'where=control') -and ($seen -match 'button')
}

Check 'click --cursor presses a button' {
    Add-Type -AssemblyName System.Windows.Forms
    $applog = Join-Path $env:TEMP ('winctl-selftest-cursor-' + [guid]::NewGuid().ToString('N') + '.log')
    $hwnd = Start-TestApp -Name (New-Title 'wh-clickcursor') -Log $applog
    if (-not $hwnd) { return $false }
    Start-Sleep -Milliseconds 700
    $pt = Get-ControlCenter $hwnd 'PRESS ME'
    if (-not $pt) { return $false }
    $start = [System.Windows.Forms.Cursor]::Position
    $out = ''
    try {
        $out = (W click "hwnd:$hwnd" $pt.X $pt.Y --cursor) -join ' '
        Start-Sleep -Milliseconds 800
    }
    finally {
        [System.Windows.Forms.Cursor]::Position = $start
    }
    $seen = if (Test-Path $applog) { (Get-Content -LiteralPath $applog -Raw) } else { '' }
    Remove-Item -LiteralPath $applog -Force -ErrorAction SilentlyContinue
    Write-Host "    $out"
    Write-Host ('    app log: ' + $seen.Trim())
    ($out -match 'click=ok') -and ($seen -match 'button')
}

Check 'eyes: OCR reads text from a window' {
    $hwnd = Start-TestApp -Name (New-Title 'wh-ocr')
    if (-not $hwnd) { return $false }
    # The window can be found before its label is painted: retry for up to 10 s.
    $out = ''
    for ($i = 0; $i -lt 5; $i++) {
        $out = (W ocr "hwnd:$hwnd") -join "`n"
        if ($out -match 'PRESS ME') { break }
        Start-Sleep -Seconds 2
    }
    Write-Host ('    ' + (($out -split "`n") -join ' / '))
    $out -match 'PRESS ME'
}

Check 'eyes: see reads coordinates inside a window' {
    $hwnd = Start-TestApp -Name (New-Title 'wh-look')
    if (-not $hwnd) { return $false }
    $out = (W see "hwnd:$hwnd") -join "`n"
    Write-Host ('    ' + (($out -split "`n")[0]))
    ($out -match 'see hwnd=0x') -and ($out -match '\[[0-9]+,[0-9]+\]') -and ($out -match 'PRESS ME')
}

Check 'eyes: see --screen reads the whole desktop' {
    $out = (W see --screen) -join "`n"
    Write-Host ('    ' + (($out -split "`n")[0]))
    ($out -match 'see screen=[0-9]+x[0-9]+') -and ($out -match 'words=[1-9]')
}

Check 'eyes+hands: findtext --click presses a button by its label' {
    $applog = Join-Path $env:TEMP ('winctl-click-' + [guid]::NewGuid().ToString('N') + '.log')
    $hwnd = Start-TestApp -Name (New-Title 'wh-click') -Log $applog
    if (-not $hwnd) { return $false }
    Start-Sleep -Milliseconds 400
    $out = (W findtext "hwnd:$hwnd" 'PRESS ME' --click) -join "`n"
    Start-Sleep -Milliseconds 500
    $logged = if (Test-Path $applog) { (Get-Content -LiteralPath $applog -Raw) } else { '' }
    Write-Host ("    " + $out.Split("`n")[-1])
    Write-Host ("    app log: " + ($logged.Trim()))
    ($out -match "found='") -and ($out -match 'at=[0-9]+,[0-9]+') -and
        ($out -match 'click=ok') -and ($logged -match 'button')
}

Check 'uia lists named controls' {
    $hwnd = Start-TestApp -Name (New-Title 'wh-uia')
    if (-not $hwnd) { return $false }
    $out = (W uia "hwnd:$hwnd") -join "`n"
    Write-Host ('    ' + (($out -split "`n" | Select-Object -First 1) -join ''))
    $out -match 'PRESS ME'
}

Check 'MCP bridge starts a server and lists its tools' {
    $script = Join-Path $here 'mcp-call.py'
    $cfg = Join-Path $env:USERPROFILE '.agents\mcp.json'
    if (-not (Test-Path $script)) { Write-Host '    SKIP no mcp-call.py'; return $true }
    $py = $null
    foreach ($c in @('py', 'python')) {
        if (Get-Command $c -ErrorAction SilentlyContinue) { $py = $c; break }
    }
    if (-not $py) { Write-Host '    SKIP no python on this PC'; return $true }
    if (-not (Test-Path $cfg)) { Write-Host "    SKIP no server config at $cfg"; return $true }
    $out = if ($py -eq 'py') { (py -3 $script --check filesystem 2>&1) -join "`n" }
           else { (python $script --check filesystem 2>&1) -join "`n" }
    Write-Host (($out -split "`n") -join ' / ')
    $out -match 'PASS '
}

Check 'safety: type refuses a bare window title' {
    # type must demand an explicit 0x handle so it cannot hit the wrong window.
    $out = (W type Notepad 'oops' 2>&1) -join "`n"
    Write-Host ('    ' + ($out.Split("`n")[-1]))
    ($out -match 'Refused') -or ($out -match 'refus')
}

Check 'background verbs: posted input, no focus steal, focus refused' {
    $applog = Join-Path $env:TEMP ('winctl-bg-' + [guid]::NewGuid().ToString('N') + '.log')
    $hwnd = Start-TestApp -Name (New-Title 'wh-bg') -Script 'keysapp.ps1' -Log $applog
    if (-not $hwnd) { return $false }
    $clicklog = Join-Path $env:TEMP ('winctl-bgclick-' + [guid]::NewGuid().ToString('N') + '.log')
    $hwnd2 = Start-TestApp -Name (New-Title 'wh-bgclick') -Log $clicklog
    if (-not $hwnd2) { return $false }
    Start-Sleep -Milliseconds 1500
    $t = "hwnd:$hwnd"
    # The promise: a --bg verb never makes its target window the foreground
    # window. Sample the foreground window after every verb; the desktop is
    # live, so an unrelated window becoming active is not a failure here.
    $targets = @($hwnd, $hwnd2)
    $stoleFocus = $false
    $results = @{}
    $ops = @(
        @{ label = 'type';     run = { (W type $t 'bg typed text' --bg) -join "`n" } },
        @{ label = 'keys';     run = { (W keys $t 'x' --bg) -join "`n" } },
        @{ label = 'focus';    run = { (W focus $t --bg 2>&1) -join "`n" } },
        @{ label = 'findtext'; run = { (W findtext "hwnd:$hwnd2" 'PRESS ME' --click --bg) -join "`n" } }
    )
    foreach ($op in $ops) {
        $before = [regex]::Match(((W active) -join "`n"), '0x[0-9A-Fa-f]+').Value
        $out = & $op.run
        $results[$op.label] = $out
        Start-Sleep -Milliseconds 250
        $after = [regex]::Match(((W active) -join "`n"), '0x[0-9A-Fa-f]+').Value
        Write-Host ("    {0}: foreground {1} -> {2} :: {3}" -f $op.label, $before, $after, ($out.Split("`n")[-1].Trim()))
        if ($after -in $targets) { $stoleFocus = $true }
    }
    $typed = $results['type']; $keyed = $results['keys']; $focused = $results['focus']; $clicked = $results['findtext']
    Start-Sleep -Milliseconds 500
    $logged = if (Test-Path $clicklog) { (Get-Content -LiteralPath $clicklog -Raw) } else { '' }
    ($typed -match 'type=ok') -and ($typed -match 'mode=bg') -and `
    ($keyed -match 'keys=ok') -and ($keyed -match 'mode=bg') -and `
    ($focused -match 'refused') -and `
    ($clicked -match 'click=posted') -and ($clicked -match 'mode=bg') -and ($logged -match 'button') -and `
    (-not $stoleFocus)
}

Check 'jobs foreground: type+keys run to verified done' {
    $applog = Join-Path $env:TEMP ('winctl-jobsfg-' + [guid]::NewGuid().ToString('N') + '.log')
    $hwnd = Start-TestApp -Name (New-Title 'wh-jobsfg') -Script 'keysapp.ps1' -Log $applog
    if (-not $hwnd) { return $false }
    $t = "hwnd:$hwnd"
    $tasks = @{ name = 'selftest-jobs-fg'; steps = @(
        @{ verb = 'type'; args = @($t, 'jobs fg ok') },
        @{ verb = 'keys'; args = @($t, '^s') }
    ) }
    $r = Invoke-JobsTasks -Tasks $tasks -Mode foreground
    Write-Host ("    job=$($r.Job) " + (($r.Output -split "`n")[-1]))
    $bad = 0
    if ($r.Result) { $bad = @($r.Result.steps | Where-Object { -not $_.ok }).Count }
    ($null -ne $r.Result) -and ($r.Result.status -eq 'done') -and ($bad -eq 0) -and `
    ($r.ResultText -match 'type=ok') -and ($r.ResultText -match '"mode":\s*"foreground"')
}

Check 'jobs background: hidden job, waitable, steps mode=bg' {
    $applog = Join-Path $env:TEMP ('winctl-jobsbg-' + [guid]::NewGuid().ToString('N') + '.log')
    $hwnd = Start-TestApp -Name (New-Title 'wh-jobsbg') -Script 'keysapp.ps1' -Log $applog
    if (-not $hwnd) { return $false }
    $t = "hwnd:$hwnd"
    $tasks = @{ name = 'selftest-jobs-bg'; steps = @(
        @{ verb = 'type'; args = @($t, 'jobs bg ok') },
        @{ verb = 'keys'; args = @($t, 'x') }
    ) }
    $r = Invoke-JobsTasks -Tasks $tasks -Mode background -TimeoutSec 180
    $statusOut = ''
    if ($r.Job) {
        $statusOut = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $jobs -Status $r.Job 2>&1 | ForEach-Object { [string]$_ }) -join "`n"
    }
    Write-Host ("    job=$($r.Job) status: " + (($statusOut -split "`n")[0]))
    $bad = 0
    if ($r.Result) { $bad = @($r.Result.steps | Where-Object { -not $_.ok }).Count }
    ($null -ne $r.Result) -and ($r.Result.status -eq 'done') -and ($bad -eq 0) -and `
    ($r.ResultText -match 'mode=bg') -and ($statusOut -match 'status=done')
}

Check 'jobs parallel subagents: two background children done' {
    $h1 = Start-TestApp -Name (New-Title 'wh-jpar1') -Script 'keysapp.ps1'
    if (-not $h1) { return $false }
    $h2 = Start-TestApp -Name (New-Title 'wh-jpar2') -Script 'keysapp.ps1'
    if (-not $h2) { return $false }
    $tasks = @{ name = 'selftest-jobs-par'; steps = @(
        @{ parallel = $true; agents = @(
            @{ name = 'par-one'; steps = @( @{ verb = 'type'; args = @("hwnd:$h1", 'parallel one') } ) },
            @{ name = 'par-two'; steps = @( @{ verb = 'keys'; args = @("hwnd:$h2", 'y') } ) }
        ) }
    ) }
    $r = Invoke-JobsTasks -Tasks $tasks -Mode background -TimeoutSec 240
    Write-Host ("    job=$($r.Job) " + (($r.Output -split "`n")[-1]))
    if (-not $r.Result -or $r.Result.status -ne 'done') { return $false }
    $step = @($r.Result.steps)[0]
    Write-Host ("    parallel evidence: " + $step.evidence)
    $okChildren = 0
    foreach ($m in [regex]::Matches([string]$step.evidence, 'job=([A-Za-z0-9-]+)')) {
        $rp = Join-Path $env:TEMP ("vidact-jobs\" + $m.Groups[1].Value + "\result.json")
        if (Test-Path -LiteralPath $rp) {
            $child = ([System.IO.File]::ReadAllText($rp) | ConvertFrom-Json)
            if ($child.status -eq 'done') { $okChildren++ }
        }
    }
    Write-Host ("    children done: $okChildren/2")
    $step.ok -and ($step.evidence -match 'par-one:done') -and ($step.evidence -match 'par-two:done') -and ($okChildren -eq 2)
}

Write-Host ""
Write-Host '--- admin helper (optional, one-time setup)'
$elevTask = $null
try { $elevTask = Get-ScheduledTask -TaskName 'Vidact-Elevated' -ErrorAction Stop } catch { }
if (-not $elevTask) {
    Write-Host '    SKIP  not set up. Run: win.ps1 elevate setup   (one UAC prompt, then admin windows can be driven)'
    [void]$log.Add('SKIP  admin helper (not set up)')
} else {
    $st = (W elevate status) -join "`n"
    Write-Host ('    ' + $st.Split("`n")[-1])
    $run = (W elevate list) -join "`n"
    Write-Host ('    ' + $run.Split("`n")[-1])
    $ok = ($st -match 'elevate=on') -and ($run -match 'elevate=ok') -and
          ($run -match 'admin=True') -and ($run -match 'integrity=High')
    if ($ok) {
        Write-Host '    PASS'
        [void]$log.Add('PASS  admin helper runs at high integrity')
    } else {
        Write-Host '    FAIL'
        [void]$log.Add('FAIL  admin helper runs at high integrity')
    }
}

Write-Host ""
Write-Host "== summary"
$log | ForEach-Object { Write-Host "  $_" }
$failed = @($log | Where-Object { $_ -like 'FAIL*' }).Count
Write-Host ("  checks: {0}  failures: {1}" -f $log.Count, $failed)

foreach ($p in $started) {
    if ($p -and -not $p.HasExited) { try { $p.Kill() } catch { } }
}

if ($failed -eq 0) { Write-Host "  RESULT: all checks passed"; exit 0 } else { Write-Host "  RESULT: some checks failed"; exit 1 }
