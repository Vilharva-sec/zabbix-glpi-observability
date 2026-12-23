#!/usr/bin/env bash
# ==============================================================================
# Restauracao controlada de backups (MariaDB + named volumes) com checagem SHA-256
# Uso: ./scripts/restore.sh <diretorio_backup> [arquivo_env] [projeto_compose] [--yes]
# Exemplo: ./scripts/restore.sh backups/20261222-180000 .env zabbix-glpi-observability
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"

if [ "$#" -lt 1 ]; then
    log_err "Uso: $0 <diretorio_backup> [arquivo_env] [projeto_compose] [--yes]"
    exit 1
fi

BACKUP_DIR="$1"
ENV_FILE="${2:-.env}"
PROJECT="${3:-zabbix-glpi-observability}"
AUTO_YES="${4:-}"

if [ "$ENV_FILE" = "--yes" ]; then
    AUTO_YES="--yes"
    ENV_FILE=".env"
    PROJECT="zabbix-glpi-observability"
elif [ "$PROJECT" = "--yes" ]; then
    AUTO_YES="--yes"
    PROJECT="zabbix-glpi-observability"
fi

if [ ! -d "$BACKUP_DIR" ]; then
    log_err "Diretorio de backup '${BACKUP_DIR}' nao encontrado."
    exit 1
fi

if [ ! -f "${BACKUP_DIR}/SHA256SUMS" ]; then
    log_err "Manifesto '${BACKUP_DIR}/SHA256SUMS' ausente. Abortando por seguranca."
    exit 1
fi

load_env_file "$ENV_FILE"

: "${MYSQL_ROOT_PASSWORD_GLPI:?Defina MYSQL_ROOT_PASSWORD_GLPI no $ENV_FILE}"
: "${MYSQL_ROOT_PASSWORD_ZABBIX:?Defina MYSQL_ROOT_PASSWORD_ZABBIX no $ENV_FILE}"

log_step "1. Validando integridade dos arquivos via SHA256SUMS..."
(
    cd "$BACKUP_DIR"
    verify_sha256sums
)
log_ok "Todos os checksums SHA-256 estao integros."

if [ "$AUTO_YES" != "--yes" ]; then
    printf '\nATENCAO: Esta operacao sobrescrevera os bancos (GLPI e Zabbix) e os volumes\n'
    printf '         do projeto "%s" usando o backup "%s".\n' "$PROJECT" "$BACKUP_DIR"
    read -r -p "Deseja continuar? Digite 'RESTAURAR' para confirmar: " confirm
    if [ "$confirm" != "RESTAURAR" ]; then
        echo "Operacao cancelada pelo usuario."
        exit 0
    fi
fi

COMPOSE=(docker compose --env-file "$ENV_FILE" -p "$PROJECT")
UTILITY_IMAGE="$(resolve_utility_image "$ENV_FILE")"
HOST_PWD="$(resolve_host_pwd)"
ABS_BACKUP_DIR="$(cd "$BACKUP_DIR" && resolve_host_pwd)"

log_step "2. Parando servicos de aplicacao (mantendo bancos ativos)..."
"${COMPOSE[@]}" stop glpi zabbix-web zabbix-server grafana scrutiny || true
"${COMPOSE[@]}" up -d banco-glpi banco-zabbix

log_step "3. Aguardando bancos MariaDB ficarem saudaveis (timeout 90s)..."
for db in banco-glpi banco-zabbix; do
    db_healthy=false
    for _ in $(seq 1 45); do
        cid="$("${COMPOSE[@]}" ps -q "$db")"
        status="$(docker inspect --format '{{.State.Health.Status}}' "$cid" 2>/dev/null || echo "starting")"
        if [ "$status" = "healthy" ]; then
            log_ok "${db}: healthy"
            db_healthy=true
            break
        fi
        sleep 2
    done
    if [ "$db_healthy" != "true" ]; then
        log_err "Timeout aguardando '${db}' ficar healthy. Abortando restauracao."
        exit 1
    fi
done

if [ -f "${BACKUP_DIR}/glpi.sql.gz" ]; then
    log_step "4. Restaurando banco GLPI (${MYSQL_DATABASE_GLPI:-glpidb})..."
    gzip -dc "${BACKUP_DIR}/glpi.sql.gz" \
        | "${COMPOSE[@]}" exec -T -e MYSQL_PWD="${MYSQL_ROOT_PASSWORD_GLPI}" banco-glpi \
            mariadb -u root "${MYSQL_DATABASE_GLPI:-glpidb}"
    log_ok "Banco GLPI restaurado."
fi

if [ -f "${BACKUP_DIR}/zabbix.sql.gz" ]; then
    log_step "5. Restaurando banco Zabbix (${MYSQL_DATABASE_ZABBIX:-zabbix})..."
    gzip -dc "${BACKUP_DIR}/zabbix.sql.gz" \
        | "${COMPOSE[@]}" exec -T -e MYSQL_PWD="${MYSQL_ROOT_PASSWORD_ZABBIX}" banco-zabbix \
            mariadb -u root "${MYSQL_DATABASE_ZABBIX:-zabbix}"
    log_ok "Banco Zabbix restaurado."
fi

log_step "6. Restaurando named volumes..."
for vol in glpi_data grafana_data scrutiny_influxdb; do
    archive="${BACKUP_DIR}/${vol}.tar.gz"
    if [ -f "$archive" ]; then
        full_vol="${PROJECT}_${vol}"
        docker volume create \
            --label "com.docker.compose.project=${PROJECT}" \
            --label "com.docker.compose.volume=${vol}" \
            "$full_vol" >/dev/null
        MSYS_NO_PATHCONV=1 docker run --rm \
            -v "${full_vol}:/target" \
            -v "${ABS_BACKUP_DIR}:/backup:ro" \
            "$UTILITY_IMAGE" \
            sh -c "find /target -mindepth 1 -delete && tar -xzf /backup/${vol}.tar.gz -C /target"
        log_ok "Volume ${full_vol} restaurado."
    fi
done

if [ -f "${BACKUP_DIR}/scrutiny-config.tar.gz" ]; then
    mkdir -p "${HOST_PWD}/dados/scrutiny"
    tar -xzf "${BACKUP_DIR}/scrutiny-config.tar.gz" -C ./dados/scrutiny
    log_ok "Config Scrutiny restaurada em ./dados/scrutiny"
fi

log_step "7. Subindo servicos do stack..."
"${COMPOSE[@]}" up -d --wait --wait-timeout 180
log_ok "Restauracao concluida! Execute './scripts/smoke-test.sh' para validar o ambiente."
