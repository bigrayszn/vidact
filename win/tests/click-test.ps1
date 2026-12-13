# click-test.ps1 - test win.ps1 click, default and --cursor, on a window we open.
# Reads the log the test window writes. Restores the mouse position at the end.

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'
$app = Join-Path $here 'clicktest.ps1'
$log = Join-Path $env:TEMP 'winctl-clicktest.log'

function W {
    param([Parameter(ValueFromRemainingArguments = $true)]$a)
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a
}

function LogNow {
    if (-not (Test-Path $log)) { return @() }
    return @(Get-Content -LiteralPath $log)
}

Add-Type -AssemblyName System.Windows.Forms
$startCursor = [System.Windows.Forms.Cursor]::Position

# A name of its own: a window left by an older run must never be the target.
$name = 'winctl-clicktest-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
if (Test-Path $log) { Remove-Item -LiteralPath $log -Force }
Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Log', $log, '-Name', $name | Out-Null

$found = (W wait $name 20) -join ' '
if ($found -notmatch '0x') { throw 'test window did not open' }
$hwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
$target = "hwnd:$hwnd"
Write-Output "test window: $target"

# Points come from the live window, so they are right at any display scaling.
. (Join-Path $here 'window-points.ps1')
$size = Get-ClientSize $hwnd
$button = Get-ControlCenter $hwnd 'PRESS ME'
if (-not $button) { throw 'no PRESS ME button in the test window' }
$buttonX = $button.X
$buttonY = $button.Y
$formX = $size.W - 40
$formY = $size.H - 40

$result = [ordered]@{}

Write-Output ''
Write-Output '-- 1. default click on the button (window message)'
W click $target $buttonX $buttonY
Start-Sleep -Milliseconds 900
$logLines = LogNow
$result['default button'] = ($logLines -join ' ') -match 'button'
Write-Output ('   log: ' + ($(if ($logLines.Count) { $logLines -join ' | ' } else { '(nothing)' })))

Write-Output ''
Write-Output '-- 2. cursor click on the button (real mouse)'
W click $target $buttonX $buttonY --cursor
Start-Sleep -Milliseconds 900
$logLines = LogNow
$result['cursor button'] = ($logLines -join ' ') -match 'button'
Write-Output ('   log: ' + ($(if ($logLines.Count) { $logLines -join ' | ' } else { '(nothing)' })))

Write-Output ''
Write-Output '-- 3. default click on the form background'
$before = (LogNow).Count
W click $target $formX $formY
Start-Sleep -Milliseconds 900
$logLines = LogNow
$result['default form'] = ($logLines.Count -gt $before)
Write-Output ('   log: ' + ($(if ($logLines.Count) { $logLines -join ' | ' } else { '(nothing)' })))

Write-Output ''
Write-Output '-- 4. cursor click on the form background'
$before = (LogNow).Count
W click $target ($formX - 60) $formY --cursor
Start-Sleep -Milliseconds 900
$logLines = LogNow
$result['cursor form'] = ($logLines.Count -gt $before)
Write-Output ('   log: ' + ($(if ($logLines.Count) { $logLines -join ' | ' } else { '(nothing)' })))

Write-Output ''
Write-Output '== summary'
foreach ($k in $result.Keys) {
    $mark = if ($result[$k]) { 'CLICKED' } else { 'no click' }
    Write-Output ("   {0,-16} {1}" -f $k, $mark)
}

[System.Windows.Forms.Cursor]::Position = $startCursor
W close $target | Out-Null
Start-Sleep -Milliseconds 500
Start-Process powershell.exe -ArgumentList '-NoProfile', '-Command', "Get-Process | Where-Object { `$_.MainWindowTitle -eq '' -and `$_.ProcessName -eq 'powershell' } | Out-Null" | Out-Null
