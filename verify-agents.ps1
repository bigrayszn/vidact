$ErrorActionPreference = "Stop"
$TestDir = "C:\VidactTest"
$TestFile = "$TestDir\verify-agents-$((Get-Date).ToString('yyyyMMdd-HHmmss')).txt"
$script:Passed = 0
$script:Failed = 0

function Check($name, $condition, $detail) {
    if ($condition) {
        Write-Host "PASS: $name" -ForegroundColor Green
        $script:Passed++
    } else {
        Write-Host "FAIL: $name" -ForegroundColor Red
        if ($detail) { Write-Host "  $detail" -ForegroundColor Red }
        $script:Failed++
    }
}

if (-not (Test-Path -LiteralPath $TestDir)) { New-Item -ItemType Directory -Path $TestDir -Force | Out-Null }

Write-Host "=== Verify Agents: Tool Calling & Config ===" -ForegroundColor Cyan
Write-Host ""

# 1. OpenCode: config + actual tool call
Write-Host "--- OpenCode ---" -ForegroundColor Yellow
$ocConfig = "C:\Users\offic\.config\opencode\opencode.json"
if (Test-Path -LiteralPath $ocConfig) {
    $ocContent = Get-Content -LiteralPath $ocConfig -Raw | ConvertFrom-Json
    $ollamaModels = $ocContent.providers.ollama.models
    $allCaps = $true
    $allCapsDetail = @()
    foreach ($m in $ollamaModels.PSObject.Properties) {
        $caps = $m.Value.capabilities
        $hasTools = ($null -ne $caps) -and ($caps.tools -eq $true)
        if (-not $hasTools) { $allCaps = $false }
        $allCapsDetail += "$($m.Name): tools=$hasTools"
    }
    Check "OpenCode all models have capabilities.tools=true" $allCaps ($allCapsDetail -join "; ")
    $hasAllow = ($ocContent.permissions | Where-Object { $_.action -eq "*" -and $_.effect -eq "allow" } | Measure-Object).Count -gt 0
    Check "OpenCode permissions allow-all" $hasAllow "No allow-all permission found"
} else {
    Check "OpenCode config exists" $false "Path: $ocConfig"
}

$ocCli = "C:\Users\offic\AppData\Local\Programs\ai.opencode.desktop\opencode-cli.exe"
if (-not (Test-Path -LiteralPath $ocCli)) {
    $ocCli = (Get-ChildItem -LiteralPath "C:\Users\offic\AppData\Local\Programs\.ai.opencode.desktop.ready-*\opencode-cli.exe" -ErrorAction SilentlyContinue | Select-Object -First 1).FullName
}
Remove-Item -LiteralPath $TestFile -ErrorAction SilentlyContinue
if (Test-Path -LiteralPath $ocCli) {
    try {
        & $ocCli run "Create the file '$TestFile' containing exactly 'opencode-ok'. You must use a tool to write the file." --auto -m ollama/huihui_ai/qwen3-abliterated:8b
    } catch { }
    $ocCreated = Test-Path -LiteralPath $TestFile
    Check "OpenCode wrote file via tool call" $ocCreated "File: $TestFile"
    if ($ocCreated) {
        $content = Get-Content -LiteralPath $TestFile -TotalCount 1
        Check "OpenCode file content correct" ($content -eq "opencode-ok") "Got: '$content'"
    }
} else {
    Check "OpenCode wrote file via tool call" $false "opencode-cli.exe not found"
}

