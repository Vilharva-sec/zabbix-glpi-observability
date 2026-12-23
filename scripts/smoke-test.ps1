# ==============================================================================
# Smoke test end-to-end para zabbix-glpi-observability (Windows PowerShell)
# Uso: powershell -ExecutionPolicy Bypass -File .\scripts\smoke-test.ps1 [-EnvFile .env] [-Project ""]
# ==============================================================================
param(
    [string]$EnvFile = ".env",
    [string]$Project = ""
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $EnvFile)) {
    throw "Arquivo de ambiente '$EnvFile' nao encontrado. Gere com: powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 init"
}

$envMap = @{}
Get-Content $EnvFile | ForEach-Object {
    if ($_ -match '^\s*([^#\s=]+)\s*=\s*(.*)\s*$') {
        $envMap[$Matches[1]] = $Matches[2]
    }
}

$glpiPort = if ($envMap["GLPI_PORT"]) { $envMap["GLPI_PORT"] } else { "8080" }
$zbxPort = if ($envMap["ZABBIX_WEB_PORT"]) { $envMap["ZABBIX_WEB_PORT"] } else { "8082" }
$grafanaPort = if ($envMap["GRAFANA_PORT"]) { $envMap["GRAFANA_PORT"] } else { "3000" }
$scrutinyPort = if ($envMap["SCRUTINY_PORT"]) { $envMap["SCRUTINY_PORT"] } else { "8081" }
$mailpitPort = if ($envMap["MAILPIT_PORT"]) { $envMap["MAILPIT_PORT"] } else { "8025" }
$proxyHttpsPort = if ($envMap["PROXY_HTTPS_PORT"]) { $envMap["PROXY_HTTPS_PORT"] } else { "443" }
$grafanaUser = if ($envMap["GF_SECURITY_ADMIN_USER"]) { $envMap["GF_SECURITY_ADMIN_USER"] } else { "admin" }
$grafanaPass = $envMap["GF_SECURITY_ADMIN_PASSWORD"]

$composeArgs = @("compose", "--env-file", $EnvFile)
if ($Project) { $composeArgs += @("-p", $Project) }
$projectName = if ($Project) { $Project } else { "zabbix-glpi-observability" }

Write-Host "==> 1. Validando docker-compose.yml..."
& docker @composeArgs config --quiet
if ($LASTEXITCODE -ne 0) { throw "docker compose config falhou." }
Write-Host "    [OK] Sintaxe e variaveis obrigatorias validas."

Write-Host "==> 2. Verificando saude de todos os servicos principais..."
foreach ($svc in @("banco-glpi", "banco-zabbix", "glpi", "zabbix-server", "zabbix-web", "grafana", "scrutiny")) {
    $cid = (& docker @composeArgs ps -q $svc).Trim()
    if (-not $cid) { throw "Servico '$svc' nao esta rodando." }
    $status = (& docker inspect --format "{{.State.Health.Status}}" $cid).Trim()
    Write-Host "    [OK] ${svc}: ${status}"
    if ($status -ne "healthy") { throw "Servico '$svc' nao esta healthy (atual: $status)." }
}

Write-Host "==> 3. Verificando segmentacao e isolamento da rede backend_net (internal: true)..."
$backendInternal = (& docker network inspect --format "{{.Internal}}" "${projectName}_backend_net").Trim()
if ($backendInternal -ne "true") { throw "Rede '${projectName}_backend_net' nao esta internal=true!" }
foreach ($db in @("banco-glpi", "banco-zabbix")) {
    $dbCid = (& docker @composeArgs ps -q $db).Trim()
    $dbNets = (& docker inspect --format "{{range `$k,`$v := .NetworkSettings.Networks}}{{`$k}} {{end}}" $dbCid).Trim()
    if ($dbNets -match "frontend_net") { throw "Banco '$db' nao deveria estar na frontend_net ($dbNets)!" }
}
Write-Host "    [OK] ${projectName}_backend_net internal=true e bancos isolados."

Write-Host "==> 4. Validando endpoints HTTP em 127.0.0.1..."
foreach ($item in @(
    @{ Name = "GLPI"; Url = "http://127.0.0.1:${glpiPort}/" },
    @{ Name = "Zabbix Web"; Url = "http://127.0.0.1:${zbxPort}/" },
    @{ Name = "Grafana"; Url = "http://127.0.0.1:${grafanaPort}/api/health" },
    @{ Name = "Scrutiny"; Url = "http://127.0.0.1:${scrutinyPort}/api/health" }
)) {
    $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 15 $item.Url
    Write-Host "    [OK] $($item.Name): HTTP $($r.StatusCode) ($($item.Url))"
}

Write-Host "==> 5. Garantindo que InfluxDB (8086) nao esta exposto no host..."
$exposed8086 = $false
try {
    Invoke-WebRequest -UseBasicParsing -TimeoutSec 3 "http://127.0.0.1:8086/health" | Out-Null
    $exposed8086 = $true
} catch { }
if ($exposed8086) { throw "Porta 8086 esta acessivel no host!" }
Write-Host "    [OK] Porta 8086 fechada no host."

