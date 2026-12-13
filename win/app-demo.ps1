# app-demo.ps1 - drive a normal desktop app window (File Explorer or Notepad).
# Uses win.ps1 next to this file, in session mode: one PowerShell process runs
# every verb, and the window handle is reused with '@'.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File app-demo.ps1 -What explorer
#   powershell -NoProfile -ExecutionPolicy Bypass -File app-demo.ps1 -What notepad

param(
    [ValidateSet('explorer', 'notepad')]
    [string]$What = 'explorer',
    [string]$Folder = "$env:TEMP\winctl-demo"
)

$ErrorActionPreference = 'Stop'
$winctl = Join-Path $PSScriptRoot 'win.ps1'
if (-not (Test-Path $winctl)) { throw "win.ps1 not found next to this script." }

# One long-lived win.ps1 process. Commands go in on stdin, results come back
# on stdout, each answer closed by a __END__ line.
$script:WinctlProc = $null

function Start-Winctl {
    if ($script:WinctlProc) { return }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$winctl`" --session"
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $script:WinctlProc = [System.Diagnostics.Process]::Start($psi)
    # Skip the banner and anything else printed before the helper is ready.
    while ($true) {
        $l = $script:WinctlProc.StandardOutput.ReadLine()
        if ($null -eq $l -or $l -eq '__READY__') { break }
    }
}

function Stop-Winctl {
    if (-not $script:WinctlProc) { return }
    try { $script:WinctlProc.StandardInput.WriteLine('quit'); $script:WinctlProc.StandardInput.Flush() } catch { }
    try { [void]$script:WinctlProc.WaitForExit(3000) } catch { }
    try { if (-not $script:WinctlProc.HasExited) { $script:WinctlProc.Kill() } } catch { }
    $script:WinctlProc = $null
}

function Format-Arg {
    param([string]$A)
    if ($A -match '^[^"\s]*$') { return $A }
    return '"' + $A + '"'
}

function W {
    param([Parameter(ValueFromRemainingArguments = $true)]$ArgList)
    Start-Winctl
    $line = (@($ArgList) | ForEach-Object { Format-Arg ([string]$_) }) -join ' '
    $script:WinctlProc.StandardInput.WriteLine($line)
    $script:WinctlProc.StandardInput.Flush()
    $out = New-Object System.Collections.Generic.List[string]
    while ($true) {
        $l = $script:WinctlProc.StandardOutput.ReadLine()
        if ($null -eq $l) { break }
        if ($l -eq '__END__') { break }
        $out.Add($l)
    }
    if ($out.Count -gt 0 -and $out[0].StartsWith('__ERR ')) {
        throw ($out[0].Substring(6))
    }
    return $out
}

function Step {
    param([string]$Text)
    Write-Host ""
    Write-Host "== $Text"
}

function Get-Hwnd {
    param([string]$Text)
    $m = [regex]::Match($Text, '0x[0-9A-Fa-f]+')
    if (-not $m.Success) { throw "No window handle in: $Text" }
    return $m.Value
}

function Invoke-Explorer {
    $sub = Join-Path $Folder 'sub'
    New-Item -ItemType Directory -Force -Path $sub | Out-Null
    1..3 | ForEach-Object {
        Set-Content -Path (Join-Path $Folder "note-$_.txt") -Value "demo file $_" -Encoding UTF8
    }

    Step 'open File Explorer at the demo folder'
    Start-Process explorer.exe -ArgumentList $Folder
    $hwnd = Get-Hwnd ((W wait 'winctl-demo' 15) -join "`n")
    Write-Host "window handle: $hwnd"
    # The window exists before its toolbar is painted. Give the controls a moment.
    Start-Sleep -Milliseconds 900
    # '@' means the window the last verb used, so the handle is reused as is.
    $target = '@'

    Step 'read the window facts'
    W list $target

    Step 'read the controls (UI Automation)'
    W uia $target --max 10

    Step 'read the text in the window'
    W uia-text $target

    Step 'click the Large Icons button by name'
    W uia-click $target 'Large Icons'
    Start-Sleep -Milliseconds 800
    W shot $target (Join-Path $Folder 'view-icons.png')

    Step 'navigate with the keyboard: Ctrl+L, type a path, Enter'
    W keys $target '^l'
    Start-Sleep -Milliseconds 500
    W type $target $sub
    W keys $target '{ENTER}'
    Start-Sleep -Seconds 2

    Step 'check the new state and take a picture'
    W list $target
    W shot $target (Join-Path $Folder 'view-sub.png')
}

function Invoke-Notepad {
    $file = Join-Path $Folder 'note.txt'
    New-Item -ItemType Directory -Force -Path $Folder | Out-Null
    Set-Content -Path $file -Value 'first line' -Encoding UTF8

    Step 'open the file in Notepad'
    Start-Process notepad.exe -ArgumentList $file
    $hwnd = Get-Hwnd ((W wait 'note.txt' 15) -join "`n")
    Write-Host "window handle: $hwnd"
    $target = '@'

    Step 'read what the window shows'
    W uia-text $target

    Step 'type into it: move to the end, then type'
    W keys $target '^{END}'
    W keys $target '{ENTER}'
    W type $target 'typed by win.ps1'
    Start-Sleep -Milliseconds 800

    Step 'read it back to prove the text is there'
    W uia-text $target

    Step 'take a picture'
    W shot $target (Join-Path $Folder 'notepad.png')

    Step 'undo the typing, then close without a save prompt'
    W keys $target '^z'
    Start-Sleep -Milliseconds 500
    W close $target
    Start-Sleep -Seconds 1
    W list 'note.txt'
}

try {
    if ($What -eq 'explorer') { Invoke-Explorer } else { Invoke-Notepad }
} finally {
    Stop-Winctl
}
Write-Host ""
Write-Host "done: $What"
