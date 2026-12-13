# guard-test.ps1 - typing, clicking and closing must name one window.
# A title part is refused. A selector that fits two windows is refused too.
$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'
$app = Join-Path $here 'twowin.ps1'

function W { param([Parameter(ValueFromRemainingArguments = $true)]$a) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a 2>&1 }
function Out { param($a) ($a | Out-String).Trim() }
$results = [ordered]@{}

$proc = Start-Process powershell.exe -PassThru -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app
try {
    $null = Out (W wait 'winctl-guard' 20)
    Start-Sleep -Milliseconds 700
    # Find each window by its own title: the list order can change.
    $A = [regex]::Match((Out (W find 'winctl-guard A')), '0x[0-9A-Fa-f]+').Value
    $B = [regex]::Match((Out (W find 'winctl-guard B')), '0x[0-9A-Fa-f]+').Value
    $results['two guard windows open'] = ([bool]$A -and [bool]$B -and $A -ne $B)

    Write-Output "   windows: $A $B  pid=$($proc.Id)"

    $t1 = Out (W type 'winctl-guard A' hello)
    $results['type by title is refused'] = ($t1 -match 'Refused:')
    $results['refusal names the verb'] = ($t1 -match "'type'")
    Write-Output "   type by title: $(($t1 -split "`n")[0])"

    $c1 = Out (W click 'winctl-guard A' 10 10)
    $results['click by title is refused'] = ($c1 -match 'Refused:')

    $x1 = Out (W close 'winctl-guard A')
    $results['close by title is refused'] = ($x1 -match 'Refused:')

    $k1 = Out (W keys 'winctl-guard A' '^s')
    $results['keys by title is refused'] = ($k1 -match 'Refused:')

    $p1 = Out (W type "pid:$($proc.Id)" hello)
    $results['pid that fits two windows is refused'] = ($p1 -match 'fits 2 windows')
    Write-Output "   pid both: $(($p1 -split "`n")[0])"

    $still = Out (W uia-text "hwnd:$A")
    $results['nothing was typed into the window'] = ($still -notmatch 'hello')

    # Bring A to the front first, as a real caller would.
    $null = Out (W focus "hwnd:$A")
    Start-Sleep -Milliseconds 300
    $t2 = Out (W type "hwnd:$A" hello)
    $results['type by handle works'] = ($t2 -match 'type=ok')
    Write-Output "   type by handle: $t2"

    $null = Out (W focus "hwnd:$A")
    Start-Sleep -Milliseconds 300
    $f1 = Out (W type 'winctl-guard A' more --force)
    $results['--force still works when asked'] = ($f1 -match 'type=(ok|sent)')

    $x2 = Out (W close "hwnd:$B")
    $results['close B by handle works'] = ($x2 -match 'close=ok')
    $x3 = Out (W close "hwnd:$A")
    $results['close A by handle works'] = ($x3 -match 'close=ok')
    Start-Sleep -Milliseconds 900
    $left = Out (W list winctl-guard)
    $results['both windows are gone'] = ($left -match 'count=0')
}
catch {
    Write-Output "   error: $_"
}
finally {
    if ($proc -and -not $proc.HasExited) { try { $proc.Kill() } catch { } }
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
