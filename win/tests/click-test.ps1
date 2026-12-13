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

if (Test-Path $log) { Remove-Item -LiteralPath $log -Force }
Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Log', $log | Out-Null

$found = (W wait 'winctl-clicktest' 20) -join ' '
if ($found -notmatch '0x') { throw 'test window did not open' }
$hwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
$target = "hwnd:$hwnd"
Write-Output "test window: $target"

# The window is 420x320 at client 0,0. Button covers 30,30 to 230,110.
$buttonX = 120
$buttonY = 70
$formX = 330
$formY = 250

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
W click $target $formX ($formY - 20) --cursor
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
