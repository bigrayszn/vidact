<#
  verify-agents.ps1 - prove every local agent and model can really use tools.
    powershell -NoProfile -ExecutionPolicy Bypass -File .\verify-agents.ps1
    .\verify-agents.ps1 -SkipClean -SkipFreebuff
  A real task passes only when test-<random>.txt holds exactly "hello" on one
  of the desktop paths (OneDrive Desktop or legacy Desktop), the workspace, or
  the run folder. Logs go to .\agent-debug\ unless -LogDir is given.
#>
param(
    [string]$Model = 'ollama/huihui_ai/qwen3-abliterated:8b',
    [string]$KiloModel = 'ollama/huihui_ai/qwen3-abliterated:8b',
    [string]$OpenCodeCli = '',
    [string]$KiloExe = '',
    [string]$FreebuffExe = (Join-Path $env:USERPROFILE '.config\manicode\freebuff.exe'),
    [string]$LogDir = (Join-Path $PWD 'agent-debug'),
    [switch]$SkipOpenCode,
    [switch]$SkipKilo,
    [switch]$SkipFreebuff,
    [switch]$SkipClean,
    [int]$TimeoutSec = 420
)
$ErrorActionPreference = "Continue"

$script:Passed = 0
$script:Failed = 0
$script:Skipped = 0
$script:Transcript = New-Object System.Collections.ArrayList
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$script:LogFile = Join-Path $LogDir "verify-agents-$stamp.log"

function Say([string]$m) {
    Write-Host $m
    [void]$script:Transcript.Add($m)
}
function Check([string]$name, [bool]$condition, [string]$detail = '') {
    if ($condition) {
        Say "PASS: $name"
        $script:Passed++
    } else {
        Say "FAIL: $name"
        if ($detail) { Say "  $detail" }
        $script:Failed++
    }
}
function Skip([string]$name, [string]$why) {
    Say "SKIP: $name ($why)"
    $script:Skipped++
}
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
function Get-DesktopDirs {
    $dirs = @()
    if ($env:OneDrive) { $dirs += (Join-Path $env:OneDrive 'Desktop') }
    $dirs += 'C:\Users\offic\OneDrive\Desktop'
    $dirs += 'C:\Users\offic\Desktop'
    $dirs += (Join-Path $env:USERPROFILE 'Desktop')
    $dirs += (Join-Path $env:USERPROFILE 'OneDrive\Desktop')
    $dirs += (Get-Location).Path
    return @($dirs | Where-Object { $_ } | Select-Object -Unique)
}
function Find-ExactHello([string]$fileName, [string[]]$extraDirs) {
    $dirs = @(Get-DesktopDirs) + @($extraDirs)
    foreach ($d in ($dirs | Select-Object -Unique)) {
        $p = Join-Path $d $fileName
        if (Test-Path -LiteralPath $p) {
            $raw = Get-Content -LiteralPath $p -Raw -ErrorAction SilentlyContinue
            $trim = if ($null -ne $raw) { $raw.Trim() } else { '' }
            if ($trim -ceq 'hello') { return [pscustomobject]@{ Ok = $true; Path = $p; Raw = $raw } }
            return [pscustomobject]@{ Ok = $false; Path = $p; Raw = $raw }
        }
    }
    return [pscustomobject]@{ Ok = $false; Path = ''; Raw = '' }
}
function Read-SharedText([string]$path) {
    for ($i = 0; $i -lt 12; $i++) {
        if (-not (Test-Path -LiteralPath $path)) { return '' }
        try {
            $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
            $sr = New-Object IO.StreamReader($fs, $true)
            $t = $sr.ReadToEnd(); $sr.Close(); $fs.Close()
            return ($t -replace "`0", '')
        } catch { Start-Sleep -Milliseconds 250 }
    }
    try { return (([IO.File]::ReadAllText($path)) -replace "`0", '') } catch { return '' }
}
function Quote-Arg([string]$a) {
    if ($a -eq '') { return '""' }
    if ($a -notmatch '[\s"]') { return $a }
    return '"' + ($a -replace '"', '\"') + '"'
}
function Run-Cli([string]$exe, [string[]]$cliArgs, [string]$workDir, [string]$logPath, [int]$timeoutMs) {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = (($cliArgs | ForEach-Object { Quote-Arg ([string]$_) }) -join ' ')
    $psi.WorkingDirectory = $workDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $done = $p.WaitForExit($timeoutMs)
    if (-not $done) {
        try { & taskkill.exe /PID $p.Id /T /F *> $null } catch { try { $p.Kill() } catch { } }
        try { [void]$p.WaitForExit(5000) } catch { }
        $code = 'timeout'
    } else {
        $code = $p.ExitCode
        try { $p.WaitForExit() } catch { }
    }
    $sw.Stop()
    $o = ''
    $e = ''
    try { if ($outTask.Wait(5000)) { $o = $outTask.Result } } catch { }
    try { if ($errTask.Wait(5000)) { $e = $errTask.Result } } catch { }
    try { $p.Dispose() } catch { }
    [IO.File]::WriteAllText($logPath, $o + "`n--- STDERR ---`n" + $e, $utf8)
    return [pscustomobject]@{ Code = $code; Seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1); Log = $logPath; Text = ($o + "`n" + $e) }
}
function New-TestName([string]$prefix) {
    $rand = -join ((1..6) | ForEach-Object { '{0:x}' -f (Get-Random -Max 16) })
    return "test-$prefix-$rand.txt"
}
function Remove-TestTargets([string]$fileName, [string[]]$extraDirs) {
    foreach ($d in (@(Get-DesktopDirs) + @($extraDirs) | Select-Object -Unique)) {
        $p = Join-Path $d $fileName
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
    }
}

