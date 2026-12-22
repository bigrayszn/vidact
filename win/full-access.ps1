# full-access.ps1 - make every local agent on this PC use the whole machine and
# reach for Vidact by default.
#
# What it changes (each file is backed up with a timestamp first, and running
# it twice changes nothing):
#   * OpenCode  ~/.config/opencode/opencode.json
#       - permission map: every action allowed (V1 map; the V2 permissions
#         array is rejected by Kilo/OpenCode V1 and is removed)
#       - instructions: the shared Vidact rules file
#       - vidact-core MCP entry with codemode=false and protocol=legacy
#       - capabilities.tools = true on every configured Ollama model
#   * Kilo CLI  ~/.config/kilo/kilo.jsonc
#   * Kilo Desktop  ...\kilo.core\agent\runtime\config\kilo\kilo.jsonc
#       - valid V1 permission map allowing vidact-core tools and every action
#       - instructions: the shared Vidact rules file
#       - vidact-core MCP entry; legacy vidact/hands/filesystem entries removed
#   * Freebuff  %USERPROFILE%\FREEBUFF
#       - a managed block in AGENTS.md (full access + Vidact is the default)
#       - skills\vidact\SKILL.md (the same abilities as a skill)
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\full-access.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\full-access.ps1 -Verify
#
# Permissions are the V1 per-tool map: { "read": "allow", "vidact-core_*": "allow", ... }.

