# install.ps1 - copy the Vidact toolkit to a fixed folder.
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Target "D:\tools\vidact"
#
# Default target: %USERPROFILE%\.agents\win   (the path used in most examples)

param(
    [string]$Target = (Join-Path $env:USERPROFILE '.agents\win')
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
if (Test-Path (Join-Path $src 'tests')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $Target 'tests') | Out-Null
    Copy-Item (Join-Path $src 'tests\*') (Join-Path $Target 'tests') -Force
}
# A stale DLL from another folder is harmless, but do not copy one in.
Remove-Item (Join-Path $Target 'WindowCtl.dll') -Force -ErrorAction SilentlyContinue

$ps1 = Join-Path $Target 'win.ps1'
$mcp = Join-Path $here 'mcp\hands-mcp.js'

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
    Write-Host "4) MCP server for Code Mode / cloud models:"
    Write-Host "   node `"$mcp`""
    Write-Host ""
    Write-Host "   Register it in ~/.config/opencode/opencode.json:"
    Write-Host '   { "mcp": { "servers": { "hands": { "type": "local",'
    Write-Host "       `"command`": [`"node`", `"$($mcp.Replace('\','\\'))`"], `"enabled`": true } } } }"
}
Write-Host ""
Write-Host "Done."
