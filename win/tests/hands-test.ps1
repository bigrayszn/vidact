# hands-test.ps1 - prove a local model can drive a window through hands.py.
# Opens our own test window, asks the model to type into it and save it,
# then checks the window and the app log.

param([string]$Model = 'abliterated-4b-32k:latest', [string]$Task = 'basic')

$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'
$app = Join-Path $here 'keysapp.ps1'
$hands = Join-Path (Split-Path -Parent (Split-Path -Parent $here)) 'hands.py'
$log = Join-Path $env:TEMP 'winctl-keystest.log'

function W { param([Parameter(ValueFromRemainingArguments = $true)]$a) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a }
function Out { param($a) ($a | Out-String).Trim() }

if (Test-Path $log) { Remove-Item -LiteralPath $log -Force }
$results = [ordered]@{}

$tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
$name = "winctl-hands-$tag"
$proc = Start-Process powershell.exe -PassThru -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $app, '-Name', $name, '-Log', $log

try {
    $found = Out (W wait $name 20)
    $hwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
    $results['test window opens'] = [bool]$hwnd
    if (-not $hwnd) { throw 'test window did not open' }
    Start-Sleep -Milliseconds 500

    if ($Task -eq 'discover') {
        # The model gets no handle: it must find the window itself, maximize it,
        # type, save, and read the result back.
        $prompt = "Find the window whose title holds $name with the hands tool. " +
                  "Make that window maximized. Type the text hands-work into its text box. " +
                  "Then press Ctrl+S in that same window. Then tell me its title. " +
                  "Do not touch any other window."
    } else {
        $prompt = "Type the text hands-work into the text box of the window named $name. " +
                  "Its handle is $hwnd. Then press Ctrl+S in the same window. " +
                  "Then tell me the window title. Do not touch any other window."
    }
    Write-Host "    prompt: $prompt"
    Write-Host '    model is thinking...'
    $modelOut = Out (& py -3 $hands --model $Model --steps 6 $prompt 2>&1)
    Write-Host '    --- model session ---'
    $modelOut -split "`n" | ForEach-Object { Write-Host "    $_" }
    Write-Host '    ---------------------'

    $title = Out (W find $name)
    $results['window shows a saved title'] = ($title -match 'saved:')
    $text = Out (W uia-text "hwnd:$hwnd")
    $results['typed text is in the window'] = ($text -match 'hands-work')
    $lines = if (Test-Path $log) { @(Get-Content -LiteralPath $log) } else { @() }
    $results['window saw Ctrl+S'] = ($lines -contains 'ctrl+S')
    $results['model gave a final answer'] = ($modelOut -notmatch 'stopped after')
    if ($Task -eq 'discover') {
        $line = Out (W list $name)
        $results['window is maximized'] = ($line -match 'max')
    }
}
catch {
    Write-Host "    error: $_"
}
finally {
    if ($proc -and -not $proc.HasExited) {
        try { $proc.CloseMainWindow() | Out-Null } catch { }
        Start-Sleep -Milliseconds 300
        if (-not $proc.HasExited) { try { $proc.Kill() } catch { } }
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
