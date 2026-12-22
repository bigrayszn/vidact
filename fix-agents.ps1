<#
  fix-agents.ps1 - find where "the model only talks" breaks. Changes nothing unless you ask.
    .\fix-agents.ps1                         check Ollama, models and config files
    .\fix-agents.ps1 -Model ollama/qwen3:8b  also run a real OpenCode task, with your config and with a clean one
    .\fix-agents.ps1 -FixContext             set Ollama context to 16384 (then restart Ollama)
  A test passes only if the file is really on disk.
#>
param([string]$Model, [switch]$FixContext, [int]$Context = 16384)
$report = Join-Path $PWD 'agent-report.txt'
Set-Content $report "Report $(Get-Date -Format s)"
function Say([string]$m) { Write-Host $m; Add-Content $report $m }

if ($FixContext) {
  $old = [Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User')
  [Environment]::SetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', "$Context", 'User')
  Say "OLLAMA_CONTEXT_LENGTH: was '$old', now $Context. Quit Ollama from the tray and start it again."
  return
}

Say "`n== 1. Can each Ollama model make a tool call? (no app involved)"
$api = 'http://127.0.0.1:11434'
try {
  foreach ($m in (Invoke-RestMethod "$api/api/tags" -TimeoutSec 10).models) {
    $body = @{ model = $m.name; stream = $false; options = @{ num_ctx = 8192; temperature = 0 }
      messages = @(@{ role = 'user'; content = 'Create the file a.txt containing hello. Use the tool.' })
      tools = @(@{ type = 'function'; function = @{ name = 'write_file'; description = 'Write a file'
        parameters = @{ type = 'object'; required = @('path', 'content'); properties = @{ path = @{ type = 'string' }; content = @{ type = 'string' } } } } }) } | ConvertTo-Json -Depth 10
    try {
      $r = Invoke-RestMethod -Method Post "$api/api/chat" -ContentType 'application/json' -Body $body -TimeoutSec 300
      if ($r.message.tool_calls) { Say "PASS $($m.name)" } else { Say "FAIL $($m.name): replied with text only" }
    } catch { Say "FAIL $($m.name): $($_.ErrorDetails.Message) $($_.Exception.Message)" }
  }
} catch { Say "Ollama not reachable: $($_.Exception.Message)" }
Say "Context setting: '$([Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User'))' (empty = Ollama's default)"

Say "`n== 2. Config and instruction files"
$files = "$env:USERPROFILE\.config\opencode\opencode.json", "$env:USERPROFILE\.config\opencode\AGENTS.md",
  "$env:USERPROFILE\.config\kilo\kilo.jsonc", "$env:APPDATA\Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc",
  "$env:USERPROFILE\FREEBUFF\AGENTS.md", "$env:USERPROFILE\.agents\mcp.json"
foreach ($f in $files) {
  if (-not (Test-Path -LiteralPath $f)) { Say "missing  $f"; continue }
  $text = Get-Content -LiteralPath $f -Raw
  Say "found    $f ($($text.Length) chars)"
  if ($f -like '*.json') {
    try { $null = $text | ConvertFrom-Json } catch { Say '         WARNING: not valid JSON' }
  }
  if ($text -match '"permissions?"\s*:') { Say "         has a $($Matches[0].TrimEnd(':', ' ')) block: check it matches this app's version" }
  if ($text -match '"(default_)?agent"\s*:\s*"plan"') { Say '         WARNING: default agent is plan, which does not make changes' }
  if (Test-Path -LiteralPath "$f.bak-fullaccess") { Say '         changed by full-access.ps1 (backup is beside it)' }
}

if ($Model) {
  Say "`n== 3. Real OpenCode task with $Model"
  if (-not (Get-Command opencode -ErrorAction SilentlyContinue)) { Say 'opencode command not found' }
  else {
    Say "opencode version: $(opencode --version)"
    $oldXdg = $env:XDG_CONFIG_HOME
    foreach ($mode in 'your config', 'clean config') {
      $dir = Join-Path $env:TEMP "agenttest-$(Get-Random)"
      New-Item -ItemType Directory -Force -Path "$dir\work", "$dir\cfg\opencode" | Out-Null
      if ($mode -eq 'clean config') {
        $clean = @{ '$schema' = 'https://opencode.ai/config.json' }
        if ($Model -like 'ollama/*') {
          $id = $Model.Substring(7)
          $clean.provider = @{ ollama = @{ npm = '@ai-sdk/openai-compatible'; options = @{ baseURL = "$api/v1" }; models = @{ $id = @{ tool_call = $true } } } }
        }
        $clean | ConvertTo-Json -Depth 10 | Set-Content "$dir\cfg\opencode\opencode.json" -Encoding ASCII
        $env:XDG_CONFIG_HOME = "$dir\cfg"
      }
      Push-Location "$dir\work"
      $log = opencode run "Create a file named proof.txt in the current folder containing hello. Use your tools." --model $Model 2>&1 | Out-String
      Pop-Location
      $env:XDG_CONFIG_HOME = $oldXdg
      $ok = (Test-Path "$dir\work\proof.txt") -and ((Get-Content "$dir\work\proof.txt" -Raw) -match 'hello')
      if ($ok) { Say "PASS $mode" } else { Say "FAIL $mode"; Add-Content $report $log }
    }
  }
}

Say @"

== How to read this
Step 1 fails           -> that model or its template cannot call tools. Use another model.
Step 1 passes, clean fails  -> the app or provider connection (try -FixContext, update the app).
Clean passes, yours fails   -> your config or instructions are the cause.
Both pass              -> OpenCode works with this model; test Kilo and Freebuff by hand.
Saved to $report
"@