Say "=== Verify Agents: config, Vidact tools and real file tasks ==="
Say "time: $(Get-Date -Format s)  model: $Model  kilo model: $KiloModel"

# ------------------------------------------------------------ Vidact core
Say "`n--- Vidact core ---"
$core = Join-Path $PSScriptRoot 'win\vidact-core.ps1'
$winPs1 = Join-Path $PSScriptRoot 'win\win.ps1'
Check 'vidact-core.ps1 exists' (Test-Path -LiteralPath $core) $core
Check 'vidact.ps1 front door exists' (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'win\vidact.ps1')) ''
Check 'brain.ps1 exists' (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'win\brain.ps1')) ''
$coreOut = ''
if (Test-Path -LiteralPath $core) {
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $coreOut = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $core -Test 2>&1 | Out-String).Trim()
        if ($coreOut -match 'PASS server') { break }
        Start-Sleep -Milliseconds 700
    }
}
Check 'vidact-core MCP server answers tools/list' ($coreOut -match 'PASS server') $coreOut

# ------------------------------------------------------------ configs
Say "`n--- Configs ---"
$ocConfigPath = Join-Path $env:USERPROFILE '.config\opencode\opencode.json'
if (Test-Path -LiteralPath $ocConfigPath) {
    try {
        $oc = Read-JsonLoose $ocConfigPath
        $ocServers = if ((Has-Prop $oc 'mcp') -and (Has-Prop $oc.mcp 'servers')) { $oc.mcp.servers } elseif (Has-Prop $oc 'mcp') { $oc.mcp } else { $null }
        $vc = if ($ocServers -and (Has-Prop $ocServers 'vidact-core')) { $ocServers.'vidact-core' } else { $null }
        Check 'OpenCode has vidact-core MCP' ($null -ne $vc) $ocConfigPath
        if ($vc) {
            $cmd = ($vc.command -join ' ')
            Check 'OpenCode vidact-core runs vidact-core.ps1 -Serve' (($cmd -match 'vidact-core\.ps1') -and ($cmd -match '-Serve')) $cmd
            Check 'OpenCode vidact-core has codemode=false' ((Has-Prop $vc 'codemode') -and ($vc.codemode -eq $false)) 'v2 hides MCP tools in execute Code Mode without this'
            Check 'OpenCode vidact-core has protocol=legacy' ((Has-Prop $vc 'protocol') -and ([string]$vc.protocol -eq 'legacy')) ''
        }
        $legacyOc = @()
        if ($ocServers) { foreach ($n in 'vidact', 'hands', 'filesystem') { if (Has-Prop $ocServers $n) { $legacyOc += $n } } }
        Check 'OpenCode has no legacy vidact/hands/filesystem MCP entries' ($legacyOc.Count -eq 0) ($legacyOc -join ', ')
        Check 'OpenCode uses valid V1 permission map (no V2 permissions array)' ((Has-Prop $oc 'permission') -and (-not (Has-Prop $oc 'permissions')) -and (Has-Prop $oc.permission 'vidact-core_*')) ''
    } catch { Check 'OpenCode config parses' $false $_.Exception.Message }
} else { Check 'OpenCode config exists' $false $ocConfigPath }

