# move-click-test.ps1 - test win.ps1 move and click on a window we open ourselves.
# Nothing else on the desktop is touched. The mouse position is saved and restored.

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'
$app = Join-Path $here 'clicktest.ps1'
$log = Join-Path $env:TEMP 'winctl-moveclick.log'

function W {
    param([Parameter(ValueFromRemainingArguments = $true)]$a)
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a
}

function LogLines {
    if (-not (Test-Path $log)) { return @() }
    return @(Get-Content -LiteralPath $log)
}

function GetRect {
    param([string]$Target)
    $line = (W rect $Target) -join ' '
    $m = [regex]::Match($line, 'rect=(-?\d+),(-?\d+) (\d+)x(\d+)')
    if (-not $m.Success) { throw "no rect in: $line" }
    return @{
        X = [int]$m.Groups[1].Value
        Y = [int]$m.Groups[2].Value
        W = [int]$m.Groups[3].Value
        H = [int]$m.Groups[4].Value
    }
}

Add-Type -AssemblyName System.Windows.Forms
$startCursor = [System.Windows.Forms.Cursor]::Position

# A name of its own: a window left by an older run must never be the target.
$name = 'winctl-moveclick-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
if (Test-Path $log) { Remove-Item -LiteralPath $log -Force }
Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Log', $log, '-Name', $name | Out-Null

$found = (W wait $name 20) -join ' '
if ($found -notmatch '0x') { throw 'test window did not open' }
$hwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
$target = "hwnd:$hwnd"
Write-Output "test window: $target"

$r0 = GetRect $target
Write-Output ("start rect: {0},{1} {2}x{3}" -f $r0.X, $r0.Y, $r0.W, $r0.H)

$results = [ordered]@{}

Write-Output ''
Write-Output '-- move to 500,180 (no resize)'
W move $target 500 180
Start-Sleep -Milliseconds 700
$r1 = GetRect $target
Write-Output ("   rect now: {0},{1} {2}x{3}" -f $r1.X, $r1.Y, $r1.W, $r1.H)
$results['move position'] = (([Math]::Abs($r1.X - 500) -le 2) -and ([Math]::Abs($r1.Y - 180) -le 2) -and ($r1.W -eq $r0.W) -and ($r1.H -eq $r0.H))

Write-Output ''
Write-Output '-- move to 120,120 with size 620x420 (resize)'
W move $target 120 120 620 420
Start-Sleep -Milliseconds 700
$r2 = GetRect $target
Write-Output ("   rect now: {0},{1} {2}x{3}" -f $r2.X, $r2.Y, $r2.W, $r2.H)
$results['move and resize'] = (([Math]::Abs($r2.X - 120) -le 2) -and ([Math]::Abs($r2.Y - 120) -le 2) -and ([Math]::Abs($r2.W - 620) -le 4) -and ([Math]::Abs($r2.H - 420) -le 4))

# Points come from the live window, so they are right at any display scaling.
. (Join-Path $here 'window-points.ps1')
$size = Get-ClientSize $hwnd
$button = Get-ControlCenter $hwnd 'PRESS ME'
if (-not $button) { throw 'no PRESS ME button in the test window' }
$buttonX = $button.X
$buttonY = $button.Y
$formX = $size.W - 50
$formY = $size.H - 40

Write-Output ''
Write-Output '-- default click on the button'
W click $target $buttonX $buttonY
Start-Sleep -Milliseconds 800
$lines = LogLines
$results['click default button'] = ($lines -join ' ') -match 'button'
Write-Output ('   log: ' + $(if ($lines.Count) { $lines -join ' | ' } else { '(nothing)' }))

Write-Output ''
Write-Output '-- --cursor click on the button'
$before = $lines.Count
W click $target $buttonX $buttonY --cursor
Start-Sleep -Milliseconds 800
$lines = LogLines
$results['click --cursor button'] = ($lines.Count -gt $before) -and (($lines -join ' ') -match 'button')
Write-Output ('   log: ' + ($lines -join ' | '))

Write-Output ''
Write-Output '-- default click on the form background'
$before = $lines.Count
W click $target $formX $formY
Start-Sleep -Milliseconds 800
$lines = LogLines
$results['click default form'] = ($lines.Count -gt $before)
Write-Output ('   log: ' + ($lines -join ' | '))

Write-Output ''
Write-Output '-- --cursor click on the form background'
$before = $lines.Count
W click $target $formX $formY --cursor
Start-Sleep -Milliseconds 800
$lines = LogLines
$results['click --cursor form'] = ($lines.Count -gt $before)
Write-Output ('   log: ' + ($lines -join ' | '))

Write-Output ''
Write-Output '== summary'
foreach ($k in $results.Keys) {
    Write-Output ("   {0,-22} {1}" -f $k, $(if ($results[$k]) { 'WORKS' } else { 'does not work' }))
}

[System.Windows.Forms.Cursor]::Position = $startCursor
W close $target | Out-Null
