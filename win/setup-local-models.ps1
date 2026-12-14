# setup-local-models.ps1 - give every local model full PC access, automatically.
#
# Discovers the models Ollama serves, then makes sure each one is configured
# in Kilo, OpenCode and Freebuff with:
#   * a model entry sized to the model (context that fits next to the weights)
#   * the Vidact MCP server (hands/eyes on the desktop) where the client needs it
#   * the filesystem MCP server rooted at C:/ and D:/ (whole-PC file access)
#   * allow permissions for those tools
#
# Run it after `ollama pull <anything>`: new models are added, existing ones
# are left untouched, and every changed file is backed up first
# (<file>.bak-yyyyMMdd-HHmmss). GGUF ctx/GPU tuning for Kilo's own local
# model server is kilo-tune.ps1's job; this script covers Ollama models and
# client wiring.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\setup-local-models.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\setup-local-models.ps1 -DryRun

param(
    [string]$OllamaUrl = 'http://127.0.0.1:11434',
    [string]$KiloConfig = (Join-Path $env:USERPROFILE '.config\kilo\kilo.jsonc'),
    [string]$OpenCodeConfig = (Join-Path $env:USERPROFILE '.config\opencode\opencode.json'),
    [string]$FreebuffMcp = (Join-Path $env:USERPROFILE '.agents\mcp.json'),
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$FsCommand = @('cmd', '/c', 'npx', '-y', '@modelcontextprotocol/server-filesystem@2.4.3', 'C:/', 'D:/')

# ------------------------------------------------------------------- helpers
function Read-JsonFile([string]$Path) {
    $raw = [IO.File]::ReadAllText($Path).TrimStart([char]0xFEFF)
    return ($raw | ConvertFrom-Json)
}

function Save-JsonFile([string]$Path, $Obj, [string]$Label) {
    $json = $Obj | ConvertTo-Json -Depth 20
    if ($DryRun) {
        Write-Host "  [dry-run] would write $Label -> $Path"
        return $true
    }
    $bak = "$Path.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Copy-Item -LiteralPath $Path -Destination $bak -Force
    [IO.File]::WriteAllText($Path, $json + "`n", $Utf8NoBom)
    try {
        $null = Read-JsonFile $Path
    } catch {
        Write-Host "  ERROR: $Label no longer parses after write; restoring $bak" -ForegroundColor Red
        Copy-Item -LiteralPath $bak -Destination $Path -Force
        return $false
    }
    Write-Host "  wrote $Label (backup: $bak)"
    return $true
}

function Has-Prop($Obj, [string]$Name) {
    return ($null -ne $Obj -and ($Obj.PSObject.Properties.Name -contains $Name))
}

function Ensure-Obj($Parent, [string]$Name) {
    if (Has-Prop $Parent $Name) { return $Parent.$Name }
    $o = [pscustomobject]@{}
    $Parent | Add-Member -NotePropertyName $Name -NotePropertyValue $o
    return $o
}

function Set-Prop($Obj, [string]$Name, $Value) {
    if (Has-Prop $Obj $Name) { $Obj.$Name = $Value }
    else { $Obj | Add-Member -NotePropertyName $Name -NotePropertyValue $Value }
}

function Get-CtxSize([string]$ModelName, [long]$SizeBytes) {
    if ($ModelName -match '32k') { return 32768 }
    if ($SizeBytes -gt 0 -and $SizeBytes -lt 3GB) { return 32768 }
    return 24576
}

function Get-DisplayName([string]$ModelId) {
    $base = ($ModelId -split ':')[0] -replace '[-_]', ' '
    $base = $base.Trim()
    if (-not $base) { $base = $ModelId }
    return "$base (local)"
}

function Ensure-FsPermission($Permission, [string]$Label, [ref]$Changed) {
    if (-not (Has-Prop $Permission 'filesystem_*')) {
        Set-Prop $Permission 'filesystem_*' 'allow'
        $Changed.Value = $true
        Write-Host "  $Label permission: +filesystem_*"
    }
}

# ---------------------------------------------------------------- discovery
Write-Host "== Ollama models at $OllamaUrl"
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
$ollamaModels | ForEach-Object { Write-Host "  $($_.Id)  ctx=$(Get-CtxSize $_.Id $_.Size)" }

$vidactRoot = Split-Path -Parent $PSScriptRoot
$vidactMcpJs = (Join-Path $vidactRoot 'mcp\hands-mcp.js') -replace '\\', '/'
$vidactWinPs1 = (Join-Path $vidactRoot 'win\win.ps1') -replace '\\', '/'

# ---------------------------------------------------------------------- Kilo
if (Test-Path -LiteralPath $KiloConfig) {
    Write-Host ""
    Write-Host "== Kilo: $KiloConfig"
    $changed = $false
    try { $cfg = Read-JsonFile $KiloConfig }
    catch { Write-Host "  SKIP: config does not parse as JSON ($($_.Exception.Message))" -ForegroundColor Yellow; $cfg = $null }
    if ($cfg) {
        $provider = Ensure-Obj $cfg 'provider'
        $ollama = Ensure-Obj $provider 'ollama'
        if (-not (Has-Prop $ollama 'npm')) {
            Set-Prop $ollama 'npm' '@ai-sdk/openai-compatible'
            Set-Prop $ollama 'options' ([pscustomobject]@{
                baseURL = "$OllamaUrl/v1"; apiKey = 'ollama'; timeout = 900000
            })
            $changed = $true
            Write-Host "  provider.ollama created"
        }
        $models = Ensure-Obj $ollama 'models'
        foreach ($m in $ollamaModels) {
            if (Has-Prop $models $m.Id) { continue }
            $ctx = Get-CtxSize $m.Id $m.Size
            $entry = [pscustomobject]@{
                name  = Get-DisplayName $m.Id
                limit = [pscustomobject]@{ context = $ctx; output = 8192 }
            }
            $models | Add-Member -NotePropertyName $m.Id -NotePropertyValue $entry
            $changed = $true
            Write-Host "  + model ollama/$($m.Id) (ctx $ctx)"
        }
        $mcp = Ensure-Obj $cfg 'mcp'
        if (-not (Has-Prop $mcp 'filesystem')) {
            $mcp | Add-Member -NotePropertyName 'filesystem' -NotePropertyValue ([pscustomobject]@{
                type = 'local'; command = $FsCommand; enabled = $true
            })
            $changed = $true
            Write-Host "  + mcp.filesystem (C:/ D:/)"
        }
        if (-not (Has-Prop $mcp 'vidact')) {
            $mcp | Add-Member -NotePropertyName 'vidact' -NotePropertyValue ([pscustomobject]@{
                type = 'local'
                command = @('node', $vidactMcpJs)
                environment = [pscustomobject]@{ VIDACT_PS1 = $vidactWinPs1 }
                enabled = $true
            })
            $changed = $true
            Write-Host "  + mcp.vidact"
        }
        $perm = Ensure-Obj $cfg 'permission'
        Ensure-FsPermission $perm 'Kilo' ([ref]$changed)
        if (-not (Has-Prop $perm 'vidact_*')) { Set-Prop $perm 'vidact_*' 'allow'; $changed = $true }
        if ((-not (Has-Prop $perm 'external_directory')) -or $perm.external_directory -ne 'allow') {
            Set-Prop $perm 'external_directory' 'allow'; $changed = $true
            Write-Host "  Kilo permission: +external_directory"
        }
        if ($changed) { $null = Save-JsonFile $KiloConfig $cfg 'Kilo config' }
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
        $providers = Ensure-Obj $cfg 'providers'
        $ollama = Ensure-Obj $providers 'ollama'
        $models = Ensure-Obj $ollama 'models'
        foreach ($m in $ollamaModels) {
            if (Has-Prop $models $m.Id) { continue }
            $ctx = Get-CtxSize $m.Id $m.Size
            $entry = [pscustomobject]@{
                name  = Get-DisplayName $m.Id
                limit = [pscustomobject]@{ context = $ctx; output = 8192 }
            }
            $models | Add-Member -NotePropertyName $m.Id -NotePropertyValue $entry
            $changed = $true
            Write-Host "  + model ollama/$($m.Id) (ctx $ctx)"
        }
        $mcpRoot = Ensure-Obj $cfg 'mcp'
        $servers = Ensure-Obj $mcpRoot 'servers'
        if (-not (Has-Prop $servers 'filesystem')) {
            $servers | Add-Member -NotePropertyName 'filesystem' -NotePropertyValue ([pscustomobject]@{
                type = 'local'; command = $FsCommand; codemode = $false; protocol = 'legacy'
            })
            $changed = $true
            Write-Host "  + mcp.servers.filesystem (C:/ D:/)"
        }
        if (-not (Has-Prop $servers 'hands')) {
            $servers | Add-Member -NotePropertyName 'hands' -NotePropertyValue ([pscustomobject]@{
                type = 'local'
                command = @('node', $vidactMcpJs)
                codemode = $false; protocol = 'legacy'
                environment = [pscustomobject]@{ VIDACT_PS1 = $vidactWinPs1 }
            })
            $changed = $true
            Write-Host "  + mcp.servers.hands"
        }
        $perm = Ensure-Obj $cfg 'permission'
        Ensure-FsPermission $perm 'OpenCode' ([ref]$changed)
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
        if (-not (Has-Prop $servers 'filesystem')) {
            $servers | Add-Member -NotePropertyName 'filesystem' -NotePropertyValue ([pscustomobject]@{
                command = 'cmd'; args = $FsCommand[1..($FsCommand.Count - 1)]
            })
            $changed = $true
            Write-Host "  + mcpServers.filesystem (C:/ D:/)"
        }
        if (-not (Has-Prop $servers 'vidact')) {
            $servers | Add-Member -NotePropertyName 'vidact' -NotePropertyValue ([pscustomobject]@{
                command = 'cmd'
                args = @('/c', 'node', $vidactMcpJs)
                env = [pscustomobject]@{ VIDACT_PS1 = $vidactWinPs1 }
            })
            $changed = $true
            Write-Host "  + mcpServers.vidact"
        }
        if ($changed) { $null = Save-JsonFile $FreebuffMcp $cfg 'Freebuff MCP config' }
        else { Write-Host "  already configured; nothing to do" }
        Write-Host "  note: Freebuff model choice is managed/BYOK in its own settings; this script never touches BYOK."
    }
}

Write-Host ""
Write-Host "Done. Restart Kilo/OpenCode (or reload MCP) so running clients pick up changes." -ForegroundColor Green