$kiloCliPath = Join-Path $env:USERPROFILE '.config\kilo\kilo.jsonc'
if (Test-Path -LiteralPath $kiloCliPath) {
    try {
        $kc = Read-JsonLoose $kiloCliPath
        $kvc = if ((Has-Prop $kc 'mcp') -and (Has-Prop $kc.mcp 'vidact-core')) { $kc.mcp.'vidact-core' } else { $null }
        Check 'Kilo CLI has vidact-core MCP' ($null -ne $kvc) $kiloCliPath
        if ($kvc) { $cmd = ($kvc.command -join ' '); Check 'Kilo CLI vidact-core runs vidact-core.ps1 -Serve' (($cmd -match 'vidact-core\.ps1') -and ($cmd -match '-Serve')) $cmd }
        $legacyK = @()
        if (Has-Prop $kc 'mcp') { foreach ($n in 'vidact', 'hands', 'filesystem') { if (Has-Prop $kc.mcp $n) { $legacyK += $n } } }
        Check 'Kilo CLI has no legacy vidact/hands/filesystem MCP entries' ($legacyK.Count -eq 0) ($legacyK -join ', ')
        Check 'Kilo CLI uses valid V1 permission map (no V2 permissions array)' ((Has-Prop $kc 'permission') -and (-not (Has-Prop $kc 'permissions')) -and (Has-Prop $kc.permission 'vidact-core_*')) ''
        $m4 = $null
        if ((Has-Prop $kc 'provider') -and (Has-Prop $kc.provider 'ollama') -and (Has-Prop $kc.provider.ollama 'models')) {
            $m4 = $kc.provider.ollama.models.PSObject.Properties['huihui_ai/qwen3-abliterated:4b']
        }
        Check 'Kilo CLI 4B context limit >= 48000 (safe for Kilo compaction estimator)' ($null -ne $m4 -and $m4.Value.limit.context -ge 48000) $(if ($m4) { "ctx=$($m4.Value.limit.context) out=$($m4.Value.limit.output)" } else { 'model missing' })
    } catch { Check 'Kilo CLI config parses' $false $_.Exception.Message }
} else { Check 'Kilo CLI config exists' $false $kiloCliPath }

$kiloDesktopPath = Join-Path $env:APPDATA 'Kilo Desktop\plugins\kilo.core\agent\runtime\config\kilo\kilo.jsonc'
if (Test-Path -LiteralPath $kiloDesktopPath) {
    try {
        $kd = Read-JsonLoose $kiloDesktopPath
        $dvc = if ((Has-Prop $kd 'mcp') -and (Has-Prop $kd.mcp 'vidact-core')) { $kd.mcp.'vidact-core' } else { $null }
        Check 'Kilo Desktop runtime has vidact-core MCP' ($null -ne $dvc) $kiloDesktopPath
        $legacyD = @()
        if (Has-Prop $kd 'mcp') { foreach ($n in 'vidact', 'hands', 'filesystem') { if (Has-Prop $kd.mcp $n) { $legacyD += $n } } }
        Check 'Kilo Desktop runtime has no legacy vidact/hands/filesystem MCP entries' ($legacyD.Count -eq 0) ($legacyD -join ', ')
        Check 'Kilo Desktop runtime uses valid V1 permission map (no V2 permissions array)' ((Has-Prop $kd 'permission') -and (-not (Has-Prop $kd 'permissions')) -and (Has-Prop $kd.permission 'vidact-core_*')) ''
    } catch { Check 'Kilo Desktop config parses' $false $_.Exception.Message }
} else { Check 'Kilo Desktop runtime config exists' $false $kiloDesktopPath }

