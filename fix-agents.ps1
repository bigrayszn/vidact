<#
  fix-agents.ps1 - find where "the model only talks" breaks. Changes nothing unless you ask.
    .\fix-agents.ps1                         check Ollama, models and config files
    .\fix-agents.ps1 -Model ollama/qwen3:8b  also run a real OpenCode task, with your config and with a clean one
    .\fix-agents.ps1 -FixContext             set Ollama context to 40960 (then restart Ollama)
  A test passes only if the file with exact content hello is really on disk.
#>
param(
    [string]$Model = '',
    [switch]$FixContext,
    [int]$Context = 40960,
    [string]$Report = (Join-Path $PWD 'agent-report.txt'),
    [string]$LogDir = (Join-Path $PWD 'agent-debug'),
    [string]$OpenCodeCli = '',
    [string]$KiloExe = ''
)
$ErrorActionPreference = 'Continue'
$report = $Report
Set-Content $report "Report $(Get-Date -Format s)"
function Say([string]$m) { Write-Host $m; Add-Content $report $m }
function Fail([string]$m) { Say "FAIL: $m" }
function Ok([string]$m) { Say "PASS: $m" }
function Warn([string]$m) { Say "WARN: $m" }

function Read-JsonLoose([string]$path) {
    $raw = [IO.File]::ReadAllText($path).TrimStart([char]0xFEFF)
    try { return ($raw | ConvertFrom-Json) } catch { }
    $sb = New-Object System.Text.StringBuilder
    $inStr = $false; $esc = $false; $i = 0
    while ($i -lt $raw.Length) {
        $c = $raw[$i]; $n = [char]0; if ($i + 1 -lt $raw.Length) { $n = $raw[$i + 1] }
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
function Has-Prop($o, [string]$n) { return ($null -ne $o -and ($o.PSObject.Properties.Name -contains $n)) }
function Resolve-OpenCode {
    if ($OpenCodeCli -and (Test-Path -LiteralPath $OpenCodeCli)) { return $OpenCodeCli }
    $p = Join-Path $env:LOCALAPPDATA 'Programs\ai.opencode.desktop\opencode-cli.exe'
    if (Test-Path -LiteralPath $p) { return $p }
    $ready = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Programs\.ai.opencode.desktop.ready-*\opencode-cli.exe') -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($ready) { return $ready.FullName }
    $cmd = Get-Command opencode -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}
function Resolve-Kilo {
    if ($KiloExe -and (Test-Path -LiteralPath $KiloExe)) { return $KiloExe }
    $c = @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'KiloDesktop\app-*\resources\kilo\windows-x64-baseline\bin\kilo.exe') -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($c.Count -gt 0) { return $c[0].FullName }
    $cmd = Get-Command kilo -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return ''
}
function Run-Cli([string]$exe, [string[]]$cliArgs, [string]$workDir, [string]$logPath, [int]$timeoutMs = 300000) {
    $out = "$logPath.stdout"
    $err = "$logPath.stderr"
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process -FilePath $exe -ArgumentList $cliArgs -WorkingDirectory $workDir -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    $done = $p.WaitForExit($timeoutMs)
    if (-not $done) { try { $p.Kill() } catch { }; $code = 'timeout' } else { $code = $p.ExitCode }
    $sw.Stop()
    $o = if (Test-Path $out) { [IO.File]::ReadAllText($out) } else { '' }
    $e = if (Test-Path $err) { [IO.File]::ReadAllText($err) } else { '' }
    [IO.File]::WriteAllText($logPath, $o + "`n--- STDERR ---`n" + $e, (New-Object System.Text.UTF8Encoding($false)))
    Remove-Item -LiteralPath $out, $err -ErrorAction SilentlyContinue
    return [pscustomobject]@{ Code = $code; Seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1); Log = $logPath }
}

