# keys-test.ps1 - test the keys verb on a window we open ourselves.
# The test window logs each control key it receives, so a false success shows up.

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'
$app = Join-Path $here 'keysapp.ps1'
$log = Join-Path $env:TEMP 'winctl-keystest.log'

function W { param([Parameter(ValueFromRemainingArguments = $true)]$a) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a }
function Out { param($a) ($a | Out-String).Trim() }

if (Test-Path $log) { Remove-Item -LiteralPath $log -Force }
$results = [ordered]@{}

$tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
$name = "winctl-keys-$tag"
$p1 = Start-Process powershell.exe -PassThru -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Name', $name, '-Log', $log

try {
    $found = Out (W wait $name 20)
    $hwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
    $results['test window opens'] = [bool]$hwnd
    if (-not $hwnd) { throw 'test window did not open' }
    $t = "hwnd:$hwnd"
    Start-Sleep -Milliseconds 400

    $typed = Out (W type $t 'hello hands')
    $results['type reports ok'] = ($typed -match 'type=ok')
    Write-Host "    type: $typed"

    $saved = Out (W keys $t '^s')
    $results['ctrl+s reports ok'] = ($saved -match 'keys=ok')
    $results['ctrl+s shows a title change'] = ($saved -match 'title_changed')
    $title = Out (W find $t)
    $results['test window saw ctrl+s'] = ($title -match 'saved:')
    Write-Host "    save: $saved"

    $closed = Out (W keys $t '^w')
    $results['ctrl+w reports ok'] = ($closed -match 'keys=ok')
    $results['ctrl+w closed the window'] = ($closed -match 'window_closed=yes')
    Write-Host "    close: $closed"

    # The keys really arrived: the test window wrote both of them to its log.
    $lines = if (Test-Path $log) { @(Get-Content -LiteralPath $log) } else { @() }
    $results['log holds ctrl+S and ctrl+W'] = ($lines -contains 'ctrl+S') -and ($lines -contains 'ctrl+W')
    Write-Host ('    log: ' + ($lines -join ', '))

    # Failure case 1: the window is gone, so nothing can be sent to it.
    $deadText = ''
    try { $deadText = Out (W keys $t '^s' 2>&1) } catch { $deadText = "$_" }
    $results['dead window gives a clear error'] = ($deadText -match 'No window matched') -or ($deadText -match 'keys=failed')
    Write-Host ("    dead window: " + ($deadText -split "`n")[0])

    # Failure case 2: a window that cannot take the focus must never report success.
    $dname = "winctl-keys-$tag-off"
    $p2 = Start-Process powershell.exe -PassThru -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Name', $dname, '-Log', $log, '-Mode', 'disabled'
    $dfound = Out (W wait $dname 20)
    $dhwnd = [regex]::Match($dfound, '0x[0-9A-Fa-f]+').Value
    $badText = ''
    if ($dhwnd) { try { $badText = Out (W keys "hwnd:$dhwnd" '^s' 2>&1) } catch { $badText = "$_" } }
    $results['window that ignores keys never says ok'] = ($badText -notmatch 'keys=ok')
    $results['it says the effect was none, or names a reason'] = ($badText -match 'effect=none') -or ($badText -match 'reason=')
    Write-Host ("    no focus: " + ($badText -split "`n")[0])
    if ($dhwnd) { try { [void](Out (W close "hwnd:$dhwnd")) } catch { } }
}
catch {
    Write-Host "    error: $_"
}
finally {
    # Close only the two windows this test started.
    foreach ($p in @($p1, $p2)) {
        if ($p -and -not $p.HasExited) {
            try { $p.CloseMainWindow() | Out-Null } catch { }
            Start-Sleep -Milliseconds 300
            if (-not $p.HasExited) { try { $p.Kill() } catch { } }
        }
    }
}

Write-Host ''
Write-Host '== summary'
$fail = 0
foreach ($k in $results.Keys) {
    $ok = [bool]$results[$k]
    if (-not $ok) { $fail++ }
    $label = if ($ok) { 'PASS' } else { 'FAIL' }
    Write-Host "   $label  $k"
}
Write-Host "   checks: $($results.Count)  failures: $fail"
if ($fail -gt 0) { Write-Host '   RESULT: some checks failed'; exit 1 }
Write-Host '   RESULT: all checks passed'
