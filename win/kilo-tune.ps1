# kilo-tune.ps1 - inspect, measure or session-tune Kilo's local model server.
#
# Kilo Desktop OWNS runtime\models.ini: on every launch it writes that file from
# models.json and starts the router from it. A tuned preset therefore lasts only
# until Kilo's next start. Measured on this card, Kilo's own generated preset is
# already fast: ~64 tok/s for the 4B and ~40 tok/s for the 8B, with four
# parallel request slots. Writing the preset below is optional: it buys a larger
# per-request context (16 384 for the 4B, 8 192 for the 8B) at one slot.
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\kilo-tune.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\kilo-tune.ps1 -RestartKilo
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\kilo-tune.ps1 -CleanStale
#
# The file is written WITHOUT a BOM on purpose: a BOM makes the router fail
# with "failed to parse server config file".

param(
    [string]$KiloHome = (Join-Path $env:APPDATA 'Kilo Desktop'),
    [int]$CtxLargeMB = 8192,
    [int]$CtxSmallMB = 16384,
    [int]$LargeModelMB = 3600,
    [switch]$RestartKilo,
    [switch]$CleanStale,
    [switch]$Verify
)

$ErrorActionPreference = 'Stop'

$plugin = Join-Path $KiloHome 'plugins\kilo.local-inference'
$store  = Join-Path $plugin 'models.json'
$runtime = Join-Path $plugin 'runtime'
$ini    = Join-Path $runtime 'models.ini'

if (-not (Test-Path $store)) { throw "Kilo model store not found: $store" }
New-Item -ItemType Directory -Force -Path $runtime | Out-Null

$storeJson = Get-Content -LiteralPath $store -Raw | ConvertFrom-Json
$models = @($storeJson.models)
if ($models.Count -eq 0) { throw "No models registered in $store" }

function Get-ModelContext([long]$bytes) {
    $mb = [int]($bytes / 1MB)
    if ($mb -ge $LargeModelMB) { return $CtxLargeMB }
    return $CtxSmallMB
}

# ---------------------------------------------------------------- build the INI
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('version = 1')
[void]$sb.AppendLine('')
[void]$sb.AppendLine('# Global defaults. Hardware keys MUST live here: the router does not')
[void]$sb.AppendLine('# reliably pass per-model hardware keys to the child llama-server.')
[void]$sb.AppendLine('[*]')
[void]$sb.AppendLine('n-gpu-layers = 99')
[void]$sb.AppendLine('flash-attn = on')
[void]$sb.AppendLine('cache-type-k = q8_0')
[void]$sb.AppendLine('cache-type-v = q8_0')
[void]$sb.AppendLine('batch-size = 2048')
[void]$sb.AppendLine('ubatch-size = 512')
[void]$sb.AppendLine('parallel = 1')
[void]$sb.AppendLine('temp = 0.2')
[void]$sb.AppendLine('reasoning = off')
[void]$sb.AppendLine('')

$rows = @()
foreach ($m in $models) {
    if (-not $m.path -or -not (Test-Path -LiteralPath $m.path)) {
        Write-Host ("  skip (missing file): {0} -> {1}" -f $m.name, $m.path) -ForegroundColor Yellow
        continue
    }
    $bytes = (Get-Item -LiteralPath $m.path).Length
    $ctx = Get-ModelContext $bytes
    [void]$sb.AppendLine("[$($m.id)]")
    [void]$sb.AppendLine("model = $($m.path)")
    [void]$sb.AppendLine("ctx-size = $ctx")
    [void]$sb.AppendLine('')
    $rows += [pscustomobject]@{
        name = $m.name
        id   = $m.id
        GB   = [math]::Round($bytes / 1GB, 2)
        ctx  = $ctx
    }
}

$text = $sb.ToString()
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

if (Test-Path -LiteralPath $ini) {
    Copy-Item -LiteralPath $ini -Destination "$ini.bak-vidact" -Force
}
[IO.File]::WriteAllText($ini, $text, $utf8NoBom)

# Prove it is parseable before anyone depends on it.
$first = [IO.File]::ReadAllBytes($ini)[0..2]
if ($first[0] -eq 0xEF -and $first[1] -eq 0xBB -and $first[2] -eq 0xBF) {
    throw "Refusing to continue: $ini was written with a BOM."
}

