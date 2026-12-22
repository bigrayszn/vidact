# setup-local-models.ps1 - give every local model full PC access, automatically.
#
# Discovers the models Ollama serves, then makes sure each one is configured
# in Kilo (CLI + Desktop runtime), OpenCode and Freebuff with:
#   * a model entry sized to the model (context matches Ollama's runtime window)
#   * the latest shared vidact-core MCP server (13 tools: eyes, hands, skills)
#   * allow permissions for those tools in the valid V1 permission map
#
# Legacy bloat servers (vidact, hands, filesystem) are removed so small local
# models are not drowned in tool definitions. Run it after `ollama pull
# <anything>`: new models are added, existing ones are left untouched, and
# every changed file is backed up first (<file>.bak-<yyyyMMdd-HHmmss>.diff).
# GGUF ctx/GPU tuning for Kilo's own local model server is kilo-tune.ps1's job;
# this script covers Ollama models and client wiring.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\setup-local-models.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\setup-local-models.ps1 -DryRun

param(
    [string]$OllamaUrl = 'http://127.0.0.1:11434',
    [string]$KiloConfig = (Join-Path $env:USERPROFILE '.config\kilo\kilo.jsonc'),
    [string]$KiloDesktopConfig = (Join-Path $env:APPDATA 'Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc'),
    [string]$OpenCodeConfig = (Join-Path $env:USERPROFILE '.config\opencode\opencode.json'),
    [string]$FreebuffMcp = (Join-Path $env:USERPROFILE '.agents\mcp.json'),
    [int]$Context = 0,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$CoreScript = Join-Path $PSScriptRoot 'vidact-core.ps1'
$CoreCommand = @('powershell', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CoreScript, '-Serve')
$basePermKeys = @('read', 'edit', 'glob', 'grep', 'list', 'bash', 'webfetch', 'todowrite',
    'external_directory', 'question', 'task', 'websearch', 'semantic_search', 'codesearch', 'lsp',
    'skill', 'todoread', 'doom_loop')
$vidactTools = @('open', 'windows', 'see', 'click_text', 'press', 'type', 'keys', 'tool_find',
    'tool_install', 'skill_read', 'skill_save', 'remember', 'recall')
$allowKeys = @($basePermKeys + @('vidact-core_*') + @($vidactTools | ForEach-Object { "vidact-core_$_" }))
$legacyNames = @('vidact', 'hands', 'filesystem')

if ($Context -le 0) {
    $envCtx = 0
    [void][int]::TryParse([string][Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User'), [ref]$envCtx)
    if ($envCtx -ge 16384) { $Context = $envCtx } else { $Context = 40960 }
}

# ------------------------------------------------------------------- helpers
function Read-JsonFile([string]$Path) {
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

function Save-JsonFile([string]$Path, $Obj, [string]$Label) {
    $json = $Obj | ConvertTo-Json -Depth 30
    if ($DryRun) {
        Write-Host "  [dry-run] would write $Label -> $Path"
        return $true
    }
    $bak = "$Path.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    if (Test-Path -LiteralPath $bak) { $bak = "$bak-$((Get-Random -Max 9999))" }
    Copy-Item -LiteralPath $Path -Destination $bak -Force
    [IO.File]::WriteAllText($Path, $json + "`n", $Utf8NoBom)
    try {
        $null = Read-JsonFile $Path
    } catch {
        Write-Host "  ERROR: $Label no longer parses after write; restoring $bak" -ForegroundColor Red
        Copy-Item -LiteralPath $bak -Destination $Path -Force
        return $false
    }
    $diffPath = ''
    $oldEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        $diff = & git -c core.safecrlf=false diff --no-index --no-color -- "$bak" "$Path" 2>$null
        if ($diff) {
            $diffPath = "$bak.diff"
            [IO.File]::WriteAllText($diffPath, (($diff -join "`n") + "`n"), $Utf8NoBom)
        }
    } catch { } finally { $ErrorActionPreference = $oldEap }
    Write-Host "  wrote $Label (backup: $bak)" + $(if ($diffPath) { " diff: $diffPath" } else { '' })
    return $true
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

function Get-CtxSize([string]$ModelName, [long]$SizeBytes) {
    return $Context
}

function Get-OutputSize([long]$SizeBytes) {
    if ($SizeBytes -gt 0 -and $SizeBytes -lt 4GB) { return 2048 }
    return 8192
}

function Get-DisplayName([string]$ModelId) {
    $base = ($ModelId -split ':')[0] -replace '[-_]', ' '
    $base = $base.Trim()
    if (-not $base) { $base = $ModelId }
    return "$base (local)"
}

function Ensure-AllowPermissions($Cfg, [string]$Label, [ref]$Changed) {
    if (Has-Prop $Cfg 'permissions') {
        $Cfg.PSObject.Properties.Remove('permissions')
        $Changed.Value = $true
        Write-Host "  $Label permission: removed invalid V2 permissions array"
    }
    $perm = Ensure-Obj $Cfg 'permission'
    foreach ($k in $allowKeys) {
        if (-not (Has-Prop $perm $k)) {
            Set-Prop $perm $k 'allow'; $Changed.Value = $true
        } elseif ([string]$perm.$k -ne 'allow') {
            Set-Prop $perm $k 'allow'; $Changed.Value = $true
        }
    }
}

function Ensure-KiloWiring($Cfg, [string]$Label, [ref]$Changed) {
    $mcp = Ensure-Obj $Cfg 'mcp'
    foreach ($n in $legacyNames) {
        if (Has-Prop $mcp $n) {
            $mcp.PSObject.Properties.Remove($n)
            $Changed.Value = $true
            Write-Host "  ${Label}: removed legacy mcp.$n"
        }
    }
    $entry = [pscustomobject]@{ type = 'local'; command = $CoreCommand; enabled = $true }
    $want = $entry | ConvertTo-Json -Depth 10 -Compress
    $have = if (Has-Prop $mcp 'vidact-core') { $mcp.'vidact-core' | ConvertTo-Json -Depth 10 -Compress } else { '' }
    if ($have -ne $want) {
        Set-Prop $mcp 'vidact-core' $entry
        $Changed.Value = $true
        Write-Host "  ${Label}: wired latest vidact-core MCP"
    }
    Ensure-AllowPermissions $Cfg $Label $Changed
}

# ---------------------------------------------------------------- discovery
Write-Host "== Ollama models at $OllamaUrl (context $Context)"
$ollamaModels = @()
try {
    $tags = Invoke-RestMethod "$OllamaUrl/api/tags" -TimeoutSec 10
    $ollamaModels = @($tags.models | ForEach-Object {
        [pscustomobject]@{ Id = $_.name; Size = [long]$_.size }
    })
} catch {
    Write-Host "  API unreachable ($($_.Exception.Message)); falling back to 'ollama list'." -ForegroundColor Yellow
    $ollamaExe = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe'
    if (Test-Path $ollamaExe) {
        (& $ollamaExe list) | Select-Object -Skip 1 | ForEach-Object {
            if ($_ -match '^(\S+)\s') { $ollamaModels += [pscustomobject]@{ Id = $Matches[1]; Size = 0 } }
        }
    }
}
if ($ollamaModels.Count -eq 0) { throw "No Ollama models found; is Ollama running at $OllamaUrl?" }
$ollamaModels | ForEach-Object { Write-Host "  $($_.Id)  ctx=$(Get-CtxSize $_.Id $_.Size) out=$(Get-OutputSize $_.Size)" }

# ---------------------------------------------------------------------- Kilo
if (Test-Path -LiteralPath $KiloConfig) {
    Write-Host ""
    Write-Host "== Kilo CLI: $KiloConfig"
    $changed = $false
    try { $cfg = Read-JsonFile $KiloConfig }
    catch { Write-Host "  SKIP: config does not parse as JSON ($($_.Exception.Message))" -ForegroundColor Yellow; $cfg = $null }
    if ($cfg) {
        $provider = Ensure-Obj $cfg 'provider'
        $ollama = Ensure-Obj $provider 'ollama'
        if (-not (Has-Prop $ollama 'npm')) {
            Set-Prop $ollama 'npm' '@ai-sdk/openai-compatible'
            $changed = $true
            Write-Host "  provider.ollama npm set"
        }
        if (-not (Has-Prop $ollama 'options')) {
            Set-Prop $ollama 'options' ([pscustomobject]@{
                baseURL = "$OllamaUrl/v1"; apiKey = 'ollama'; timeout = 900000
            })
            $changed = $true
            Write-Host "  provider.ollama options created"
        }
        $models = Ensure-Obj $ollama 'models'
        foreach ($m in $ollamaModels) {
            if (Has-Prop $models $m.Id) { continue }
            $ctx = Get-CtxSize $m.Id $m.Size
            $entry = [pscustomobject]@{
                name  = Get-DisplayName $m.Id
                limit = [pscustomobject]@{ context = $ctx; output = (Get-OutputSize $m.Size) }
            }
            $models | Add-Member -NotePropertyName $m.Id -NotePropertyValue $entry
            $changed = $true
            Write-Host "  + model ollama/$($m.Id) (ctx $ctx)"
        }
        Ensure-KiloWiring $cfg 'Kilo CLI' ([ref]$changed)
        if ($changed) { $null = Save-JsonFile $KiloConfig $cfg 'Kilo config' }
        else { Write-Host "  already configured; nothing to do" }
    }
}

# --------------------------------------------------------------- Kilo Desktop
if (Test-Path -LiteralPath $KiloDesktopConfig) {
    Write-Host ""
    Write-Host "== Kilo Desktop runtime: $KiloDesktopConfig"
    $changed = $false
    try { $cfg = Read-JsonFile $KiloDesktopConfig }
    catch { Write-Host "  SKIP: config does not parse as JSON ($($_.Exception.Message))" -ForegroundColor Yellow; $cfg = $null }
    if ($cfg) {
        Ensure-KiloWiring $cfg 'Kilo Desktop' ([ref]$changed)
        if ($changed) { $null = Save-JsonFile $KiloDesktopConfig $cfg 'Kilo Desktop config' }
        else { Write-Host "  already configured; nothing to do" }
    }
}

# ------------------------------------------------------------------ OpenCode
if (Test-Path -LiteralPath $OpenCodeConfig) {
    Write-Host ""
    Write-Host "== OpenCode: $OpenCodeConfig"
    $changed = $false
    try { $cfg = Read-JsonFile $OpenCodeConfig }
    catch { Write-Host "  SKIP: config does not parse as JSON ($($_.Exception.Message))" -ForegroundColor Yellow; $cfg = $null }
    if ($cfg) {
        if (Has-Prop $cfg 'providers') { $providers = $cfg.providers }
        elseif (Has-Prop $cfg 'provider') { $providers = $cfg.provider }
        else { $providers = Ensure-Obj $cfg 'providers' }
        $ollama = Ensure-Obj $providers 'ollama'
        $models = Ensure-Obj $ollama 'models'
        foreach ($m in $ollamaModels) {
            if (Has-Prop $models $m.Id) { continue }
            $ctx = Get-CtxSize $m.Id $m.Size
            $entry = [pscustomobject]@{
                name         = Get-DisplayName $m.Id
                limit        = [pscustomobject]@{ context = $ctx; output = (Get-OutputSize $m.Size) }
                capabilities = [pscustomobject]@{ tools = $true }
            }
            $models | Add-Member -NotePropertyName $m.Id -NotePropertyValue $entry
            $changed = $true
            Write-Host "  + model ollama/$($m.Id) (ctx $ctx)"
        }
        $mcpRoot = Ensure-Obj $cfg 'mcp'
        $servers = Ensure-Obj $mcpRoot 'servers'
        foreach ($n in $legacyNames) {
            if (Has-Prop $servers $n) {
                $servers.PSObject.Properties.Remove($n)
                $changed = $true
                Write-Host "  OpenCode: removed legacy mcp.servers.$n"
            }
        }
        $entry = [pscustomobject]@{ type = 'local'; command = $CoreCommand; enabled = $true; codemode = $false; protocol = 'legacy' }
        $want = $entry | ConvertTo-Json -Depth 10 -Compress
        $have = if (Has-Prop $servers 'vidact-core') { $servers.'vidact-core' | ConvertTo-Json -Depth 10 -Compress } else { '' }
        if ($have -ne $want) {
            Set-Prop $servers 'vidact-core' $entry
            $changed = $true
            Write-Host "  OpenCode: wired latest vidact-core MCP (codemode=false, protocol=legacy)"
        }
        Ensure-AllowPermissions $cfg 'OpenCode' ([ref]$changed)
        if ($changed) { $null = Save-JsonFile $OpenCodeConfig $cfg 'OpenCode config' }
        else { Write-Host "  already configured; nothing to do" }
    }
}

# ------------------------------------------------------------------ Freebuff
if (Test-Path -LiteralPath $FreebuffMcp) {
    Write-Host ""
    Write-Host "== Freebuff MCP: $FreebuffMcp"
    $changed = $false
    try { $cfg = Read-JsonFile $FreebuffMcp }
    catch { Write-Host "  SKIP: does not parse as JSON ($($_.Exception.Message))" -ForegroundColor Yellow; $cfg = $null }
    if ($cfg) {
        $servers = Ensure-Obj $cfg 'mcpServers'
        foreach ($n in $legacyNames) {
            if (Has-Prop $servers $n) {
                $servers.PSObject.Properties.Remove($n)
                $changed = $true
                Write-Host "  Freebuff: removed legacy mcpServers.$n"
            }
        }
        $entry = [pscustomobject]@{
            command = 'powershell'
            args    = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $CoreScript, '-Serve')
        }
        $want = $entry | ConvertTo-Json -Depth 10 -Compress
        $have = if (Has-Prop $servers 'vidact-core') { $servers.'vidact-core' | ConvertTo-Json -Depth 10 -Compress } else { '' }
        if ($have -ne $want) {
            Set-Prop $servers 'vidact-core' $entry
            $changed = $true
            Write-Host "  Freebuff: wired latest vidact-core MCP"
        }
        if ($changed) { $null = Save-JsonFile $FreebuffMcp $cfg 'Freebuff MCP config' }
        else { Write-Host "  already configured; nothing to do" }
        Write-Host "  note: Freebuff model choice is managed/BYOK in its own settings; this script never touches BYOK."
    }
}

Write-Host ""
Write-Host "Done. Restart Kilo/OpenCode (or reload MCP) so running clients pick up changes." -ForegroundColor Green
