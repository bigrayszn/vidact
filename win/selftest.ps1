# selftest.ps1 - prove every part of Vidact works on this PC.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File selftest.ps1
# It never types into your own windows: every GUI test starts a small window
# of its own (with a unique title) and the script closes them all at the end.

param([switch]$SkipBrowser)   # accepted for compatibility; nothing browser-based here

$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path $here 'win.ps1'
$log = New-Object System.Collections.ArrayList
$failure = 0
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
    $p = Start-Process powershell.exe -PassThru -ArgumentList $a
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

function Check {
    param([string]$Name, [scriptblock]$Test)
    Write-Host ""
    Write-Host "--- $Name"
    $ok = $false
    try {
        $out = & $Test
        if ($out) { $ok = [bool]$out }
    } catch {
        Write-Host ("    error: " + $_.Exception.Message)
    }
    if ($ok) {
        Write-Host "    PASS"
        [void]$log.Add("PASS  $Name")
    } else {
        Write-Host "    FAIL"
        [void]$log.Add("FAIL  $Name")
        $script:failure++
    }
}

Write-Host "== Vidact selftest $(Get-Date -Format 'HH:mm:ss')"

Check 'compiled window library builds and loads' {
    $out = (W list) -join "`n"
    $dll = Join-Path $here 'WindowCtl.dll'
    Write-Host ("    " + (($out -split "`n")[-1]))
    (Test-Path $dll) -and ($out -match 'count=')
}

Check 'window list works' {
    $out = (W list) -join "`n"
    Write-Host ("    " + (($out -split "`n")[-1]))
    $out -match 'count=[1-9]'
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

Check 'clipboard set and get' {
    Add-Type -AssemblyName System.Windows.Forms
    $old = [System.Windows.Forms.Clipboard]::GetText()
    W clip-set 'Vidact clipboard test' | Out-Null
    $got = (W clip-get) -join "`n"
    if ($old -ne $null) { [System.Windows.Forms.Clipboard]::SetText($old) }
    Write-Host ("    got: " + $got)
    $got -match 'Vidact clipboard test'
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

Check 'eyes: OCR reads text from a window' {
    $hwnd = Start-TestApp -Name (New-Title 'wh-ocr')
    if (-not $hwnd) { return $false }
    $out = (W ocr "hwnd:$hwnd") -join "`n"
    Write-Host ('    ' + (($out -split "`n") -join ' / '))
    $out -match 'PRESS ME'
}

Check 'eyes: lookwin reads coordinates inside a window' {
    $hwnd = Start-TestApp -Name (New-Title 'wh-look')
    if (-not $hwnd) { return $false }
    $out = (W lookwin "hwnd:$hwnd") -join "`n"
    Write-Host ('    ' + (($out -split "`n")[0]))
    ($out -match 'look hwnd=0x') -and ($out -match '\[[0-9]+,[0-9]+\]') -and ($out -match 'PRESS ME')
}

Check 'eyes: look reads the whole desktop' {
    $out = (W look) -join "`n"
    Write-Host ('    ' + (($out -split "`n")[0]))
    ($out -match 'look screen=[0-9]+x[0-9]+') -and ($out -match 'words=[1-9]')
}

Check 'eyes+hands: clickwordwin presses a button by its label' {
    $applog = Join-Path $env:TEMP ('winctl-click-' + [guid]::NewGuid().ToString('N') + '.log')
    $hwnd = Start-TestApp -Name (New-Title 'wh-click') -Log $applog
    if (-not $hwnd) { return $false }
    Start-Sleep -Milliseconds 400
    $out = (W clickwordwin "hwnd:$hwnd" 'PRESS ME') -join "`n"
    Start-Sleep -Milliseconds 500
    $logged = if (Test-Path $applog) { (Get-Content -LiteralPath $applog -Raw) } else { '' }
    Write-Host ("    " + $out.Split("`n")[-1])
    Write-Host ("    app log: " + ($logged.Trim()))
    ($out -match 'click=ok') -and ($logged -match 'button')
}

Check 'eyes: findword locates text' {
    $hwnd = Start-TestApp -Name (New-Title 'wh-find')
    if (-not $hwnd) { return $false }
    $out = (W findwordwin "hwnd:$hwnd" 'PRESS ME') -join "`n"
    Write-Host ('    ' + $out.Split("`n")[-1])
    ($out -match "found='") -and ($out -match 'at=[0-9]+,[0-9]+')
}

Check 'uia lists named controls' {
    $hwnd = Start-TestApp -Name (New-Title 'wh-uia')
    if (-not $hwnd) { return $false }
    $out = (W uia "hwnd:$hwnd") -join "`n"
    Write-Host ('    ' + (($out -split "`n" | Select-Object -First 1) -join ''))
    $out -match 'PRESS ME'
}

Check 'safety: type refuses a bare window title' {
    # type must demand an explicit 0x handle so it cannot hit the wrong window.
    $out = (W type Notepad 'oops' 2>&1) -join "`n"
    Write-Host ('    ' + ($out.Split("`n")[-1]))
    ($out -match 'Refused') -or ($out -match 'refus')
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
        $script:failure++
    }
}

Write-Host ""
Write-Host "== summary"
$log | ForEach-Object { Write-Host "  $_" }
Write-Host ("  checks: {0}  failures: {1}" -f $log.Count, $failure)

foreach ($p in $started) {
    if ($p -and -not $p.HasExited) { try { $p.Kill() } catch { } }
}

if ($failure -eq 0) { Write-Host "  RESULT: all checks passed"; exit 0 } else { Write-Host "  RESULT: some checks failed"; exit 1 }