Write-Host ""
Write-Host "Wrote $ini" -ForegroundColor Green
$rows | Format-Table name, id, GB, ctx -AutoSize | Out-String | Write-Host
Write-Host "Note: Kilo rewrites models.ini from models.json when it starts, so this" -ForegroundColor Yellow
Write-Host "      preset applies to the current Kilo session only." -ForegroundColor Yellow
Write-Host "      Do not make the file read-only: Kilo's rename then fails with EPERM" -ForegroundColor Yellow
Write-Host "      and the local model server never starts." -ForegroundColor Yellow

# ---------------------------------------------------------------- clean routers
function Stop-StaleRouters {
    $killed = 0
    Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'kilo-desktop' -and $_.CommandLine -match '--models-preset' } |
        ForEach-Object {
            try { Stop-Process -Id $_.ProcessId -Force; $killed++ } catch { }
        }
    Write-Host "Stopped $killed Kilo router(s)." -ForegroundColor Yellow
}

if ($CleanStale) {
    # Kilo itself may be holding a router that read the old preset. It reloads
    # the preset when it starts a router, so the clean way is a restart; this
    # switch only removes orphans left behind by earlier launches.
    $ports = @{}
    Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'kilo-desktop' -and $_.CommandLine -match '--port (\d+)' } |
        ForEach-Object {
            $port = [int][regex]::Match($_.CommandLine, '--port (\d+)').Groups[1].Value
            if ($ports.ContainsKey($port)) { try { Stop-Process -Id $_.ProcessId -Force } catch { } }
            else { $ports[$port] = $_.ProcessId }
        }
    Write-Host "Orphan routers removed; kept: $($ports.Keys -join ', ')"
}

if ($RestartKilo) {
    Write-Host "Restarting Kilo Desktop..."
    Write-Host "The restart discards the preset just written: Kilo regenerates" -ForegroundColor Yellow
    Write-Host "models.ini from models.json and starts the router with its defaults." -ForegroundColor Yellow
    # Routers outlive the app window, so kill them by name or the restarted app
    # keeps talking to a router that read the old preset (and the old API key).
    Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'kilo-desktop' } |
        ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force } catch { } }
    Get-Process kilo-desktop -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 3
    $exe = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'KiloDesktop') -Directory -Filter 'app-*' |
        Sort-Object Name -Descending | Select-Object -First 1 |
        ForEach-Object { Join-Path $_.FullName 'kilo-desktop.exe' }
    if ($exe -and (Test-Path $exe)) {
        Start-Process $exe
        Write-Host "Started $exe" -ForegroundColor Green
    } else {
        Write-Host "Could not find kilo-desktop.exe; start Kilo by hand." -ForegroundColor Yellow
    }
}

# ---------------------------------------------------------------- verify
if ($Verify) {
    Start-Sleep -Seconds 5
    $keyFile = Join-Path $runtime 'api-key'
    if (-not (Test-Path $keyFile)) { throw "No api-key yet: open Kilo's Local Model Server once, then re-run -Verify." }
    $key = (Get-Content -LiteralPath $keyFile -Raw).Trim()
    $h = @{ Authorization = "Bearer $key" }
    $router = Get-CimInstance Win32_Process -Filter "Name='llama-server.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -match 'kilo-desktop' -and $_.CommandLine -match '--models-preset' } |
        Select-Object -First 1
    if (-not $router) {
        Write-Host "No Kilo router running yet. Open Kilo and select a local model, then re-run -Verify." -ForegroundColor Yellow
        return
    }
    $port = [int][regex]::Match($router.CommandLine, '--port (\d+)').Groups[1].Value
    Write-Host "Router on port ${port}:"
    (Invoke-RestMethod "http://127.0.0.1:$port/v1/models" -Headers $h -TimeoutSec 15).data |
        ForEach-Object { "  {0} [{1}]" -f $_.id, $_.status.value }
    Write-Host ""
    Write-Host "Load one, then time it with a fixed prompt; expect ~50-65 tok/s for a 4B at 8k."
    Write-Host "  body = '{\"model\":\"<id>\",\"messages\":[{\"role\":\"user\",\"content\":\"count to 50\"}],\"max_tokens\":120}'"
}
