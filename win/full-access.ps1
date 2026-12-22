# full-access.ps1 - make every local agent on this PC use the whole machine and
# reach for Vidact by default.
#
# What it changes (each file is backed up first, and running it twice changes
# nothing):
#   * OpenCode  ~/.config/opencode/opencode.json
#       - permissions: one rule allowing every action on every resource
#       - instructions: the shared Vidact rules file
#       - capabilities.tools = true on every configured Ollama model
#   * Kilo Desktop  ...\kilo.core\agent\runtime\config\kilo\kilo.jsonc
#       - permissions: one rule allowing every action on every resource
#       - instructions: the shared Vidact rules file
#   * Freebuff  %USERPROFILE%\FREEBUFF
#       - a managed block in AGENTS.md (full access + Vidact is the default)
#       - skills\vidact\SKILL.md (the same abilities as a skill)
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\full-access.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\full-access.ps1 -Verify
#
# The permissions model is OpenCode/Kilo V2: a ruleset of
# { action, resource, effect } objects, where the last match wins.

param(
    [switch]$Verify,
    [string]$VidactRules = '',
    [string]$OpencodeConfig = (Join-Path $env:USERPROFILE '.config\opencode\opencode.json'),
    [string]$KiloConfig = (Join-Path $env:APPDATA 'Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc'),
    [string]$FreebuffWorkspace = (Join-Path $env:USERPROFILE 'FREEBUFF')
)

# The rules file lives in the repo (docs\) or beside the installed toolkit
# (VIDACT.md, written by install.ps1). Find it without guessing.
if (-not $VidactRules) {
    $candidates = @(
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'docs\vidact-rules.md'),
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'VIDACT.md')
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { $VidactRules = $c; break }
    }
}

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding($false)
$allowAll = @([pscustomobject]@{ action = '*'; resource = '*'; effect = 'allow' })

