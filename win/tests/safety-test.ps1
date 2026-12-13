# safety-test.ps1 - checks the guards in win.ps1 and the fixed default click.
# Opens two of our own test windows. Nothing else is touched.

$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'
$app = Join-Path $here 'clicktest.ps1'
$logA = Join-Path $env:TEMP 'winctl-safety-a.log'
$logB = Join-Path $env:TEMP 'winctl-safety-b.log'

function W {
    param([Parameter(ValueFromRemainingArguments = $true)]$a)
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a
}

function WText {
    param([Parameter(ValueFromRemainingArguments = $true)]$a)
    return ((& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a 2>&1) | Out-String).Trim()
}

$results = [ordered]@{}
Remove-Item $logA, $logB -ErrorAction SilentlyContinue

Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Log', $logA | Out-Null
Start-Process powershell.exe -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Log', $logB | Out-Null
Start-Sleep -Seconds 3

Write-Output '-- two test windows open'
$list = (W list winctl-clicktest) -join "`n"
$handles = [regex]::Matches($list, '(?m)^0x[0-9A-Fa-f]+') | ForEach-Object { $_.Value }
Write-Output ("   windows: " + ($handles -join ', '))
$results['two windows open'] = ($handles.Count -ge 2)

Write-Output ''
Write-Output '-- ambiguous selector must refuse'
$out = WText focus winctl-clicktest
Write-Output ('   ' + (($out -split "`r?`n") | Where-Object { $_ -match 'matched' } | Select-Object -First 1))
$results['ambiguous refused'] = ($out -match 'matched \d+ windows')

Write-Output ''
Write-Output '-- --first must still work'
$out = WText focus winctl-clicktest --first
Write-Output ('   ' + (($out -split "`r?`n") | Where-Object { $_ -match 'focus=' } | Select-Object -First 1))
$results['--first works'] = ($out -match 'focus=True')

Write-Output ''
Write-Output '-- shell window must be refused'
$out = WText close 'Program Manager'
Write-Output ('   ' + (($out -split "`r?`n") | Where-Object { $_ -match 'Refused' } | Select-Object -First 1))
$results['shell window refused'] = ($out -match 'Refused')

$target = "hwnd:$($handles[0])"

Write-Output ''
Write-Output '-- type with a fuzzy title must be refused'
$out = WText type winctl-clicktest 'hello'
Write-Output ('   ' + (($out -split "`r?`n") | Where-Object { $_ -match 'Refused' } | Select-Object -First 1))
$results['type fuzzy refused'] = ($out -match 'Refused')

Write-Output ''
Write-Output '-- type with --force works'
$out = WText type winctl-clicktest 'hello' --force --first
Write-Output ('   ' + (($out -split "`r?`n") | Where-Object { $_ -match 'type=' } | Select-Object -First 1))
$results['type --force works'] = ($out -match 'type=(ok|sent)')

Write-Output ''
Write-Output '-- click with a fuzzy title must be refused'
$out = WText click winctl-clicktest 120 70
Write-Output ('   ' + (($out -split "`r?`n") | Where-Object { $_ -match 'Refused' } | Select-Object -First 1))
$results['click fuzzy refused'] = ($out -match 'Refused')

Write-Output ''
Write-Output '-- click by handle works'
$out = WText click $target 120 70
Write-Output ('   ' + (($out -split "`r?`n") | Where-Object { $_ -match 'click=' } | Select-Object -First 1))
$results['click by handle works'] = ($out -match 'click=(posted|ok)')

Write-Output ''
Write-Output '-- default click on a button must now work'
Remove-Item $logA, $logB -ErrorAction SilentlyContinue
W click $target 120 70 | Out-Null
Start-Sleep -Milliseconds 900
$linesA = if (Test-Path $logA) { (Get-Content $logA) -join ' | ' } else { '' }
$linesB = if (Test-Path $logB) { (Get-Content $logB) -join ' | ' } else { '' }
Write-Output ("   logs: A=[" + $linesA + "] B=[" + $linesB + "]")
$results['default click on button'] = (($linesA + $linesB) -match 'button')

Write-Output ''
foreach ($h in $handles) { W close "hwnd:$h" | Out-Null }
Start-Sleep -Milliseconds 700
Remove-Item $logA, $logB -ErrorAction SilentlyContinue

Write-Output '== summary'
foreach ($k in $results.Keys) {
    Write-Output ("   {0,-26} {1}" -f $k, $(if ($results[$k]) { 'PASS' } else { 'FAIL' }))
}