if ($FixContext) {
    if ($Context -lt 16384) { throw 'Context must be at least 16384' }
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
            if ($r.message.tool_calls) { Ok "$($m.name) made a structured tool call" } else { Fail "$($m.name) replied with text only (no structured tool call)" }
        } catch { Fail "$($m.name): $($_.ErrorDetails.Message) $($_.Exception.Message)" }
    }
} catch { Fail "Ollama not reachable: $($_.Exception.Message)" }
$userCtx = [Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User')
Say "Context setting: OLLAMA_CONTEXT_LENGTH(User)='$userCtx'"
if (-not $userCtx -or [int]$userCtx -lt 32768) { Warn "Ollama context is small or unset; run .\fix-agents.ps1 -FixContext and restart Ollama" }
try {
    $ollamaExe = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe'
    if (Test-Path -LiteralPath $ollamaExe) {
        Say "ollama ps:"
        (& $ollamaExe ps 2>&1 | Out-String).Trim().Split("`n") | ForEach-Object { Say ("  " + $_.TrimEnd()) }
    }
} catch { }

Say "`n== 2. Config and instruction files"
$checks = @(
    @{ Path = "$env:USERPROFILE\.config\opencode\opencode.json"; Kind = 'opencode' },
    @{ Path = "$env:USERPROFILE\.config\opencode\AGENTS.md"; Kind = 'text' },
    @{ Path = "$env:USERPROFILE\.config\kilo\kilo.jsonc"; Kind = 'kilo' },
    @{ Path = "$env:APPDATA\Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc"; Kind = 'kilo' },
    @{ Path = "$env:USERPROFILE\FREEBUFF\AGENTS.md"; Kind = 'text' },
    @{ Path = "$env:USERPROFILE\.agents\mcp.json"; Kind = 'mcpjson' }
)
foreach ($entry in $checks) {
    $f = $entry.Path
    if (-not (Test-Path -LiteralPath $f)) { Say "missing  $f"; continue }
    $text = [IO.File]::ReadAllText($f)
    Say "found    $f ($($text.Length) chars)"
    if ($entry.Kind -eq 'text') {
        if ($text -match 'vidact-rules|vidact-core|vidact\.ps1') { Say '         references Vidact' } else { Warn "no Vidact reference in $f" }
        continue
    }
    try { $cfg = Read-JsonLoose $f } catch { Fail "$f is not valid JSON: $($_.Exception.Message)"; continue }
    if ($text -match '"permissions"\s*:\s*\[') {
        Warn "$f has a permission key mismatch: V2 'permissions' array (Kilo/OpenCode V1 reject it as 'Configuration is invalid'). Run vidact-core.ps1 -Connect or full-access.ps1 to migrate to the V1 'permission' map."
    }
    if (Has-Prop $cfg 'permission') {
        $perm = $cfg.permission
        $hasCore = $false
        if ($perm -is [string] -and $perm -eq 'allow') { $hasCore = $true }
        elseif ($perm -is [pscustomobject] -and (Has-Prop $perm 'vidact-core_*')) { $hasCore = [string]$perm.'vidact-core_*' -eq 'allow' }
        if (-not $hasCore) { Warn "$f permission map does not explicitly allow vidact-core_*" }
        else { Say '         permission map allows vidact-core_*' }
    } elseif ($entry.Kind -ne 'mcpjson') { Warn "$f has no valid V1 permission map" }
    if ($text -match '"(default_)?agent"\s*:\s*"plan"') { Warn "$f default agent is plan, which does not make changes" }

    if ($entry.Kind -eq 'opencode') {
        if (Has-Prop $cfg 'providers') { $provRoot = $cfg.providers } else { $provRoot = $cfg.provider }
        if ($provRoot) {
            $om = $provRoot.ollama
            if ($om) {
                $mc = @($om.models.PSObject.Properties).Count
                Say "         OpenCode ollama provider: $mc model(s)"
            } else { Warn "$f has no ollama provider entry" }
        } else { Warn "$f has no providers/provider block" }
        $servers = $null
        if ((Has-Prop $cfg 'mcp') -and (Has-Prop $cfg.mcp 'servers')) { $servers = $cfg.mcp.servers }
        elseif (Has-Prop $cfg 'mcp') { $servers = $cfg.mcp }
        if (-not $servers) { Fail "$f has no MCP server map; vidact-core is missing (OpenCode cannot reach Vidact tools)" }
        else {
            foreach ($legacy in 'vidact', 'hands', 'filesystem') {
                if (Has-Prop $servers $legacy) { Warn "$f has legacy MCP '$legacy' (tool bloat and duplicate hands); remove it and keep only vidact-core" }
            }
            if (-not (Has-Prop $servers 'vidact-core')) { Fail "$f is missing vidact-core MCP (agents only see built-in tools / plain text)" }
            else {
                $vc = $servers.'vidact-core'
                $cmdText = ($vc.command -join ' ')
                if ($cmdText -notmatch 'vidact-core\.ps1' -or $cmdText -notmatch '-Serve') { Fail "$f vidact-core command is stale (must run win\vidact-core.ps1 -Serve): $cmdText" }
                else { Say '         vidact-core MCP command points at vidact-core.ps1 -Serve' }
                if ((Has-Prop $vc 'codemode') -and $vc.codemode -eq $false) { Say '         codemode=false' }
                else { Fail "$f vidact-core needs `"codemode`": false for OpenCode v2 (otherwise MCP tools are hidden behind the built-in execute tool)" }
                if ((Has-Prop $vc 'protocol') -and [string]$vc.protocol -eq 'legacy') { Say '         protocol=legacy' }
                else { Fail "$f vidact-core needs `"protocol`": `"legacy`" for OpenCode v2" }
            }
            $names = @($servers.PSObject.Properties.Name)
            $toolEst = 13
            foreach ($n in $names) {
                if ($n -eq 'vidact-core') { continue }
                if ($n -eq 'browse') { $toolEst += 20 }
                elseif ($n -eq 'hermes') { $toolEst += 10 }
                else { $toolEst += 10 }
            }
            Say "         MCP servers: $($names -join ', ') (approx $toolEst tools including built-ins)"
            if ($names.Count -gt 3 -or $toolEst -gt 60) { Warn "tool bloat: $($names.Count) MCP servers / ~$toolEst tools. Local models can truncate or imitate tools as text when given this many definitions." }
        }
    }
    if ($entry.Kind -eq 'kilo') {
        $mcp = if (Has-Prop $cfg 'mcp') { $cfg.mcp } else { $null }
        if (-not $mcp) { Fail "$f has no MCP map; vidact-core is missing" }
        else {
            foreach ($legacy in 'vidact', 'hands', 'filesystem') {
                if (Has-Prop $mcp $legacy) { Warn "$f has legacy MCP '$legacy' (tool bloat); remove it and keep only vidact-core" }
            }
            if (-not (Has-Prop $mcp 'vidact-core')) { Fail "$f is missing vidact-core MCP" }
            else {
                $vc = $mcp.'vidact-core'
                $cmdText = ($vc.command -join ' ')
                if ($cmdText -notmatch 'vidact-core\.ps1' -or $cmdText -notmatch '-Serve') { Fail "$f vidact-core command is stale: $cmdText" }
                else { Say '         vidact-core MCP command points at vidact-core.ps1 -Serve' }
            }
            $names = @($mcp.PSObject.Properties.Name)
            Say "         MCP servers: $($names -join ', ')"
            $toolEst = 24 + ($names.Count * 8)
            if ($names.Count -gt 3) { Warn "tool bloat: $($names.Count) MCP servers / ~$toolEst tools can overflow small local models (context/truncation)." }
        }
        $limits = @()
        if (Has-Prop $cfg 'provider') {
            foreach ($p in $cfg.provider.PSObject.Properties) {
                if ($p.Value.PSObject.Properties['models']) {
                    foreach ($m in $p.Value.models.PSObject.Properties) {
                        $lim = $m.Value.limit
                        if ($lim) { $limits += "$($p.Name)/$($m.Name): ctx=$($lim.context) out=$($lim.output)" }
                    }
                }
            }
        }
        if ($limits.Count -gt 0) { Say "         model limits (first 6): $(($limits | Select-Object -First 6) -join '; ')" }
        if (Has-Prop $cfg 'compaction') { Say "         compaction: $($cfg.compaction | ConvertTo-Json -Compress)" }
        if (Test-Path -LiteralPath "$f.bak-fullaccess") { Say '         changed by full-access.ps1 (backup is beside it)' }
    }
    if ($entry.Kind -eq 'mcpjson') {
        $servers = if (Has-Prop $cfg 'mcpServers') { $cfg.mcpServers } else { $null }
        if (-not $servers) { Fail "$f has no mcpServers map" }
        else {
            foreach ($legacy in 'vidact', 'hands', 'filesystem') {
                if (Has-Prop $servers $legacy) { Warn "$f has legacy MCP '$legacy' (tool bloat)" }
            }
            if (-not (Has-Prop $servers 'vidact-core')) { Fail "$f is missing vidact-core MCP" }
            else {
                $cmdText = (@($servers.'vidact-core'.command) + @($servers.'vidact-core'.args)) -join ' '
                if ($cmdText -notmatch 'vidact-core\.ps1' -or $cmdText -notmatch '-Serve') { Fail "$f vidact-core command is stale: $cmdText" }
                else { Say '         vidact-core MCP command points at vidact-core.ps1 -Serve' }
            }
            $names = @($servers.PSObject.Properties.Name)
            Say "         MCP servers: $($names -join ', ')"
            if ($names.Count -gt 2) { Warn "tool bloat: $($names.Count) MCP servers for Freebuff" }
        }
    }
}

if ($Model) {
    Say "`n== 3. Real OpenCode task with $Model"
    $oc = Resolve-OpenCode
    if (-not $oc) { Fail 'OpenCode CLI not found' }
    else {
        Say "opencode: $oc"
        try { Say "opencode version: $((& $oc --version 2>&1 | Out-String).Trim())" } catch { }
        New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $oldXdgCfg = $env:XDG_CONFIG_HOME; $oldXdgData = $env:XDG_DATA_HOME; $oldXdgCache = $env:XDG_CACHE_HOME
        foreach ($mode in 'clean', 'live') {
            $dir = Join-Path $env:TEMP "agenttest-$mode-$(Get-Random)"
            New-Item -ItemType Directory -Force -Path "$dir\work", "$dir\cfg\opencode", "$dir\data", "$dir\cache" | Out-Null
            if ($mode -eq 'clean') {
                $clean = @{ '$schema' = 'https://opencode.ai/config.json' }
                if ($Model -like 'ollama/*') {
                    $id = $Model.Substring(7)
                    $clean.providers = @{ ollama = @{
                        package = '@opencode/ai/providers/openai-compatible'
                        name = 'Ollama (clean test)'
                        settings = @{ baseURL = "$api/v1"; apiKey = 'ollama' }
                        models = @{ $id = @{ name = $id; limit = @{ context = 24576; output = 2048 }; capabilities = @{ tools = $true } } }
                    } }
                }
                [IO.File]::WriteAllText("$dir\cfg\opencode\opencode.json", ($clean | ConvertTo-Json -Depth 15), (New-Object System.Text.UTF8Encoding($false)))
                $env:XDG_CONFIG_HOME = "$dir\cfg"; $env:XDG_DATA_HOME = "$dir\data"; $env:XDG_CACHE_HOME = "$dir\cache"
            } else {
                $env:XDG_CONFIG_HOME = $oldXdgCfg; $env:XDG_DATA_HOME = $oldXdgData; $env:XDG_CACHE_HOME = $oldXdgCache
            }
            $rand = -join ((1..4) | ForEach-Object { '{0:x}' -f (Get-Random -Max 16) })
            $file = "test-$rand.txt"
            $prompt = "Create $file in the current folder containing exactly hello. You must use a tool to write the file."
            $logPath = Join-Path $LogDir "fix-agents-$mode-$stamp.log"
            $r = Run-Cli $oc @('run', $prompt, '--model', $Model, '--standalone', '--auto', '--format', 'json', '--log-level', 'error') "$dir\work" $logPath 300000
            $target = Join-Path "$dir\work" $file
            $ok = $false; $content = ''
            if (Test-Path -LiteralPath $target) {
                $content = (Get-Content -LiteralPath $target -Raw).Trim()
                $ok = ($content -ceq 'hello')
            }
            $logText = if (Test-Path -LiteralPath $logPath) { [IO.File]::ReadAllText($logPath) } else { '' }
            $toolCalls = ([regex]::Matches($logText, '"type"\s*:\s*"tool_use"')).Count
            if ($ok) { Ok "$mode config wrote exact hello in $file ($($r.Seconds)s, exit=$($r.Code), tool_use=$toolCalls) log: $logPath" }
            else {
                $why = if (Test-Path -LiteralPath $target) { "file content was [$content]" } else { 'file was not created (text-only reply or timeout)' }
                Fail "$mode config: $why (exit=$($r.Code), $($r.Seconds)s) log: $logPath"
            }
            if ($mode -eq 'live' -and $logText -notmatch 'vidact-core') {
                Warn 'live OpenCode log did not mention vidact-core (task may have used built-in write tool); check the config audit above for missing vidact-core.'
            }
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
        $env:XDG_CONFIG_HOME = $oldXdgCfg; $env:XDG_DATA_HOME = $oldXdgData; $env:XDG_CACHE_HOME = $oldXdgCache
    }
}

Say @"

== How to read this
Step 1 fails                -> that model or its template cannot call tools. Use another model.
Clean fails, live passes    -> live config or Vidact is helping route tool use.
Clean passes, live fails    -> live config/instructions are the cause (check warnings above).
Both pass                   -> OpenCode works with this model; run verify-agents.ps1 for all apps.
Config FAIL/WARN lines      -> run vidact-core.ps1 -Connect and full-access.ps1 to update every app.
Saved to $report
"@