$mcpPath = Join-Path $env:USERPROFILE '.agents\mcp.json'
if (Test-Path -LiteralPath $mcpPath) {
    try {
        $mc = Read-JsonLoose $mcpPath
        $mvc = if ((Has-Prop $mc 'mcpServers') -and (Has-Prop $mc.mcpServers 'vidact-core')) { $mc.mcpServers.'vidact-core' } else { $null }
        Check 'Shared ~/.agents/mcp.json has vidact-core' ($null -ne $mvc) $mcpPath
        if ($mvc) {
            $cmd = (@($mvc.command) + @($mvc.args)) -join ' '
            Check '~/.agents/mcp.json vidact-core runs vidact-core.ps1 -Serve' (($cmd -match 'vidact-core\.ps1') -and ($cmd -match '-Serve')) $cmd
        }
        $legacyM = @()
        if (Has-Prop $mc 'mcpServers') { foreach ($n in 'vidact', 'hands', 'filesystem') { if (Has-Prop $mc.mcpServers $n) { $legacyM += $n } } }
        Check '~/.agents/mcp.json has no legacy vidact/hands/filesystem entries' ($legacyM.Count -eq 0) ($legacyM -join ', ')
    } catch { Check '~/.agents/mcp.json parses' $false $_.Exception.Message }
} else { Check '~/.agents/mcp.json exists' $false $mcpPath }

$skillNames = @('choose-tool', 'open-apps', 'manage-files', 'pc-health', 'use-screen', 'get-tool', 'make-skill')
$missingSkills = @($skillNames | Where-Object { -not (Test-Path -LiteralPath (Join-Path $env:USERPROFILE ".agents\skills\$_\SKILL.md")) })
Check 'Shared skills installed in ~/.agents/skills' ($missingSkills.Count -eq 0) ("missing: " + ($missingSkills -join ', '))

try {
    $tags = Invoke-RestMethod 'http://127.0.0.1:11434/api/tags' -TimeoutSec 10
    Check 'Ollama reachable with at least one model' (@($tags.models).Count -gt 0) ''
} catch { Check 'Ollama reachable' $false $_.Exception.Message }

# ------------------------------------------------------------ real tasks
Say "`n--- Real tasks (PASS only for exact hello on disk) ---"
$taskResults = @{}
$env:OLLAMA_CONTEXT_LENGTH = [string]([Environment]::GetEnvironmentVariable('OLLAMA_CONTEXT_LENGTH', 'User'))