# 2. Kilo: config verification
Write-Host ""
Write-Host "--- Kilo Desktop ---" -ForegroundColor Yellow
$kiloConfig = "C:\Users\offic\AppData\Roaming\Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc"
if (Test-Path -LiteralPath $kiloConfig) {
    $kiloRaw = Get-Content -LiteralPath $kiloConfig -Raw
    $kiloJson = $kiloRaw | ConvertFrom-Json
    $baseUrl = $kiloJson.provider."kilo-desktop-model-server".options.baseURL
    $isOllama = $baseUrl -like "*11434*"
    Check "Kilo baseURL points to Ollama (11434)" $isOllama "Got: $baseUrl"
    $notLlama = $baseUrl -notlike "*54331*"
    Check "Kilo baseURL not bundled llama.cpp (54331)" $notLlama "Got: $baseUrl"
    $models = $kiloJson.provider."kilo-desktop-model-server".models
    $allCaps = $true
    $allCapsDetail = @()
    foreach ($m in $models.PSObject.Properties) {
        $caps = $m.Value.capabilities
        $hasTools = ($null -ne $caps) -and ($caps.tools -eq $true)
        if (-not $hasTools) { $allCaps = $false }
        $allCapsDetail += "$($m.Name): tools=$hasTools"
    }
    Check "Kilo all models have capabilities.tools=true" $allCaps ($allCapsDetail -join "; ")
    $hasAllow = ($kiloJson.permissions | Where-Object { $_.action -eq "*" -and $_.effect -eq "allow" } | Measure-Object).Count -gt 0
    Check "Kilo permissions allow-all" $hasAllow "No allow-all permission found"
} else {
    Check "Kilo config exists" $false "Path: $kiloConfig"
}

# 3. Freebuff: config verification
Write-Host ""
Write-Host "--- Freebuff ---" -ForegroundColor Yellow
$fbAgents = "C:\Users\offic\FREEBUFF\AGENTS.md"
if (Test-Path -LiteralPath $fbAgents) {
    $fbContent = Get-Content -LiteralPath $fbAgents -Raw
    $hasVidact = $fbContent -match "vidact"
    Check "Freebuff AGENTS.md references vidact" $hasVidact "No vidact reference found"
    $hasVidactBlock = $fbContent -match "vidact-rules|vidact\.ps1|brain\.ps1"
    Check "Freebuff AGENTS.md has vidact block" $hasVidactBlock "No vidact block found"
} else {
    Check "Freebuff AGENTS.md exists" $false "Path: $fbAgents"
}

# 4. Vidact MCP
Write-Host ""
Write-Host "--- Vidact MCP ---" -ForegroundColor Yellow
$mcpConfig = "C:\Users\offic\.agents\mcp.json"
if (Test-Path -LiteralPath $mcpConfig) {
    $mcpContent = Get-Content -LiteralPath $mcpConfig -Raw | ConvertFrom-Json
    $hasVidact = ($null -ne $mcpContent.mcpServers) -and ($null -ne $mcpContent.mcpServers.vidact)
    Check "MCP config has vidact server" $hasVidact "Path: $mcpConfig"
    $mcpServer = "C:\Users\offic\vidact\mcp\hands-mcp.js"
    Check "Vidact MCP server exists" (Test-Path -LiteralPath $mcpServer) "Path: $mcpServer"
    Check "Vidact front door exists" (Test-Path -LiteralPath "C:\Users\offic\vidact\win\vidact.ps1") "Path: C:\Users\offic\vidact\win\vidact.ps1"
    Check "Vidact brain exists" (Test-Path -LiteralPath "C:\Users\offic\vidact\win\brain.ps1") "Path: C:\Users\offic\vidact\win\brain.ps1"
} else {
    Check "MCP config exists" $false "Path: $mcpConfig"
}

# 5. Ollama tool calling (underlying model support)
Write-Host ""
Write-Host "--- Ollama (model server) ---" -ForegroundColor Yellow
try {
    $ollamaTags = Invoke-RestMethod -Method Get -Uri "http://127.0.0.1:11434/api/tags" -TimeoutSec 10
    Check "Ollama is reachable" $true
    $ollamaModels = $ollamaTags.models | ForEach-Object { $_.name }
    Check "Ollama has at least one model" ($ollamaModels.Count -gt 0) "No models found"
} catch {
    Check "Ollama is reachable" $false "Exception: $_"
}

# Summary
Write-Host ""
Write-Host "=== Summary: $script:Passed passed, $script:Failed failed ===" -ForegroundColor Cyan
if ($script:Failed -eq 0) {
    Write-Host "All checks PASSED." -ForegroundColor Green
    exit 0
} else {
    Write-Host "Some checks FAILED." -ForegroundColor Red
    exit 1
}
