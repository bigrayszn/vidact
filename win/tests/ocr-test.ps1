# ocr-test.ps1 - read text from our own test windows: in front, covered, and from a file.
$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'
$app = Join-Path $here 'clicktest.ps1'
$log = Join-Path $env:TEMP 'winctl-ocr-test.log'
$png = Join-Path $env:TEMP 'winctl-ocr-test.png'

function W {
    param([Parameter(ValueFromRemainingArguments = $true)]$a)
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a
}
function Out { param($a) ($a | Out-String) }

$results = [ordered]@{}

# Close test windows left over from an earlier run, ours only.
foreach ($line in @(Out (W list winctl-clicktest) -split "`n")) {
    $m = [regex]::Match($line, '^0x[0-9A-Fa-f]+')
    if ($m.Success) { Out (W close $m.Value) | Out-Null }
}

Remove-Item $log -ErrorAction SilentlyContinue
Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Log', $log | Out-Null
$found = Out (W wait 'winctl-clicktest' 20)
$hwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
if (-not $hwnd) { throw 'test window did not open' }
$target = "hwnd:$hwnd"
Write-Output "window: $target"

Write-Output ''
Write-Output '-- ocr, window in front'
$text = Out (W ocr $target)
Write-Output $text
$results['reads the button text'] = ($text -match 'PRESS')
$results['reads the label'] = ($text -match 'no click yet')
$results['reports a time'] = ($text -match 'ms=\d+')
$ms = 0
$mm = [regex]::Match($text, 'ms=(\d+)')
if ($mm.Success) { $ms = [int]$mm.Groups[1].Value }
$results['finishes under 3 seconds'] = ($ms -gt 0 -and $ms -lt 3000)

Write-Output ''
Write-Output '-- ocr --scale 1'
$one = Out (W ocr $target --scale 1)
Write-Output $one
$results['scale 1 still reads the text'] = ($one -match 'PRESS') -and ($one -match 'scale=1')

Write-Output ''
Write-Output '-- ocr --file (a saved picture)'
$shot = Out (W shot $target $png)
Write-Output $shot
$fromFile = Out (W ocr --file $png)
Write-Output $fromFile
$results['reads text from an image file'] = ($fromFile -match 'PRESS')

Write-Output ''
Write-Output '-- ocr --behind (window covered)'
Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Log', $log | Out-Null
$null = Out (W wait 'winctl-clicktest' 20)
Start-Sleep -Milliseconds 700
$front = Out (W active)
$frontHwnd = [regex]::Match($front, '0x[0-9A-Fa-f]+').Value
$covered = "hwnd:$hwnd"
if ($frontHwnd -eq $hwnd) {
    # Our window ended up in front: read the other one instead.
    $list = Out (W list winctl-clicktest)
    $all = [regex]::Matches($list, '0x[0-9A-Fa-f]+') | ForEach-Object { $_.Value }
    foreach ($h in $all) { if ($h -ne $hwnd) { $covered = "hwnd:$h" } }
}
Write-Output "   foreground: $frontHwnd / reading: $covered"
$behind = Out (W ocr $covered --behind)
Write-Output $behind
$results['behind reads a covered window'] = ($behind -match 'PRESS')
$results['behind did not need the front'] = ($behind -match 'ocr=ok')

Write-Output ''
# findtext --click is a real screen click. The test window must be in front,
# or the click lands on the window that covers it. Bring it forward and check.
$null = Out (W focus $hwnd)
Start-Sleep -Milliseconds 500
$nowFront = [regex]::Match((Out (W active)), '0x[0-9A-Fa-f]+').Value
if ($nowFront -ne $hwnd) { Write-Output "   setup: test window not in front (front=$nowFront, want $hwnd)" }
Write-Output '-- findtext PRESS ME --click'
$click = Out (W findtext $target 'PRESS ME' --click)
Write-Output ('   ' + $click.Trim())
# Wait for the click to reach the test window (up to 5 s) instead of a fixed sleep.
$deadline = (Get-Date).AddSeconds(5)
while (-not (Test-Path $log) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 100 }
Start-Sleep -Milliseconds 200
$logged = if (Test-Path $log) { (Get-Content $log) -join ' | ' } else { '(nothing)' }
Write-Output ("   log: " + $logged)
$results['findtext finds the phrase'] = ($click -match 'found=')
$results['findtext click works'] = ($logged -match 'button')

Start-Sleep -Milliseconds 300
foreach ($line in @(Out (W list winctl-clicktest) -split "`n")) {
    $m = [regex]::Match($line, '^0x[0-9A-Fa-f]+')
    if ($m.Success) { Out (W close $m.Value) | Out-Null }
}
Remove-Item $log, $png -ErrorAction SilentlyContinue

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