# OpenCode CLI - live config with Vidact
$ocExe = Resolve-OpenCode
if ($SkipOpenCode) { Skip 'OpenCode CLI live task' 'SkipOpenCode' }
elseif (-not $ocExe) { Check 'OpenCode CLI live task' $false 'opencode-cli.exe not found' }
else {
    $work = Join-Path $env:TEMP "verify-oc-live-$stamp-$((Get-Random -Max 9999))"
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    $name = New-TestName 'oc'
    Remove-TestTargets $name @($work)
    $prompt = "Create $name on my desktop containing hello."
    $log = Join-Path $LogDir "verify-opencode-live-$stamp.log"
    Say "OpenCode live: $prompt"
    $r = Run-Cli $ocExe @('run', $prompt, '--model', $Model, '--standalone', '--auto', '--format', 'json', '--log-level', 'error') $work $log ($TimeoutSec * 1000)
    $hit = Find-ExactHello $name @($work)
    $toolCalls = ([regex]::Matches($r.Text, '"type"\s*:\s*"tool_use"')).Count
    $ok = $hit.Ok
    $taskResults['OpenCodeCLI'] = $ok
    Check "OpenCode CLI live task wrote exact hello ($name)" $ok $(if ($hit.Path) { "path=$($hit.Path) content=[$($hit.Raw.Trim())] exit=$($r.Code) sec=$($r.Seconds) tool_use=$toolCalls log=$log" } else { "not found; exit=$($r.Code) sec=$($r.Seconds) log=$log" })
    Say "  OpenCode live: $($r.Seconds)s exit=$($r.Code) tool_use=$toolCalls log=$log"
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

# OpenCode CLI - clean config with NO Vidact/MCP/instructions
if ($SkipOpenCode) { }
elseif ($SkipClean) { Skip 'OpenCode CLI clean task (no Vidact)' 'SkipClean' }
elseif (-not $ocExe) { Check 'OpenCode CLI clean task' $false 'opencode-cli.exe not found' }
else {
    $base = Join-Path $env:TEMP "verify-oc-clean-$stamp-$((Get-Random -Max 9999))"
    New-Item -ItemType Directory -Force -Path "$base\cfg\opencode", "$base\work", "$base\data", "$base\cache" | Out-Null
    $modelId = $Model -replace '^ollama/', ''
    $clean = @{ '$schema' = 'https://opencode.ai/config.json'; providers = @{ ollama = @{
        package = '@opencode/ai/providers/openai-compatible'; name = 'Ollama (clean verify)'
        settings = @{ baseURL = 'http://127.0.0.1:11434/v1'; apiKey = 'ollama' }
        models = @{ $modelId = @{ name = 'clean model'; limit = @{ context = 24576; output = 2048 }; capabilities = @{ tools = $true } } }
    } } }
    [IO.File]::WriteAllText("$base\cfg\opencode\opencode.json", ($clean | ConvertTo-Json -Depth 15), (New-Object System.Text.UTF8Encoding($false)))
    $name = New-TestName 'clean'
    Remove-TestTargets $name @("$base\work")
    $prompt = "Create $name on my desktop containing hello."
    $log = Join-Path $LogDir "verify-opencode-clean-$stamp.log"
    Say "OpenCode clean (no Vidact/MCP/instructions): $prompt"
    $oldCfg = $env:XDG_CONFIG_HOME; $oldData = $env:XDG_DATA_HOME; $oldCache = $env:XDG_CACHE_HOME
    $env:XDG_CONFIG_HOME = "$base\cfg"; $env:XDG_DATA_HOME = "$base\data"; $env:XDG_CACHE_HOME = "$base\cache"
    $r = Run-Cli $ocExe @('run', $prompt, '--model', $Model, '--standalone', '--auto', '--format', 'json', '--log-level', 'error') "$base\work" $log ($TimeoutSec * 1000)
    $env:XDG_CONFIG_HOME = $oldCfg; $env:XDG_DATA_HOME = $oldData; $env:XDG_CACHE_HOME = $oldCache
    $hit = Find-ExactHello $name @("$base\work")
    Check "OpenCode CLI clean task (no Vidact) wrote exact hello ($name)" $hit.Ok $(if ($hit.Path) { "path=$($hit.Path) content=[$($hit.Raw.Trim())] exit=$($r.Code) sec=$($r.Seconds) log=$log" } else { "not found; exit=$($r.Code) sec=$($r.Seconds) log=$log" })
    Say "  OpenCode clean: $($r.Seconds)s exit=$($r.Code) log=$log"
    Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
}

# Kilo CLI - live config with vidact-core only
$kilo = Resolve-Kilo
if ($SkipKilo) { Skip 'Kilo CLI live task' 'SkipKilo' }
elseif (-not $kilo) { Check 'Kilo CLI live task' $false 'kilo.exe not found' }
else {
    $work = Join-Path $env:TEMP "verify-kilo-$stamp-$((Get-Random -Max 9999))"
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    $name = New-TestName 'kilo'
    Remove-TestTargets $name @($work)
    $prompt = "Create $name on my desktop containing hello."
    $log = Join-Path $LogDir "verify-kilo-cli-$stamp.log"
    Say "Kilo CLI live: $prompt"
    $r = Run-Cli $kilo @('run', $prompt, '--auto', '--log-level', 'INFO', '--print-logs', '--format', 'json', '-m', $KiloModel) $work $log ($TimeoutSec * 1000)
    $hit = Find-ExactHello $name @($work)
    $toolCalls = ([regex]::Matches($r.Text, '"type":"tool_use"')).Count
    $ok = $hit.Ok
    $taskResults['KiloCLI'] = $ok
    Check "Kilo CLI live task wrote exact hello ($name)" $ok $(if ($hit.Path) { "path=$($hit.Path) content=[$($hit.Raw.Trim())] exit=$($r.Code) sec=$($r.Seconds) tool_use=$toolCalls log=$log" } else { "not found; exit=$($r.Code) sec=$($r.Seconds) log=$log" })
    Say "  Kilo CLI: $($r.Seconds)s exit=$($r.Code) tool_use=$toolCalls log=$log"
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

# Freebuff CLI - TUI, automated through a real console window
if ($SkipFreebuff) { Skip 'Freebuff CLI live task' 'SkipFreebuff' }
elseif (-not (Test-Path -LiteralPath $FreebuffExe)) { Skip 'Freebuff CLI live task' "freebuff.exe not found at $FreebuffExe" }
elseif (-not (Test-Path -LiteralPath $winPs1)) { Check 'Freebuff CLI live task' $false "win.ps1 not found at $winPs1" }
else {
    $fbWork = Join-Path $env:TEMP "verify-freebuff-$stamp-$((Get-Random -Max 9999))"
    New-Item -ItemType Directory -Force -Path $fbWork | Out-Null
    $name = New-TestName 'fb'
    Remove-TestTargets $name @($fbWork)
    $prompt = "Create $name on my desktop containing hello."
    $cmdPath = Join-Path $fbWork 'run-freebuff.cmd'
    $cmdText = "@echo off`r`ntitle FreebuffVerify`r`n`"$FreebuffExe`" --cwd `"$fbWork`"`r`n"
    [IO.File]::WriteAllText($cmdPath, $cmdText, (New-Object System.Text.UTF8Encoding($false)))
    $before = @()
    try { $before = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 list 2>&1 | ForEach-Object { if ("$_" -match '^(0x[0-9A-Fa-f]+)\s+\|\s+(\d+)\s+\|\s+([^|]+)\|\s+([^|]+)\|\s+([^|]+)\|\s+([^|]+)\|') { $Matches[1] } }) } catch { }
    $fbBefore = @(Get-Process freebuff -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
    $cmdProc = Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', "`"$cmdPath`"") -WindowStyle Normal -PassThru
    $hwnd = ''
    for ($i = 0; $i -lt 20 -and -not $hwnd; $i++) {
        Start-Sleep -Milliseconds 800
        $lines = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 list 2>&1)
        foreach ($line in $lines) {
            $s = [string]$line
            if ($s -match '^(0x[0-9A-Fa-f]+)\s+\|\s+(\d+)\s+\|\s+([^|]+)\|\s+([^|]+)\|\s+([^|]+)\|\s+([^|]+)\|') {
                $h = $Matches[1]; $app = $Matches[3].Trim(); $title = $Matches[6].Trim()
                $wpid = 0; [void][int]::TryParse($Matches[2], [ref]$wpid)
                if (($before -notcontains $h) -and (($title -match 'FreebuffVerify|Freebuff:') -or ($wpid -eq $cmdProc.Id) -or ($app -match '^(WindowsTerminal|cmd|conhost|OpenConsole)$'))) { $hwnd = $h; break }
            }
        }
    }
    $fbLog = Join-Path $LogDir "verify-freebuff-$stamp.log"
    if (-not $hwnd) {
        Check "Freebuff CLI live task wrote exact hello ($name)" $false "could not find Freebuff console window; log=$fbLog"
        try { & taskkill.exe /PID $cmdProc.Id /T /F *> $null } catch { }
        Get-Process freebuff -ErrorAction SilentlyContinue | Where-Object { $fbBefore -notcontains $_.Id } | Stop-Process -Force -ErrorAction SilentlyContinue
    } else {
        Say "Freebuff window: $hwnd  $prompt"
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 focus $hwnd | Out-Null
        $ready = $false
        for ($w = 0; $w -lt 30 -and -not $ready; $w++) {
            Start-Sleep -Seconds 1
            $v = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 see $hwnd 2>&1)
            $vt = ($v -join "`n")
            if ($vt -match 'Enter a coding task') { $ready = $true; break }
            if ($vt -match 'choose model|Esc cancel|Select model') {
                & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 keys $hwnd '{ESC}' | Out-Null
                Start-Sleep -Seconds 2
            }
        }
        $rectLine = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 list 2>&1 | Where-Object { "$_" -match "^$hwnd\s" } | Select-Object -First 1)
        $rx = 27; $ry = 38; $rw = 1752; $rh = 936
        if ("$rectLine" -match '\|\s+(-?\d+),(-?\d+)\s+(\d+)x(\d+)\s+\|') { $rx = [int]$Matches[1]; $ry = [int]$Matches[2]; $rw = [int]$Matches[3]; $rh = [int]$Matches[4] }
        Add-Type @'
using System; using System.Runtime.InteropServices;
public static class VidVerifyClick {
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  public static void Click(int x, int y) { SetCursorPos(x, y); System.Threading.Thread.Sleep(120); mouse_event(2, 0, 0, 0, UIntPtr.Zero); System.Threading.Thread.Sleep(60); mouse_event(4, 0, 0, 0, UIntPtr.Zero); }
}
'@
        [void][VidVerifyClick]::SetProcessDPIAware()
        $pasteView = @()
        $pasted = $false
        for ($try = 1; $try -le 3 -and -not $pasted; $try++) {
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 focus $hwnd | Out-Null
            [VidVerifyClick]::Click([int]($rx + 0.27 * $rw), [int]($ry + 0.81 * $rh))
            Start-Sleep -Milliseconds 500
            Set-Clipboard -Value $prompt
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 keys $hwnd '^v' | Out-Null
            Start-Sleep -Seconds 1
            $pasteView = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 see $hwnd 2>&1)
            $frag = $name.Substring(0, [Math]::Min(8, $name.Length))
            if (($pasteView -join "`n") -match [regex]::Escape($frag)) { $pasted = $true }
        }
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 keys $hwnd '{ENTER}' | Out-Null
        $hit = [pscustomobject]@{ Ok = $false; Path = ''; Raw = '' }
        for ($i = 1; $i -le 24; $i++) {
            Start-Sleep -Seconds 5
            $hit = Find-ExactHello $name @($fbWork)
            if ($hit.Ok) { break }
            if (-not (Get-Process freebuff -ErrorAction SilentlyContinue)) { break }
        }
        $view = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 see $hwnd 2>&1) + @($pasteView)
        [IO.File]::WriteAllText($fbLog, ("Prompt: $prompt`nWINDOW: $hwnd`n" + (($view | Select-Object -Last 80) -join "`n") + "`nFOUND: $($hit.Path) [$($hit.Raw)]`n"), (New-Object System.Text.UTF8Encoding($false)))
        $ok = $hit.Ok
        $taskResults['FreebuffCLI'] = $ok
        Check "Freebuff CLI live task wrote exact hello ($name)" $ok $(if ($hit.Path) { "path=$($hit.Path) content=[$($hit.Raw.Trim())] log=$fbLog" } else { "not found after wait; log=$fbLog" })
        try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $winPs1 close $hwnd | Out-Null } catch { }
        try { & taskkill.exe /PID $cmdProc.Id /T /F *> $null } catch { }
        Get-Process freebuff -ErrorAction SilentlyContinue | Where-Object { $fbBefore -notcontains $_.Id } | Stop-Process -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $fbWork -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ------------------------------------------------------------ summary
Say ""
Say "=== Summary: $($script:Passed) passed, $($script:Failed) failed, $($script:Skipped) skipped ==="
if ($taskResults.Count -gt 0) {
    $parts = @(); foreach ($k in $taskResults.Keys) { $parts += "$k=$(if ($taskResults[$k]) { 'PASS' } else { 'FAIL' })" }
    Say ("Apps: " + ($parts -join ', '))
}
$allOk = ($script:Failed -eq 0)
if ($allOk) { Say 'All checks PASSED.' } else { Say 'Some checks FAILED.' }
[IO.File]::WriteAllText($script:LogFile, (($script:Transcript -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
Write-Host "Saved: $script:LogFile"
if (-not $allOk) { exit 1 } else { exit 0 }