Write-Host "==> 6. Validando API JSON-RPC do Zabbix 7.0..."
$zbxResp = Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:${zbxPort}/api_jsonrpc.php" `
    -ContentType "application/json-rpc" `
    -Body '{"jsonrpc":"2.0","method":"apiinfo.version","params":[],"id":1}'
if ($zbxResp.result -notlike "7.0.*") { throw "Versao inesperada da API Zabbix: $($zbxResp.result)" }
Write-Host "    [OK] Zabbix API version: $($zbxResp.result)"

Write-Host "==> 7. Validando plugin, datasource e dashboard provisionado no Grafana..."
$pair = "${grafanaUser}:${grafanaPass}"
$authHeader = @{ Authorization = "Basic " + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($pair)) }
$pluginInfo = Invoke-RestMethod -Headers $authHeader "http://127.0.0.1:${grafanaPort}/api/plugins/alexanderzobnin-zabbix-app/settings"
if (-not $pluginInfo.enabled) { throw "Plugin alexanderzobnin-zabbix-app nao esta habilitado." }
Write-Host "    [OK] Plugin alexanderzobnin-zabbix-app v$($pluginInfo.info.version) habilitado."

$dsHealth = Invoke-RestMethod -Headers $authHeader "http://127.0.0.1:${grafanaPort}/api/datasources/uid/zabbix-observability/health"
if ($dsHealth.status -ne "OK") { throw "Datasource Zabbix falhou: $($dsHealth | ConvertTo-Json -Compress)" }
Write-Host "    [OK] Datasource Zabbix health: $($dsHealth.status) - $($dsHealth.message)"

$dashInfo = Invoke-RestMethod -Headers $authHeader "http://127.0.0.1:${grafanaPort}/api/dashboards/uid/zabbix-stack-overview"
if ($dashInfo.dashboard.uid -ne "zabbix-stack-overview") { throw "Dashboard provisionado nao encontrado." }
Write-Host "    [OK] Dashboard provisionado ($($dashInfo.dashboard.title)) carregado."

Write-Host "==> 8. Validando cron do GLPI e suporte a timezone no MariaDB..."
$glpiLogs = & docker @composeArgs logs --no-color glpi 2>&1
if (-not ($glpiLogs | Select-String "GLPI Cron")) { throw "GLPI Cron nao encontrado nos logs." }
Write-Host "    [OK] GLPI Cron scheduler ativo."
$tzOut = & docker @composeArgs exec -T glpi php bin/console system:check_requirements 2>&1 | Select-String -Pattern "timezone"
if ($tzOut) { Write-Host "    $($tzOut | Out-String)".TrimEnd() }

$agentCid = (& docker @composeArgs ps -q zabbix-agent2 2>$null | Out-String).Trim()
$mailpitCid = (& docker @composeArgs ps -q mailpit 2>$null | Out-String).Trim()
if ($agentCid -or $mailpitCid) {
    Write-Host "==> 9. Validando servicos do profile 'demo'..."
    if ($agentCid) {
        $st = (& docker inspect --format "{{.State.Health.Status}}" $agentCid).Trim()
        if ($st -ne "healthy") { throw "zabbix-agent2 nao esta healthy ($st)." }
        Write-Host "    [OK] zabbix-agent2: $st"
    }
    if ($mailpitCid) {
        $st = (& docker inspect --format "{{.State.Health.Status}}" $mailpitCid).Trim()
        if ($st -ne "healthy") { throw "mailpit nao esta healthy ($st)." }
        $mr = Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 "http://127.0.0.1:${mailpitPort}/readyz"
        Write-Host "    [OK] mailpit: $st (HTTP $($mr.StatusCode) em http://127.0.0.1:${mailpitPort})"
    }
}

$caddyCid = (& docker @composeArgs ps -q caddy 2>$null | Out-String).Trim()
if ($caddyCid) {
    Write-Host "==> 10. Validando profile 'proxy' (Caddy TLS local + headers de seguranca)..."
    $st = (& docker inspect --format "{{.State.Health.Status}}" $caddyCid).Trim()
    if ($st -ne "healthy") { throw "caddy nao esta healthy ($st)." }
    $hdrs = & curl.exe -fsSkI --resolve "grafana.localhost:${proxyHttpsPort}:127.0.0.1" "https://grafana.localhost:${proxyHttpsPort}/api/health" | Out-String
    if ($hdrs -notmatch "Strict-Transport-Security:" -or $hdrs -notmatch "X-Content-Type-Options:\s*nosniff" -or $hdrs -notmatch "X-Frame-Options:\s*SAMEORIGIN") {
        throw "Headers de seguranca esperados nao encontrados na resposta do Caddy."
    }
    Write-Host "    [OK] Caddy HTTPS (:${proxyHttpsPort}) e headers de seguranca verificados."
}

Write-Host "==> Smoke test concluido com sucesso!" -ForegroundColor Green
