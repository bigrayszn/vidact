# shortcut-test.ps1 - prove Ctrl+A, Shift+Tab, F5 and Alt+F4 reach a real app.
# Opens its own Notepad window on a temp file and its own Explorer window on a
# temp folder. It never touches a window it did not start.
#
# Notepad 11 restores your other tabs into the window it opens. Every send is
# guarded: the window title must be this test's file, and Alt+F4 runs only when
# Notepad gave the test file a window of its own.

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win = Join-Path (Split-Path -Parent $here) 'win.ps1'

function W { param([Parameter(ValueFromRemainingArguments = $true)]$a) & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $win @a }
function Out { param($a) ($a | Out-String).Trim() }
function Hex2Long { param([string]$h) [Convert]::ToInt64(($h -replace '0x', ''), 16) }

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

# The editor text only. uia-text on Notepad also returns the tab strip, and the
# names of your other files then look like text this test typed.
function Doc-Text {
    param([string]$h)
    $el = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr](Hex2Long $h))
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::Document)
    $doc = $el.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
    if (-not $doc) { return (Out (W uia-text $h)) }
    $vp = $doc.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
    return $vp.Current.Value
}

function Tab-Count {
    param([string]$h)
    $el = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr](Hex2Long $h))
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::TabItem)
    return $el.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond).Count
}

function Uia-Names {
    param([string]$h)
    $el = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr](Hex2Long $h))
    $out = @()
    if ($el) {
        $all = $el.FindAll([System.Windows.Automation.TreeScope]::Descendants,
                           [System.Windows.Automation.Condition]::TrueCondition)
        foreach ($e in $all) { if ($e.Current.Name) { $out += $e.Current.Name } }
    }
    return $out
}

$results = [ordered]@{}
$skips = @()
$tag = [guid]::NewGuid().ToString('N').Substring(0, 6)

