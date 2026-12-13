# uia-tab-test.ps1 - close a Notepad tab through its "Close Tab" button.
# That button is hidden until the tab is active or hovered, so it tests uia-click.
$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'

function W { param([Parameter(ValueFromRemainingArguments = $true)]$a) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a }
function Out { param($a) ($a | Out-String).Trim() }

$results = [ordered]@{}
$dir = Join-Path $env:TEMP 'winctl-uia-tab'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$name = 'uia-tab-' + ([guid]::NewGuid().ToString('N').Substring(0, 6)) + '.txt'
$file = Join-Path $dir $name
Set-Content -Path $file -Value 'alpha' -Encoding UTF8

Start-Process notepad.exe -ArgumentList $file
Start-Sleep -Milliseconds 2000

$found = Out (W wait $name 15)
$hwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
$results['tab opens'] = [bool]$hwnd
if (-not $hwnd) { throw 'tab did not open' }
Start-Sleep -Milliseconds 800

# One command does the work, even though the button is not on screen.
$out = Out (W uia-click "hwnd:$hwnd" 'Close Tab' --inside $name)
Write-Output ('   ' + (($out -split "`n") | Where-Object { $_ -match 'uia-click=' } | Select-Object -First 1))
Write-Output ('   ' + (($out -split "`n") | Where-Object { $_ -match 'Error|throw' } | Select-Object -First 1))

$results['uia-click reports ok'] = ($out -match 'uia-click=ok')
$results['it says how it pressed the button'] = ($out -match 'how=(invoked|invoked-legacy|clicked|selected)')
$results['the tab is gone'] = ($out -match 'parent_gone=yes') -or ($out -match 'window_closed=yes')

Start-Sleep -Milliseconds 600
$still = Out (W list $name)
$results['no window still shows the tab'] = ($still -match 'count=0')

Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $dir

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
