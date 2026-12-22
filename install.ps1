# install.ps1 - copy the Vidact toolkit to a fixed folder.
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Target "D:\tools\vidact"
#
# Default target: %USERPROFILE%\.agents\win   (the path used in most examples)

param(
    [string]$Target = (Join-Path $env:USERPROFILE '.agents\win'),
    [switch]$Register
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$src = Join-Path $here 'win'

if (-not (Test-Path (Join-Path $src 'win.ps1'))) {
    throw "Cannot find win\win.ps1 next to this installer. Run it from the repository root."
}

New-Item -ItemType Directory -Force -Path $Target | Out-Null
Copy-Item (Join-Path $src 'win.ps1') $Target -Force
Copy-Item (Join-Path $src 'WindowCtl.cs') $Target -Force
Copy-Item (Join-Path $src 'selftest.ps1') $Target -Force
Copy-Item (Join-Path $src 'elevated-run.ps1') $Target -Force
Copy-Item (Join-Path $src 'elevate-setup.ps1') $Target -Force
Copy-Item (Join-Path $src 'agent.ps1') $Target -Force
Copy-Item (Join-Path $src 'brain.ps1') $Target -Force
Copy-Item (Join-Path $src 'vidact.ps1') $Target -Force
Copy-Item (Join-Path $src 'jobs.ps1') $Target -Force
Copy-Item (Join-Path $src 'kilo-tune.ps1') $Target -Force
Copy-Item (Join-Path $src 'setup-local-models.ps1') $Target -Force
Copy-Item (Join-Path $src 'full-access.ps1') $Target -Force
if (Test-Path (Join-Path $src 'tests')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $Target 'tests') | Out-Null
    Copy-Item (Join-Path $src 'tests\*') (Join-Path $Target 'tests') -Force
}
# A stale DLL from another folder is harmless, but do not copy one in.
Remove-Item (Join-Path $Target 'WindowCtl.dll') -Force -ErrorAction SilentlyContinue

$ps1 = Join-Path $Target 'win.ps1'
$mcp = Join-Path $here 'mcp\hands-mcp.js'

# The MCP server expects the toolkit at ..\win relative to itself, so it is
# installed beside the toolkit folder, not inside it.
$mcpTarget = Join-Path (Split-Path -Parent $Target) 'mcp'
if (Test-Path $mcp) {
    New-Item -ItemType Directory -Force -Path $mcpTarget | Out-Null
    Copy-Item $mcp $mcpTarget -Force
    Copy-Item (Join-Path $here 'mcp\README.md') $mcpTarget -Force -ErrorAction SilentlyContinue
    $mcp = Join-Path $mcpTarget 'hands-mcp.js'
}
# The default rules both OpenCode and Kilo load, so local models reach for Vidact
# on their own instead of guessing at pixels.
$rules = Join-Path $here 'docs\vidact-rules.md'
$rulesTarget = Join-Path (Split-Path -Parent $Target) 'VIDACT.md'
if (Test-Path $rules) { Copy-Item $rules $rulesTarget -Force }

# ---------------------------------------------------------------- registration
# Local models should reach for Vidact by default, in every client that can run
# an MCP server. -Register writes the entry into OpenCode and Kilo Desktop and
# leaves a .bak-vidact next to each file. It is idempotent: run it again and
# nothing is duplicated.
function Set-Entry {
    param([string]$File, [string]$AnchorPattern, [string]$Name, [string]$Entry)

    if (-not (Test-Path $File)) { Write-Host "   skip (not found): $File"; return }
    $raw = Get-Content -LiteralPath $File -Raw
    if ($raw -match ('"' + [regex]::Escape($Name) + '"\s*:')) {
        Write-Host "   already registered in $File"
        return
    }
    $m = [regex]::Match($raw, $AnchorPattern)
    if (-not $m.Success) { Write-Host "   could not find the anchor in $File - edit it by hand"; return }
    $at = $m.Index + $m.Length
    $new = $raw.Insert($at, "`r`n    " + $Entry)
    Copy-Item -LiteralPath $File -LiteralPath "$File.bak-vidact" -Force
    Set-Content -LiteralPath $File -Value $new -Encoding UTF8
    # A config that no longer parses would break the client, so put it back.
    try {
        $null = $new | ConvertFrom-Json
        Write-Host "   registered in $File"
    }
    catch {
        Copy-Item -LiteralPath "$File.bak-vidact" -LiteralPath $File -Force
        Write-Host "   REVERTED $File (would not parse): $($_.Exception.Message)"
    }
}

