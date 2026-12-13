# elevate-setup.ps1 - create (or remove) the one-time elevation helper.
#
# Running this asks Windows for administrator approval ONCE. It creates the
# scheduled task "Vidact-Elevated", which runs
#
#     powershell -File <this folder>\elevated-run.ps1
#
# as you, at the highest available level, only while you are logged on and only
# when it is started on demand. After that, `win.ps1 elevate <verb>` works
# without any further prompt.
#
# Remove it at any time with:
#     powershell -File .\elevate-setup.ps1 -Remove      (one UAC prompt)
# or, from the toolkit:
#     win.ps1 elevate off
#
# WHAT THIS MEANS, PLAINLY: while the task exists, any program running as you
# can ask it to act as administrator without a prompt. That is the price of
# "admin without asking again". Every call it answers is written to
# %LOCALAPPDATA%\Vidact\elevated.log, and the task is visible in Task Scheduler
# under the name Vidact-Elevated. Nothing is hidden, and nothing else persists.

param([switch]$Remove)

$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$runner = Join-Path $here 'elevated-run.ps1'
$win = Join-Path $here 'win.ps1'
$TaskName = 'Vidact-Elevated'

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-Task {
    try { return Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop } catch { return $null }
}

if ($Remove) {
    $task = Get-Task
    if (-not $task) {
        Write-Output 'elevate-setup=off (task was not present)'
        exit 0
    }
    if (-not (Test-Admin)) {
        Write-Output 'Need administrator rights to remove the task.'
        exit 2
    }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
    if (Get-Task) {
        Write-Output 'elevate-setup=failed still present'
        exit 1
    }
    Write-Output 'elevate-setup=off task removed'
    exit 0
}

if (-not (Test-Admin)) {
    Write-Output 'elevate-setup=failed needs admin. Run this from an elevated PowerShell,'
    Write-Output 'or just run:  win.ps1 elevate setup   (it asks for approval once).'
    exit 2
}
if (-not (Test-Path $runner)) { Write-Output "elevate-setup=failed missing $runner"; exit 1 }
if (-not (Test-Path $win)) { Write-Output "elevate-setup=failed missing $win"; exit 1 }

$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

$action = New-ScheduledTaskAction -Execute $psExe `
    -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $runner + '"')

# The trigger is never used: the task is only ever started on demand. It has to
# exist because Task Scheduler requires one.
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddYears(5)

# Interactive = only while this user is logged on, and inside the user's session,
# which is what lets it send input to real windows. Highest = elevated.
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest

$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -StartWhenAvailable

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
    -Principal $principal -Settings $settings -Force | Out-Null

$task = Get-Task
if (-not $task) { Write-Output 'elevate-setup=failed task not created'; exit 1 }
if ($task.Principal.RunLevel -ne 'Highest') {
    Write-Output "elevate-setup=failed runlevel=$($task.Principal.RunLevel)"
    exit 1
}

# Prove it answers at high integrity by running one harmless verb through it.
$dir = Join-Path $env:LOCALAPPDATA 'Vidact'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$id = [guid]::NewGuid().ToString('N')
$job = [ordered]@{ id = $id; verb = 'list'; args = @(); at = (Get-Date).ToString('o') }
[System.IO.File]::WriteAllText((Join-Path $dir 'job.json'), ($job | ConvertTo-Json -Depth 5),
    (New-Object System.Text.UTF8Encoding($false)))
Start-ScheduledTask -TaskName $TaskName
$resultFile = Join-Path $dir ("result-$id.json")
$deadline = (Get-Date).AddSeconds(60)
$res = $null
while ((Get-Date) -lt $deadline) {
    if (Test-Path $resultFile) {
        try { $res = Get-Content -Raw -LiteralPath $resultFile | ConvertFrom-Json } catch { }
        if ($res) { break }
    }
    Start-Sleep -Milliseconds 150
}
if (-not $res) {
    Write-Output 'elevate-setup=failed task created but did not answer in 60s'
    Write-Output 'Check Task Scheduler > Vidact-Elevated > Last Run Result.'
    exit 1
}
Remove-Item -LiteralPath $resultFile -Force -ErrorAction SilentlyContinue

Write-Output ("elevate-setup=ok task={0} runlevel={1} admin={2} integrity={3} ms={4}" -f `
    $TaskName, $task.Principal.RunLevel, $res.admin, $res.integrity, $res.ms)
Write-Output ("  every elevated call is logged to {0}" -f (Join-Path $dir 'elevated.log'))
exit 0