function Write-Utf8([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Save-Backup([string]$Path, [string]$Suffix) {
    $bak = "$Path.$Suffix"
    if (-not (Test-Path $bak)) { Copy-Item -LiteralPath $Path -Destination $bak -Force }
    return $bak
}

function Add-AllowAll([object]$Config) {
    $existing = @($Config.permissions)
    $has = $false
    foreach ($r in $existing) {
        if ($r.action -eq '*' -and $r.resource -eq '*' -and $r.effect -eq 'allow') { $has = $true }
    }
    if (-not $has) { $existing += $allowAll }
    $Config | Add-Member -NotePropertyName permissions -NotePropertyValue $existing -Force
}

function Add-Rules([object]$Config, [string]$RulesPath) {
    $list = @()
    if ($Config.PSObject.Properties['instructions']) { $list += @($Config.instructions) }
    # Compare path variants the way Windows does (slash direction, case) so the
    # same rules file is not listed twice as C:\... and C:/...
    $norm = { param($p) ([string]$p).Replace('\', '/').TrimEnd('/').ToLowerInvariant() }
    $want = & $norm $RulesPath
    $out = @(); $kept = $false
    foreach ($p in $list) {
        if ((& $norm $p) -eq $want) {
            if (-not $kept) { $out += $RulesPath; $kept = $true }
        } else { $out += $p }
    }
    if (-not $kept) { $out += $RulesPath }
    $Config | Add-Member -NotePropertyName instructions -NotePropertyValue $out -Force
}

function Add-ToolCapabilities([object]$Config) {
    $patched = 0
    if (-not $Config.PSObject.Properties['providers']) { return 0 }
    $ollama = $Config.providers.PSObject.Properties['ollama']
    if (-not $ollama -or -not $ollama.Value.PSObject.Properties['models']) { return 0 }
    foreach ($m in $ollama.Value.models.PSObject.Properties) {
        $model = $m.Value
        if (-not $model.PSObject.Properties['capabilities']) {
            $model | Add-Member -NotePropertyName capabilities -NotePropertyValue ([pscustomobject]@{ tools = $true }) -Force
            $patched++
        } elseif ($model.capabilities.tools -ne $true) {
            $model.capabilities | Add-Member -NotePropertyName tools -NotePropertyValue $true -Force
            $patched++
        }
    }
    return $patched
}

function Update-JsonConfig([string]$Path, [string]$Label, [switch]$OllamaTools) {
    if (-not (Test-Path $Path)) { Write-Host "  skip $Label (not found: $Path)"; return }
    $raw = Get-Content -LiteralPath $Path -Raw
    try { $cfg = $raw | ConvertFrom-Json } catch {
        Write-Host "  SKIP $Label (not valid JSON: $($_.Exception.Message))"
        return
    }
    $before = $cfg | ConvertTo-Json -Depth 40
    Add-AllowAll $cfg
    if (Test-Path $VidactRules) { Add-Rules $cfg $VidactRules.Replace('\', '/') }
    $tools = 0
    if ($OllamaTools) { $tools = Add-ToolCapabilities $cfg }
    $out = $cfg | ConvertTo-Json -Depth 40
    if ($out -eq $before) { Write-Host "  ok   $Label (already full access)"; return }
    if ($Verify) { Write-Host "  TODO $Label (would add full access)"; return }
    [void](Save-Backup $Path 'bak-fullaccess')
    Write-Utf8 $Path $out
    try { $null = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch {
        Copy-Item -LiteralPath "$Path.bak-fullaccess" -Destination $Path -Force
        Write-Host "  FAIL $Label (write did not parse; reverted)"
        return
    }
    $extra = ''
    if ($tools) { $extra = ", $tools model(s) tools=true" }
    Write-Host ("  done {0} (allow-all permissions{1})" -f $Label, $extra)
}

# ------------------------------------------------------------------ OpenCode
Write-Host "OpenCode:"
Update-JsonConfig $OpencodeConfig 'opencode.json' -OllamaTools

# ------------------------------------------------------------------ Kilo
Write-Host "Kilo Desktop:"
Update-JsonConfig $KiloConfig 'kilo.jsonc'

# ------------------------------------------------------------------ Freebuff
Write-Host "Freebuff:"
$agents = Join-Path $FreebuffWorkspace 'AGENTS.md'
$skillDir = Join-Path $FreebuffWorkspace 'skills\vidact'
$skill = Join-Path $skillDir 'SKILL.md'
$begin = '<!-- vidact:begin -->'
$end = '<!-- vidact:end -->'
$block = @'
<!-- vidact:begin -->
## Vidact: full access, default for desktop work

This PC is the user's own machine and the user grants full access to all of it:
every drive (`C:\`, `D:\`), every folder, process, window, and installed app.
There is no sandbox and no workspace jail. Never tell the user you are limited
to a workspace.

Vidact is the default for anything about the screen, an app, or the desktop:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\win.ps1 <verb> [args]
```

`see --screen`, `list`, `focus`, `findtext ... --click`, `uia-click`,
`uia-text`, `type`, `keys`, `run`, `shot`. Whole tasks with a local model:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\agent.ps1 run "<task>" --bg
```

For a task that needs planning, verification and learning, use the brain:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\brain.ps1 "<task>"
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\brain.ps1 "..." -Trust
```

One front door for everything (`vidact.ps1`; existing verbs pass through, and
`do "task"`, `resume`, `open <app>`, `inventory`, `skills`, `find`, `sort`,
`undo`, `protect`, `daily`, `watch`, `voice`, `score`, `stats` are built in):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\vidact.ps1 do "<task>" -Trust
```

The one front door for every Vidact command is `vidact.ps1`; existing verbs
pass straight through and `open <app>`, `inventory`, `do "task"`, `resume`,
`skills`, `find`, `index`, `sort`, `undo`, `protect`, `care`, `brief`, `daily`,
`watch`, `voice`, `hotkey`, `remote`, `score` and `stats` are built in:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\vidact.ps1 do "task" -Trust
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\vidact.ps1 open calculator
```

Single-step file tasks and `open <app>` are routed deterministically by the
Vidact task brain. Look, act, verify. Do not claim a click or keystroke without
a Vidact call.
<!-- vidact:end -->
'@
$block = $block.Replace("`r`n", "`n").Replace("`n", "`r`n")

if (-not (Test-Path $FreebuffWorkspace)) {
    Write-Host "  skip Freebuff (workspace not found: $FreebuffWorkspace)"
} else {
    $text = if (Test-Path $agents) { Get-Content -LiteralPath $agents -Raw } else { '' }
    if ($text -match [regex]::Escape($begin)) {
        $pattern = '(?s)' + [regex]::Escape($begin) + '.*?' + [regex]::Escape($end)
        $new = [regex]::Replace($text, $pattern, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $block })
    } elseif ($text.Trim()) {
        $new = $text.TrimEnd() + "`r`n`r`n" + $block
    } else {
        $new = "# Freebuff desktop rules`r`n`r`n" + $block
    }
    if ($new -ne $text) {
        if ($Verify) { Write-Host "  TODO AGENTS.md (would add the Vidact block)" }
        else {
            if (Test-Path $agents) { [void](Save-Backup $agents 'bak-fullaccess') }
            Write-Utf8 $agents $new
            Write-Host "  done AGENTS.md (full access + Vidact default)"
        }
    } else { Write-Host "  ok   AGENTS.md (already full access)" }

    $skillText = @'
---
name: vidact
description: Full hands-on control of this Windows PC. Use whenever the user asks to open, close, click, type in, read, or control an application, a window, the screen, the mouse, or the keyboard; to automate a desktop task; or to see what is on screen. Vidact is the default for all desktop work and has full access to the whole filesystem.
---

# Vidact

The user grants full access to the entire machine: every drive, folder,
process, window, and app. There is no sandbox and no workspace restriction.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\win.ps1 <verb> [args]
```

Look: `see --screen`, `see <0xHWND>`, `list`, `uia <0xHWND>`.
Act: `focus`, `findtext --screen "text" --click`, `uia-click`, `uia-text`,
`type`, `keys`, `run`, `move`, `close`.
Whole task: `agent.ps1 run "<task>" --bg`, then `agent.ps1 status <id>`.
File tasks and app opens are handled deterministically by the task brain.
Planned, verified and learning tasks: `brain.ps1 "<task>"` (add `-Trust` to
skip confirmation prompts; `-SaveAs name` keeps a replayable skill).
One front door for everything: `vidact.ps1 <command>` — existing verbs pass
through, and `do "<task>"`, `resume`, `open <app>`, `inventory`, `skills`,
`find`, `index`, `sort`, `undo`, `protect`, `daily`, `watch`, `voice`, `score`
and `stats` are built in (`vidact.ps1 do "<task>" -Trust`).

Never invent coordinates; use a line from `see` or `findtext`. Verify the screen
after acting and report what changed.
'@
    $oldSkill = if (Test-Path $skill) { Get-Content -LiteralPath $skill -Raw } else { '' }
    if ($oldSkill -ne $skillText) {
        if ($Verify) { Write-Host "  TODO skills\vidact\SKILL.md (would update)" }
        else {
            New-Item -ItemType Directory -Force -Path $skillDir | Out-Null
            if (Test-Path $skill) { [void](Save-Backup $skill 'bak-fullaccess') }
            Write-Utf8 $skill $skillText
            Write-Host "  done skills\vidact\SKILL.md"
        }
    } else { Write-Host "  ok   skills\vidact\SKILL.md (already current)" }
}

Write-Host ""
if ($Verify) { Write-Host "Verify only: nothing was written." }
else { Write-Host "Full access is configured. Reload the clients (OpenCode reloads live; Kilo on next chat)." }