param(
    [switch]$Verify,
    [string]$VidactRules = '',
    [string]$OpencodeConfig = (Join-Path $env:USERPROFILE '.config\opencode\opencode.json'),
    [string]$KiloConfig = (Join-Path $env:APPDATA 'Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc'),
    [string]$KiloCliConfig = (Join-Path $env:USERPROFILE '.config\kilo\kilo.jsonc'),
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
$basePermKeys = @('read', 'edit', 'glob', 'grep', 'list', 'bash', 'webfetch', 'todowrite',
    'external_directory', 'question', 'task', 'websearch', 'semantic_search', 'codesearch', 'lsp',
    'skill', 'todoread', 'doom_loop')
$vidactTools = @('open', 'windows', 'see', 'click_text', 'press', 'type', 'keys', 'tool_find',
    'tool_install', 'skill_read', 'skill_save', 'remember', 'recall')
$allowKeys = @($basePermKeys + @('vidact-core_*') + @($vidactTools | ForEach-Object { "vidact-core_$_" }))

function Write-Utf8([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function Save-Backup([string]$Path, [string]$Suffix) {
    $ts = Get-Date -Format 'yyyyMMdd-HHmmss'
    $bak = "$Path.$Suffix-$ts"
    if (Test-Path -LiteralPath $bak) { $bak = "$Path.$Suffix-$ts-$((Get-Random -Max 9999))" }
    Copy-Item -LiteralPath $Path -Destination $bak -Force
    return $bak
}

function Write-DiffFile([string]$Bak, [string]$Path) {
    $oldEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        $diff = & git -c core.safecrlf=false diff --no-index --no-color -- "$Bak" "$Path" 2>$null
        if ($diff) {
            $out = "$Bak.diff"
            Write-Utf8 $out (($diff -join "`n") + "`n")
            return $out
        }
    } catch { } finally { $ErrorActionPreference = $oldEap }
    return ''
}

function Read-JsonLoose([string]$Path) {
    $raw = [IO.File]::ReadAllText($Path).TrimStart([char]0xFEFF)
    try { return ($raw | ConvertFrom-Json) } catch { }
    $sb = New-Object System.Text.StringBuilder
    $inStr = $false; $esc = $false; $i = 0
    while ($i -lt $raw.Length) {
        $c = $raw[$i]
        $n = [char]0; if ($i + 1 -lt $raw.Length) { $n = $raw[$i + 1] }
        if ($inStr) {
            [void]$sb.Append($c)
            if ($esc) { $esc = $false } elseif ($c -eq '\') { $esc = $true } elseif ($c -eq '"') { $inStr = $false }
            $i++; continue
        }
        if ($c -eq '"') { $inStr = $true; [void]$sb.Append($c); $i++; continue }
        if ($c -eq '/' -and $n -eq '/') { while ($i -lt $raw.Length -and $raw[$i] -ne "`n") { $i++ }; continue }
        if ($c -eq '/' -and $n -eq '*') {
            $i += 2
            while ($i + 1 -lt $raw.Length -and -not ($raw[$i] -eq '*' -and $raw[$i + 1] -eq '/')) { $i++ }
            $i += 2; continue
        }
        [void]$sb.Append($c); $i++
    }
    return ($sb.ToString() | ConvertFrom-Json)
}

function Has-Prop($Obj, [string]$Name) {
    return ($null -ne $Obj -and ($Obj.PSObject.Properties.Name -contains $Name))
}

function Ensure-Obj($Parent, [string]$Name) {
    if ((Has-Prop $Parent $Name) -and ($Parent.$Name -is [pscustomobject])) { return $Parent.$Name }
    $o = [pscustomobject]@{}
    $Parent | Add-Member -NotePropertyName $Name -NotePropertyValue $o -Force
    return $o
}

function Set-Prop($Obj, [string]$Name, $Value) {
    if (Has-Prop $Obj $Name) { $Obj.$Name = $Value }
    else { $Obj | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}

function Add-AllowAll([object]$Config, [System.Collections.ArrayList]$Notes) {
    if ($Config.PSObject.Properties['permissions']) {
        $Config.PSObject.Properties.Remove('permissions')
        [void]$Notes.Add('remove invalid V2 permissions array; use V1 permission map')
    }
    $perm = Ensure-Obj $Config 'permission'
    $added = 0
    foreach ($k in $allowKeys) {
        if (-not (Has-Prop $perm $k)) {
            $perm | Add-Member -NotePropertyName $k -NotePropertyValue 'allow'
            $added++
        } elseif ([string]$perm.$k -ne 'allow') {
            $perm.$k = 'allow'
            $added++
        }
    }
    if ($added -gt 0) { [void]$Notes.Add("set permission allow-all ($added keys)") }
}

function Add-Rules([object]$Config, [string]$RulesPath, [System.Collections.ArrayList]$Notes) {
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
    $before = ($list -join '|')
    $after = ($out -join '|')
    $Config | Add-Member -NotePropertyName instructions -NotePropertyValue $out -Force
    if ($before -ne $after) { [void]$Notes.Add("instructions include $RulesPath") }
}

function Add-ToolCapabilities([object]$Config, [System.Collections.ArrayList]$Notes) {
    $patched = 0
    $containers = @()
    if ($Config.PSObject.Properties['providers']) { $containers += $Config.providers }
    if ($Config.PSObject.Properties['provider']) { $containers += $Config.provider }
    foreach ($c in $containers) {
        if (-not $c -or -not $c.PSObject.Properties['ollama']) { continue }
        $ollama = $c.ollama
        if (-not $ollama.PSObject.Properties['models']) { continue }
        foreach ($m in $ollama.models.PSObject.Properties) {
            $model = $m.Value
            if (-not $model.PSObject.Properties['capabilities']) {
                $model | Add-Member -NotePropertyName capabilities -NotePropertyValue ([pscustomobject]@{ tools = $true }) -Force
                $patched++
            } elseif ($model.capabilities.tools -ne $true) {
                $model.capabilities | Add-Member -NotePropertyName tools -NotePropertyValue $true -Force
                $patched++
            }
        }
    }
    if ($patched -gt 0) { [void]$Notes.Add("$patched model(s) tools=true") }
}

function Add-VidactCore([object]$Config, [string]$Kind, [System.Collections.ArrayList]$Notes) {
    $core = Join-Path $PSScriptRoot 'vidact-core.ps1'
    $cmd = @('powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $core, '-Serve')
    $legacy = @('vidact', 'hands', 'filesystem')
    if ($Kind -eq 'opencode') {
        $mcp = Ensure-Obj $Config 'mcp'
        $servers = Ensure-Obj $mcp 'servers'
        foreach ($n in $legacy) {
            if (Has-Prop $servers $n) { $servers.PSObject.Properties.Remove($n); [void]$Notes.Add("remove legacy mcp.servers.$n") }
        }
        $entry = [pscustomobject]@{ type = 'local'; command = $cmd; enabled = $true; codemode = $false; protocol = 'legacy' }
        $existing = if (Has-Prop $servers 'vidact-core') { $servers.'vidact-core' | ConvertTo-Json -Depth 10 -Compress } else { '' }
        $want = $entry | ConvertTo-Json -Depth 10 -Compress
        if ($existing -ne $want) {
            $servers | Add-Member -NotePropertyName 'vidact-core' -NotePropertyValue $entry -Force
            [void]$Notes.Add('wire vidact-core MCP (codemode=false, protocol=legacy)')
        }
    } else {
        $mcp = Ensure-Obj $Config 'mcp'
        foreach ($n in $legacy) {
            if (Has-Prop $mcp $n) { $mcp.PSObject.Properties.Remove($n); [void]$Notes.Add("remove legacy mcp.$n") }
        }
        $entry = [pscustomobject]@{ type = 'local'; command = $cmd; enabled = $true }
        $existing = if (Has-Prop $mcp 'vidact-core') { $mcp.'vidact-core' | ConvertTo-Json -Depth 10 -Compress } else { '' }
        $want = $entry | ConvertTo-Json -Depth 10 -Compress
        if ($existing -ne $want) {
            $mcp | Add-Member -NotePropertyName 'vidact-core' -NotePropertyValue $entry -Force
            [void]$Notes.Add('wire vidact-core MCP')
        }
    }
}

function Update-JsonConfig([string]$Path, [string]$Label, [string]$Kind, [switch]$OllamaTools) {
    if (-not (Test-Path -LiteralPath $Path)) { Write-Host "  skip $Label (not found: $Path)"; return }
    try { $cfg = Read-JsonLoose $Path } catch {
        Write-Host "  SKIP $Label (not valid JSON: $($_.Exception.Message))"
        return
    }
    $before = $cfg | ConvertTo-Json -Depth 40
    $notes = New-Object System.Collections.ArrayList
    Add-AllowAll $cfg $notes
    Add-VidactCore $cfg $Kind $notes
    if (Test-Path -LiteralPath $VidactRules) { Add-Rules $cfg $VidactRules.Replace('\', '/') $notes }
    if ($OllamaTools) { Add-ToolCapabilities $cfg $notes }
    $out = $cfg | ConvertTo-Json -Depth 40
    if ($out -eq $before -or $notes.Count -eq 0) { Write-Host "  ok   $Label (already full access)"; return }
    if ($Verify) {
        Write-Host "  TODO $Label (would: $($notes -join '; '))"
        return
    }
    $bak = Save-Backup $Path 'bak-fullaccess'
    Write-Utf8 $Path ($out + "`n")
    try { $null = Read-JsonLoose $Path } catch {
        Copy-Item -LiteralPath $bak -Destination $Path -Force
        Write-Host "  FAIL $Label (write did not parse; reverted)"
        return
    }
    $diff = Write-DiffFile $bak $Path
    Write-Host "  done $Label ($($notes -join '; '); backup: $bak)" + $(if ($diff) { " diff: $diff" } else { '' })
}

# ------------------------------------------------------------------ OpenCode
Write-Host "OpenCode:"
Update-JsonConfig $OpencodeConfig 'opencode.json' 'opencode' -OllamaTools

# ------------------------------------------------------------------ Kilo
Write-Host "Kilo CLI:"
Update-JsonConfig $KiloCliConfig 'kilo.jsonc' 'kilo'
Write-Host "Kilo Desktop:"
Update-JsonConfig $KiloConfig 'kilo.jsonc' 'kilo'

# An older install copied its rules into ~/.config/kilo/vidact-default.md and
# listed that file in Kilo's instructions. Refresh it so it no longer names
# retired vidact_* MCP tools.
$staleRules = Join-Path $env:USERPROFILE '.config\kilo\vidact-default.md'
if ((Test-Path -LiteralPath $staleRules) -and (Test-Path -LiteralPath $VidactRules)) {
    $wantRules = [IO.File]::ReadAllText($VidactRules)
    $haveRules = [IO.File]::ReadAllText($staleRules)
    if ($haveRules -ne $wantRules) {
        if ($Verify) { Write-Host "  TODO $staleRules (would refresh stale vidact_* rules)" }
        else {
            $rbak = Save-Backup $staleRules 'bak-fullaccess'
            Write-Utf8 $staleRules $wantRules
            Write-Host "  done $staleRules (refreshed to latest rules; backup: $rbak)"
        }
    } else { Write-Host "  ok   $staleRules (latest rules)" }
}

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

Vidact is the default for anything about the screen, an app, or the desktop.
The latest shared MCP server is `vidact-core` (13 tools: windows, see,
click_text, press, type, keys, open, tool_find, tool_install, skill_read,
skill_save, remember, recall). It is wired in `~\.agents\mcp.json`.

Vidact CLI:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\vidact.ps1 <command> [args]
```

Existing `win.ps1` verbs pass straight through (`see`, `list`, `focus`,
`findtext`, `uia-click`, `uia-text`, `type`, `keys`, `run`, `shot`). Whole tasks
with a local model: `agent.ps1 run "<task>" --bg`. Planned, verified tasks:
`brain.ps1 "<task>" -Trust`. One front door for everything:
`vidact.ps1 do "<task>" -Trust`.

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
            $bak = if (Test-Path $agents) { Save-Backup $agents 'bak-fullaccess' } else { '' }
            Write-Utf8 $agents $new
            Write-Host "  done AGENTS.md (full access + Vidact default)" + $(if ($bak) { " backup: $bak" } else { '' })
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

The latest shared MCP server is `vidact-core` (13 tools). It is wired in
`~\.agents\mcp.json` and exposes: windows, see, click_text, press, type, keys,
open, tool_find, tool_install, skill_read, skill_save, remember, recall.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Users\offic\vidact\win\vidact.ps1 <command> [args]
```

Look: `see --screen`, `see <0xHWND>`, `list`, `uia <0xHWND>`.
Act: `focus`, `findtext --screen "text" --click`, `uia-click`, `uia-text`,
`type`, `keys`, `run`, `move`, `close`.
Whole task: `agent.ps1 run "<task>" --bg`, then `agent.ps1 status <id>`.
File tasks and app opens are handled deterministically by the task brain.
Planned, verified and learning tasks: `brain.ps1 "<task>"` (add `-Trust` to
skip confirmation prompts; `-SaveAs name` keeps a replayable skill).
One front door for everything: `vidact.ps1 <command>`.

Never invent coordinates; use a line from `see` or `findtext`. Verify the screen
after acting and report what changed.
'@
    $oldSkill = if (Test-Path $skill) { Get-Content -LiteralPath $skill -Raw } else { '' }
    if ($oldSkill -ne $skillText) {
        if ($Verify) { Write-Host "  TODO skills\vidact\SKILL.md (would update)" }
        else {
            New-Item -ItemType Directory -Force -Path $skillDir | Out-Null
            $bak = if (Test-Path $skill) { Save-Backup $skill 'bak-fullaccess' } else { '' }
            Write-Utf8 $skill $skillText
            Write-Host "  done skills\vidact\SKILL.md" + $(if ($bak) { " backup: $bak" } else { '' })
        }
    } else { Write-Host "  ok   skills\vidact\SKILL.md (already current)" }
}

Write-Host ""
if ($Verify) { Write-Host "Verify only: nothing was written." }
else { Write-Host "Full access is configured. Reload the clients (OpenCode reloads live; Kilo on next chat)." }
