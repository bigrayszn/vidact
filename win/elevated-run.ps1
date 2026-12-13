# elevated-run.ps1 - the elevated half of Vidact.
#
# Windows will not let a normal-integrity process type into or click an elevated
# window (UIPI). This script is started by the "Vidact-Elevated" scheduled task,
# which runs at the highest available level inside your own interactive session,
# so it can drive those windows.
#
# It accepts exactly one job at a time from
#   %LOCALAPPDATA%\Vidact\job.json
# runs one whitelisted win.ps1 verb, and writes
#   %LOCALAPPDATA%\Vidact\result-<id>.json
# Every call is appended to %LOCALAPPDATA%\Vidact\elevated.log.
#
# It never runs arbitrary programs itself: only verbs of the toolkit next to it.

$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$win  = Join-Path $here 'win.ps1'
$dir  = Join-Path $env:LOCALAPPDATA 'Vidact'
$job  = Join-Path $dir 'job.json'
$logf = Join-Path $dir 'elevated.log'

# Only the toolkit's own verbs. 'elevate' is excluded so a job cannot recurse.
$allowed = @(
    'list', 'active', 'find', 'focus', 'type', 'keys', 'click', 'rect', 'move',
    'state', 'close', 'shot', 'wait', 'see', 'look', 'lookwin', 'findword',
    'clickword', 'findwordwin', 'clickwordwin', 'ocr', 'findtext', 'run',
    'clip-get', 'clip-set', 'uia', 'uia-text', 'uia-click', 'uia-set'
)

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-Integrity {
    try {
        $line = (whoami /groups 2>$null) | Select-String -Pattern 'Mandatory Label' | Select-Object -First 1
        if ($line -and ($line.Line -match '(Low|Medium|High|System)\s+Mandatory')) { return $Matches[1] }
    } catch { }
    return 'unknown'
}

function Quote-Ps {
    param([string]$s)
    return "'" + $s.Replace("'", "''") + "'"
}

function Write-Result {
    param([string]$Id, [int]$Code, [string[]]$Lines, [string]$Err, [long]$Ms)
    if (-not $Id) { return }
    $obj = [ordered]@{
        id        = $Id
        code      = $Code
        lines     = @($Lines)
        error     = $Err
        ms        = $Ms
        admin     = (Test-Admin)
        integrity = (Get-Integrity)
        user      = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        at        = (Get-Date).ToString('o')
    }
    $path = Join-Path $dir ("result-" + $Id + ".json")
    $tmp  = $path + '.tmp'
    $json = $obj | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Add-Log {
    param([string]$Id, [string]$Verb, [string[]]$Args, [int]$Code, [long]$Ms, [string]$Err)
    try {
        $who = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $text = (@($Args) -join ' ')
        if ($text.Length -gt 300) { $text = $text.Substring(0, 300) + '...' }
        $line = '{0} id={1} user={2} admin={3} verb={4} code={5} ms={6} args={7}' -f `
            (Get-Date).ToString('s'), $Id, $who, (Test-Admin), $Verb, $Code, $Ms, $text
        if ($Err) { $line += ' error=' + ($Err -split "`n")[0] }
        Add-Content -LiteralPath $logf -Value $line -Encoding UTF8
    } catch { }
}

$started = Get-Date
$id = ''
$verb = ''
$argsIn = @()
$code = 0
$errText = ''
$outLines = @()

try {
    if (-not (Test-Path $job)) {
        throw 'No job file. Start elevated work with: win.ps1 elevate <verb> ...'
    }

    $j = Get-Content -Raw -Encoding UTF8 -LiteralPath $job | ConvertFrom-Json
    $id = [string]$j.id
    $verb = [string]$j.verb
    if ($j.args) { $argsIn = @($j.args | ForEach-Object { [string]$_ }) }

    # Claim the job straight away so a refused or failed call never blocks the
    # next one. A second run cannot pick up the same work.
    Remove-Item -LiteralPath $job -Force -ErrorAction SilentlyContinue

    if (-not $id) { throw 'Job has no id.' }
    if (-not $verb) { throw 'Job has no verb.' }
    if ($allowed -notcontains $verb) { throw "Verb '$verb' is not allowed through the elevated helper." }
    if ($argsIn -contains '--batch') { throw 'Batch mode is not allowed through the elevated helper.' }
    if (-not (Test-Path $win)) { throw "Cannot find win.ps1 next to elevated-run.ps1." }

    $psExe  = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $wrapper = Join-Path $dir ('job-' + $id + '.ps1')
    $outF    = Join-Path $dir ('job-' + $id + '.out')
    $codeF   = Join-Path $dir ('job-' + $id + '.code')

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('$ErrorActionPreference = "Stop"')
    $lines.Add('$win = ' + (Quote-Ps $win))
    $lines.Add('$a = @(' + ((@($verb) + $argsIn | ForEach-Object { Quote-Ps $_ }) -join ', ') + ')')
    $lines.Add('$out = ' + (Quote-Ps $outF))
    $lines.Add('$utf8 = New-Object System.Text.UTF8Encoding($false)')
    $lines.Add('$code = 0')
    $lines.Add('try {')
    $lines.Add('  $all = @(& $win @a 2>&1 | ForEach-Object { "$_" })')
    $lines.Add('  [IO.File]::WriteAllLines($out, [string[]]$all, $utf8)')
    $lines.Add('} catch {')
    $lines.Add('  $code = 1')
    $lines.Add('  [IO.File]::WriteAllLines($out, [string[]]@([string]$_.Exception.Message), $utf8)')
    $lines.Add('}')
    $lines.Add('[IO.File]::WriteAllText(' + (Quote-Ps $codeF) + ', [string]$code, $utf8)')
    $lines.Add('exit $code')
    # The wrapper contains user text, so it is written as UTF-8 WITH a BOM:
    # Windows PowerShell 5.1 reads a BOM-less .ps1 as ANSI and mangles accents.
    [System.IO.File]::WriteAllLines($wrapper, $lines, (New-Object System.Text.UTF8Encoding($true)))

    # Start-Process -PassThru does not reliably expose ExitCode in Windows
    # PowerShell 5.1, so the child records its own exit code. The timeout is
    # enforced here; the code comes from the file.
    $p = Start-Process -FilePath $psExe `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $wrapper) `
        -PassThru -WindowStyle Hidden

    $limitMs = 180000
    if (-not $p.WaitForExit($limitMs)) {
        try { $p.Kill() } catch { }
        throw "The job ran longer than $([int]($limitMs / 1000)) seconds and was stopped."
    }

    $code = 1
    if (Test-Path $codeF) {
        try { $code = [int]((Get-Content -LiteralPath $codeF -Raw).Trim()) } catch { $code = 1 }
    }
    if (Test-Path $outF) { $outLines = @(Get-Content -LiteralPath $outF) }
    if ($code -ne 0 -and $outLines.Count -gt 0) { $errText = ([string]$outLines[-1]).Trim() }
} catch {
    $code = 1
    $errText = $_.Exception.Message
    $outLines = @()
}

$ms = [long]((Get-Date) - $started).TotalMilliseconds
Write-Result -Id $id -Code $code -Lines $outLines -Err $errText -Ms $ms
Add-Log -Id $id -Verb $verb -Args $argsIn -Code $code -Ms $ms -Err $errText

# Clean up this job's own scratch files.
try {
    foreach ($f in @($wrapper, $outF, $codeF)) {
        if ($f -and (Test-Path $f)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    }
} catch { }

exit 0
