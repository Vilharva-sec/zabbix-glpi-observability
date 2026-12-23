#!/usr/bin/env bash
# ==============================================================================
# Biblioteca comum para os scripts operacionais de zabbix-glpi-observability
# Centraliza logging, carregamento seguro de .env, SHA-256 portavel e deteccao
# dinamica da imagem utilitaria (evitando drift quando Dependabot atualiza tags).
# ==============================================================================

log_step() { printf '\n==> %s\n' "$*"; }
log_ok()   { printf '    [OK] %s\n' "$*"; }
log_warn() { printf '    [AVISO] %s\n' "$*" >&2; }
log_err()  { printf '    [ERRO] %s\n' "$*" >&2; }

# Carrega variaveis de um arquivo .env validando sua existencia
load_env_file() {
    local env_file="$1"
    if [ ! -f "$env_file" ]; then
        log_err "Arquivo de ambiente '${env_file}' nao encontrado."
        log_err "Crie-o com './scripts/init-env.sh' (ou 'cp .env.example .env') e tente novamente."
        exit 1
    fi
    set -a
    # shellcheck source=/dev/null
    . "$env_file"
    set +a
}

# Retorna caminho do diretorio atual no formato aceito pelo Docker daemon (Linux/macOS/Git Bash)
resolve_host_pwd() {
    pwd -W 2>/dev/null || pwd
}

# Descobre dinamicamente a imagem MariaDB definida no docker-compose.yml (evita tag hardcoded)
resolve_utility_image() {
    local env_file="$1"
    local img=""
    img="$(docker compose --env-file "$env_file" config --images 2>/dev/null | grep '^mariadb:' | head -n 1 || true)"
    if [ -n "$img" ]; then
        printf '%s\n' "$img"
    else
        printf 'mariadb:10.11.20\n'
    fi
}

# Gera arquivo SHA256SUMS para todos os *.gz do diretorio atual (GNU sha256sum ou BSD shasum)
generate_sha256sums() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum -- *.gz > SHA256SUMS
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 -- *.gz > SHA256SUMS
    else
        log_err "Nem 'sha256sum' nem 'shasum' foi encontrado no PATH."
        exit 1
    fi
}

# Valida integridade de SHA256SUMS no diretorio atual
verify_sha256sums() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum -c SHA256SUMS
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 -c SHA256SUMS
    else
        log_err "Nem 'sha256sum' nem 'shasum' foi encontrado no PATH."
        exit 1
    fi
}