if ($Register) {
    $node = 'node'
    $cmd = $mcp.Replace('\', '\\')
    $entry = '"vidact": { "type": "local", "command": ["' + $node + '", "' + $cmd + '"], "enabled": true },'
    Write-Host ""
    Write-Host "Registering the Vidact MCP server:"
    Set-Entry (Join-Path $env:USERPROFILE '.config\opencode\opencode.json') '("mcp"\s*:\s*\{\s*"servers"\s*:\s*\{)' 'vidact' $entry
    Set-Entry (Join-Path $env:APPDATA 'Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc') '("mcp"\s*:\s*\{)' 'vidact' $entry
    # Point both clients at the shared rules so a local model knows to use it.
    if (Test-Path $rulesTarget) {
        $rulesEntry = '"instructions": ["' + $rulesTarget.Replace('\', '\\') + '"],'
        Set-Entry (Join-Path $env:USERPROFILE '.config\opencode\opencode.json') '^\s*\{' 'instructions' $rulesEntry
        Set-Entry (Join-Path $env:APPDATA 'Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc') '^\s*\{' 'instructions' $rulesEntry
    }
}

Write-Host ""
Write-Host "Vidact installed to: $Target"
Write-Host ""
Write-Host "1) Verify the toolkit:"
Write-Host "   powershell -NoProfile -ExecutionPolicy Bypass -File `"$ps1`" list"
Write-Host ""
Write-Host "2) Run the self-test:"
Write-Host "   powershell -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Target 'selftest.ps1')`""
Write-Host ""
Write-Host "3) Try it:"
Write-Host "   powershell -NoProfile -ExecutionPolicy Bypass -File `"$ps1`" run notepad"
Write-Host "   powershell -NoProfile -ExecutionPolicy Bypass -File `"$ps1`" lookwin Notepad"
Write-Host ""
if (Test-Path $mcp) {
    Write-Host "4) MCP server for local and cloud models:"
    Write-Host "   node `"$mcp`""
    Write-Host ""
    Write-Host "   Register it in ~/.config/opencode/opencode.json:"
    Write-Host '   { "mcp": { "servers": { "vidact": { "type": "local",'
    Write-Host "       `"command`": [`"node`", `"$($mcp.Replace('\','\\'))`"], `"enabled`": true } } } }"
    Write-Host ""
    Write-Host "   or in Kilo Desktop's kilo.jsonc:"
    Write-Host '   { "mcp": { "vidact": { "type": "local",'
    Write-Host "       `"command`": [`"node`", `"$($mcp.Replace('\','\\'))`"], `"enabled`": true } } }"
    Write-Host ""
    Write-Host "   `".\install.ps1 -Register`" does both for you."
}
Write-Host ""
Write-Host "5) Agents, subagents, background jobs:"
Write-Host "   powershell -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Target 'agent.ps1')`" run `"open notepad and type hello`" --bg"
Write-Host ""
Write-Host "6) Give every local model the whole PC (permissions, instructions, Freebuff skill):"
Write-Host "   powershell -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Target 'full-access.ps1')`""
Write-Host ""
Write-Host "7) Wire every Ollama model into Kilo, OpenCode and Freebuff:"
Write-Host "   powershell -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Target 'setup-local-models.ps1')`" -DryRun"
Write-Host ""
Write-Host "8) Check Kilo's local model server and measure it:"
Write-Host "   powershell -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $Target 'kilo-tune.ps1')`" -Verify"
Write-Host ""
Write-Host "Done."