# ---------------------------------------------------------------- Notepad
$file = Join-Path $env:TEMP "vidact-shortcut-$tag.txt"
$leaf = Split-Path -Leaf $file
Set-Content -LiteralPath $file -Value '' -Encoding UTF8
$np = Start-Process notepad.exe -ArgumentList "`"$file`"" -PassThru
$npHwnd = ''
try {
    $found = Out (W wait $leaf 20)
    $npHwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
    $results['notepad opens'] = [bool]$npHwnd
    if (-not $npHwnd) { throw 'notepad did not open' }
    $n = "hwnd:$npHwnd"
    Start-Sleep -Milliseconds 800
    $tabs = Tab-Count $npHwnd
    Write-Host "    window has $tabs tab(s)"

    # Guard: my file must still be the tab in front.
    function Test-Mine { (Out (W find $leaf)) -match [regex]::Escape($npHwnd) }

    Write-Host ''
    Write-Host '-- notepad: Ctrl+A selects all'
    if (-not (Test-Mine)) { throw 'my file is no longer the tab in front' }
    [void](Out (W type $n 'alpha beta'))
    Start-Sleep -Milliseconds 300
    $sel = Out (W keys $n '^a')
    Start-Sleep -Milliseconds 300
    if (-not (Test-Mine)) { throw 'my file is no longer the tab in front' }
    [void](Out (W type $n 'X'))
    Start-Sleep -Milliseconds 400
    $text = (Doc-Text $npHwnd).Trim()
    $results['notepad ctrl+a selects all'] = ($text -eq 'X')
    Write-Host "    keys: $sel"
    Write-Host "    editor text: '$text'"

    Write-Host ''
    Write-Host '-- notepad: F5 inserts the time and date'
    $before = Doc-Text $npHwnd
    $f5 = Out (W keys $n '{F5}')
    Start-Sleep -Milliseconds 600
    $after = Doc-Text $npHwnd
    $results['notepad F5 inserts time'] = ($f5 -match 'keys=ok') -and ($after -match '\d{1,2}:\d{2}')
    Write-Host "    keys: $f5"
    Write-Host "    editor text: '$($after.Trim())'"

    Write-Host ''
    Write-Host '-- notepad: Shift+Tab reaches the window'
    $before = Doc-Text $npHwnd
    $stab = Out (W keys $n '+{TAB}')
    Start-Sleep -Milliseconds 400
    $after = Doc-Text $npHwnd
    $results['notepad shift+tab is delivered'] = ($stab -notmatch 'keys=failed') -and ($after.Length -ge $before.Length)
    Write-Host "    keys: $stab"

    Write-Host ''
    Write-Host '-- notepad: Alt+F4 closes it'
    if ($tabs -le 1) {
        $af4 = Out (W keys $n '%{F4}')
        Start-Sleep -Milliseconds 900
        $results['notepad alt+F4 closes it'] = ($af4 -match 'window_closed=yes')
        Write-Host "    keys: $af4"
    } else {
        $skips += "notepad alt+F4: the window also holds $tabs other tab(s), so closing it would touch them"
        Write-Host "    SKIP  this window holds $tabs tabs, one may be yours"
    }
}
catch { Write-Host "    error: $_" }
finally {
    # Save the temp file, then close it: no prompt and nothing left open.
    if ($npHwnd) {
        try {
            [void](Out (W keys "hwnd:$npHwnd" '^s'))
            Start-Sleep -Milliseconds 400
            $c = Out (W close "hwnd:$npHwnd")
            if ($c -match 'blocked') { [void](Out (W uia-click "hwnd:$npHwnd" "Don't save")) }
        }
        catch { }
    }
    if ($np -and -not $np.HasExited) { try { $np.Kill() } catch { } }
    Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------- Explorer
# A different prefix from the Notepad file: wait matches any title that
# holds the name, and "vidact-shortcut-<tag>" would pick the Notepad window.
$dir = Join-Path $env:TEMP "vidact-explorer-$tag"
New-Item -ItemType Directory -Force -Path $dir | Out-Null
1..3 | ForEach-Object { Set-Content -LiteralPath (Join-Path $dir "file$_.txt") -Value "x$_" }
$exHwnd = ''
try {
    Start-Process explorer.exe -ArgumentList "`"$dir`"" | Out-Null
    $folderName = Split-Path -Leaf $dir
    $found = Out (W wait $folderName 25)
    $exHwnd = [regex]::Match($found, '0x[0-9A-Fa-f]+').Value
    $results['explorer opens'] = [bool]$exHwnd
    if (-not $exHwnd) { throw 'explorer did not open' }
    $e = "hwnd:$exHwnd"
    Start-Sleep -Milliseconds 1200

    Write-Host ''
    Write-Host '-- explorer: Ctrl+A selects all files'
    $sel = Out (W keys $e '^a')
    Start-Sleep -Milliseconds 900
    $names = Uia-Names $exHwnd
    $stamp = ($names | Where-Object { $_ -match '\d+\s+item' } | Select-Object -First 1)
    $results['explorer ctrl+a selects all'] = ($sel -match 'keys=ok') -and ($stamp -match '3')
    Write-Host "    keys: $sel"
    Write-Host "    status bar: '$stamp'"

    Write-Host ''
    Write-Host '-- explorer: F5 refreshes'
    $f5 = Out (W keys $e '{F5}')
    Start-Sleep -Milliseconds 700
    $results['explorer F5 reaches the window'] = ($f5 -notmatch 'keys=failed')
    Write-Host "    keys: $f5"

    Write-Host ''
    Write-Host '-- explorer: Shift+Tab moves the focus'
    $stab = Out (W keys $e '+{TAB}')
    Start-Sleep -Milliseconds 700
    $results['explorer shift+tab reports the focus move'] = ($stab -match 'keys=ok') -and ($stab -match 'focus_moved=0x')
    Write-Host "    keys: $stab"

    Write-Host ''
    Write-Host '-- explorer: Alt+F4 closes it'
    $af4 = Out (W keys $e '%{F4}')
    Start-Sleep -Milliseconds 900
    $results['explorer alt+F4 closes it'] = ($af4 -match 'window_closed=yes')
    Write-Host "    keys: $af4"
}
catch { Write-Host "    error: $_" }
finally {
    if ($exHwnd) { try { [void](Out (W close "hwnd:$exHwnd")) } catch { } }
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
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
foreach ($s in $skips) { Write-Host "   SKIP  $s" }
Write-Host "   checks: $($results.Count)  failures: $fail"
if ($fail -gt 0) { Write-Host '   RESULT: some checks failed'; exit 1 }
Write-Host '   RESULT: all checks passed'
