# ocr-image-test.ps1 - read a window that only draws pixels, then click its words.
# This is the "app with no text API" case.
$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'
$app = Join-Path $here 'imagewin.ps1'
$log = Join-Path $env:TEMP 'winctl-imagewin.log'

function W { param([Parameter(ValueFromRemainingArguments = $true)]$a) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a 2>&1 }
function Out { param($a) ($a | Out-String).Trim() }
$results = [ordered]@{}

Remove-Item $log -ErrorAction SilentlyContinue
$proc = Start-Process powershell.exe -PassThru -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Log', $log
try {
    $found = Out (W wait 'winctl-imagewin' 20)
    $hwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
    $results['image window opens'] = [bool]$hwnd
    if (-not $hwnd) { throw 'window did not open' }
    $t = "hwnd:$hwnd"
    Start-Sleep -Milliseconds 800

    $uia = Out (W uia-text $t)
    $results['the window has no text API'] = ($uia -match 'uia-text chars=0')
    Write-Output "   uia-text: $(($uia -split "`n")[0])"

    $ocr = Out (W ocr $t)
    Write-Output "   ocr: $(($ocr -split "`n" | Where-Object { $_ -match 'ocr=' }) | Select-Object -First 1)"
    $results['ocr reads the big words'] = ($ocr -match 'IMAGE WINDOW 42')
    $results['ocr reads the small words'] = ($ocr -match 'no text api here')
    $results['ocr reports its time'] = ($ocr -match 'ms=\d+')

    $see = Out (W see $t)
    $results['see prints a screen position for each line'] = ($see -match '\[\d+,\d+\] IMAGE WINDOW 42')
    Write-Output "   see: $(($see -split "`n")[0])"

    $click = Out (W findtext $t 'PRESS HERE' --click)
    Write-Output "   click: $(($click -split "`n" | Where-Object { $_ -match 'found=' }) | Select-Object -First 1)"
    $results['click on drawn words works'] = ($click -match 'click=ok')
    Start-Sleep -Milliseconds 600
    $got = if (Test-Path $log) { (Get-Content $log) -join ' | ' } else { '(nothing)' }
    $results['the window received the click'] = ($got -match 'click')
    Write-Output "   log: $got"
}
catch {
    Write-Output "   error: $_"
}
finally {
    if ($proc -and -not $proc.HasExited) { try { $proc.CloseMainWindow() | Out-Null } catch { }; Start-Sleep -Milliseconds 300; if (-not $proc.HasExited) { try { $proc.Kill() } catch { } } }
    Remove-Item $log -ErrorAction SilentlyContinue
}

Write-Output ''
Write-Output '== summary'
$fail = 0
foreach ($k in $results.Keys) {
    $ok = [bool]$results[$k]
    if (-not $ok) { $fail++ }
    $label = if ($ok) { 'PASS' } else { 'FAIL' }
    Write-Output ("   {0}  {1}" -f $label, $k)
}
Write-Output "   checks: $($results.Count)  failures: $fail"
if ($fail -gt 0) { Write-Output '   RESULT: some checks failed'; exit 1 }
Write-Output '   RESULT: all checks passed'
