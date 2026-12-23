# ==============================================================================
# stack.ps1 — CLI operacional para Windows PowerShell (equivalente ao Makefile)
# Execute sem alterar a politica global do Windows:
#   powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 help
# ==============================================================================
param(
    [Parameter(Position = 0)]
    [ValidateSet("help", "init", "validate", "pull", "up", "up-demo", "up-proxy", "up-full", "down", "restart", "ps", "logs", "smoke", "backup", "restore", "audit")]
    [string]$Action = "help",

    [string]$EnvFile = ".env",
    [string]$Project = "zabbix-glpi-observability",
    [string]$Service = "",
    [string]$BackupDir = "",
    [switch]$Force
)

$ErrorActionPreference = "Stop"

function New-RandomPassword([int]$Length = 28) {
    $chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
    $bytes = New-Object byte[] $Length
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

function ConvertTo-GitBashPath([string]$WinPath) {
    $p = $WinPath -replace '\\', '/'
    if ($p -match '^([A-Za-z]):(.*)$') {
        return '/' + $Matches[1].ToLower() + $Matches[2]
    }
    return $p
}

function Invoke-GitBash([string]$Command) {
    $bash = "C:\Program Files\Git\bin\bash.exe"
    if (-not (Test-Path $bash)) {
        throw "Git Bash nao encontrado em '$bash'. Instale o Git for Windows ou execute no WSL2/Linux."
    }
    & $bash -lc $Command
    if ($LASTEXITCODE -ne 0) { throw "Comando no Git Bash falhou (exit $LASTEXITCODE)." }
}

function Show-Help {
    Write-Host ""
    Write-Host "zabbix-glpi-observability — CLI PowerShell" -ForegroundColor Cyan
    Write-Host "Uso: powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 <comando> [opcoes]"
    Write-Host ""
    @(
        @("init",     "Gera .env a partir de .env.example com senhas fortes aleatorias (-Force para recriar)"),
        @("validate", "Valida docker-compose.yml (base, Linux, demo, proxy) e Caddyfile"),
        @("pull",     "Baixa todas as imagens fixadas (base + demo + proxy)"),
        @("up",       "Sobe o stack principal (GLPI + Zabbix + Grafana + Scrutiny)"),
        @("up-demo",  "Sobe o stack principal + profile demo (zabbix-agent2 + mailpit)"),
        @("up-proxy", "Sobe o stack principal + profile proxy (Caddy TLS local)"),
        @("up-full",  "Sobe o stack completo (base + demo + proxy)"),
        @("down",     "Para e remove containers (preserva volumes e ./dados)"),
        @("restart",  "Reinicia os servicos ativos"),
        @("ps",       "Mostra status, healthchecks e portas dos containers"),
        @("logs",     "Acompanha logs em tempo real (use -Service glpi para filtrar)"),
        @("smoke",    "Executa o smoke test end-to-end (scripts\smoke-test.ps1)"),
        @("backup",   "Executa backup MariaDB + named volumes + SHA-256 + retencao (via Git Bash)"),
        @("restore",  "Restaura backup validando SHA-256 (ex.: -BackupDir backups/20261222-180000)"),
        @("audit",    "Roda auditoria local via Docker (ShellCheck, yamllint, Gitleaks, Trivy)")
    ) | ForEach-Object {
        Write-Host ("  {0,-12} {1}" -f $_[0], $_[1])
    }
    Write-Host ""
}

$composeBase = @("compose", "--env-file", $EnvFile, "-p", $Project)

switch ($Action) {
    "help" { Show-Help }

    "init" {
        if (-not (Test-Path ".env.example")) { throw "Arquivo .env.example nao encontrado." }
        if ((Test-Path $EnvFile) -and (-not $Force)) {
            Write-Host "[AVISO] '$EnvFile' ja existe. Use -Force para sobrescrever." -ForegroundColor Yellow
            exit 0
        }
        $lines = Get-Content ".env.example" | ForEach-Object {
            if ($_ -match '^MYSQL_ROOT_PASSWORD_GLPI=')   { "MYSQL_ROOT_PASSWORD_GLPI=" + (New-RandomPassword) }
            elseif ($_ -match '^MYSQL_PASSWORD_GLPI=')    { "MYSQL_PASSWORD_GLPI=" + (New-RandomPassword) }
            elseif ($_ -match '^MYSQL_ROOT_PASSWORD_ZABBIX=') { "MYSQL_ROOT_PASSWORD_ZABBIX=" + (New-RandomPassword) }
            elseif ($_ -match '^MYSQL_PASSWORD_ZABBIX=')  { "MYSQL_PASSWORD_ZABBIX=" + (New-RandomPassword) }
            elseif ($_ -match '^GF_SECURITY_ADMIN_PASSWORD=') { "GF_SECURITY_ADMIN_PASSWORD=" + (New-RandomPassword) }
            elseif ($_ -match '^ZABBIX_API_PASSWORD=')    { "ZABBIX_API_PASSWORD=zabbix" }
            else { $_ }
        }
        $targetPath = if ([System.IO.Path]::IsPathRooted($EnvFile)) { $EnvFile } else { Join-Path (Get-Location) $EnvFile }
        [System.IO.File]::WriteAllText($targetPath, (($lines -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
        Write-Host "[OK] Arquivo '$EnvFile' gerado com senhas fortes aleatorias (28 caracteres)." -ForegroundColor Green
        Write-Host "[AVISO] ZABBIX_API_PASSWORD foi definido como 'zabbix' para o 1o boot; altere no Zabbix Web apos o login inicial." -ForegroundColor Yellow
    }

    "validate" {
        Write-Host "==> Validando Docker Compose (base, Linux, demo, proxy)..."
        & docker compose --env-file .env.example config --quiet
        if ($LASTEXITCODE -ne 0) { throw "Falha na validacao base." }
        & docker compose -f docker-compose.yml -f docker-compose.linux.yml --env-file .env.example config --quiet
        if ($LASTEXITCODE -ne 0) { throw "Falha na validacao docker-compose.linux.yml." }
        & docker compose --profile demo --profile proxy --env-file .env.example config --quiet
        if ($LASTEXITCODE -ne 0) { throw "Falha na validacao dos profiles demo/proxy." }
        Write-Host "==> Validando JSON do dashboard Grafana..."
        Get-Content -Raw "config\grafana\dashboards\zabbix-stack-overview.json" | ConvertFrom-Json | Out-Null
        Write-Host "==> Validando Caddyfile..."
        $caddyPath = (Resolve-Path "config\caddy\Caddyfile").Path
        & docker run --rm -v "${caddyPath}:/etc/caddy/Caddyfile:ro" caddy:2.11.9-alpine caddy validate --config /etc/caddy/Caddyfile
        if ($LASTEXITCODE -ne 0) { throw "Caddyfile invalido." }
        Write-Host "[OK] Todas as validacoes passaram." -ForegroundColor Green
    }

    "pull"     { & docker @composeBase --profile demo --profile proxy pull }
    "up"       { & docker @composeBase up -d }
    "up-demo"  { & docker @composeBase --profile demo up -d }
    "up-proxy" { & docker @composeBase --profile proxy up -d }
    "up-full"  { & docker @composeBase --profile demo --profile proxy up -d }
    "down"     { & docker @composeBase --profile demo --profile proxy down }
    "restart"  { & docker @composeBase restart }
    "ps"       { & docker @composeBase --profile demo --profile proxy ps }

    "logs" {
        $argsList = $composeBase + @("--profile", "demo", "--profile", "proxy", "logs", "-f", "--tail=100")
        if ($Service) { $argsList += $Service }
        & docker @argsList
    }

    "smoke" {
        & powershell -ExecutionPolicy Bypass -File ".\scripts\smoke-test.ps1" -EnvFile $EnvFile -Project $Project
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    }

    "backup" {
        $repoPosix = ConvertTo-GitBashPath (Get-Location).Path
        Invoke-GitBash "cd '$repoPosix' && ./scripts/backup.sh '$EnvFile' '$Project'"
    }

    "restore" {
        if (-not $BackupDir) { throw "Informe -BackupDir (ex.: -BackupDir backups/20261222-180000)." }
        $repoPosix = ConvertTo-GitBashPath (Get-Location).Path
        $bkPosix = ConvertTo-GitBashPath $BackupDir
        Invoke-GitBash "cd '$repoPosix' && ./scripts/restore.sh '$bkPosix' '$EnvFile' '$Project'"
    }

    "audit" {
        $repo = (Get-Location).Path
        Write-Host "==> 1. ShellCheck (via Docker)..." -ForegroundColor Cyan
        & docker run --rm -v "${repo}:/mnt:ro" -w /mnt koalaman/shellcheck:stable -x init/banco-glpi/01-timezones.sh scripts/lib/common.sh scripts/init-env.sh scripts/backup.sh scripts/migrate-from-poc.sh scripts/restore.sh scripts/smoke-test.sh
        if ($LASTEXITCODE -ne 0) { throw "ShellCheck reportou problemas." }

        Write-Host "==> 2. yamllint (via Docker)..." -ForegroundColor Cyan
        & docker run --rm -v "${repo}:/data:ro" cytopia/yamllint:latest -c /data/.yamllint.yml /data
        if ($LASTEXITCODE -ne 0) { throw "yamllint reportou problemas." }

        Write-Host "==> 3. Gitleaks — historico Git + working tree (via Docker)..." -ForegroundColor Cyan
        & docker run --rm -v "${repo}:/path:ro" zricethezav/gitleaks:latest git /path --redact
        if ($LASTEXITCODE -ne 0) { throw "Gitleaks (git) encontrou possiveis segredos no historico!" }
        & docker run --rm -v "${repo}:/path:ro" zricethezav/gitleaks:latest dir /path --config /path/.gitleaks.toml --redact
        if ($LASTEXITCODE -ne 0) { throw "Gitleaks (dir) encontrou possiveis segredos em arquivos do repositorio!" }

        Write-Host "==> 4. Trivy Config (via Docker)..." -ForegroundColor Cyan
        & docker run --rm -v "${repo}:/repo:ro" aquasec/trivy:latest config --severity HIGH,CRITICAL --exit-code 1 /repo
        if ($LASTEXITCODE -ne 0) { throw "Trivy Config reportou misconfigurations HIGH/CRITICAL." }

        Write-Host "[OK] Auditoria DevSecOps local concluida sem pendencias!" -ForegroundColor Green
    }
}
