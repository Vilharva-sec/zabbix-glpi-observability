#!/usr/bin/env bash
# ==============================================================================
# Backup logico dos bancos MariaDB + named volumes + hash SHA-256 + retencao
# Portavel entre Linux, macOS (BSD find/shasum) e Windows (Git Bash/MSYS2).
# Destino: ./backups/<YYYYMMDD-HHMMSS>/ (ignorado pelo .gitignore)
# Uso: ./scripts/backup.sh [arquivo_env] [projeto_compose]
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"

ENV_FILE="${1:-.env}"
PROJECT="${2:-zabbix-glpi-observability}"

load_env_file "$ENV_FILE"

: "${MYSQL_ROOT_PASSWORD_GLPI:?Defina MYSQL_ROOT_PASSWORD_GLPI no $ENV_FILE}"
: "${MYSQL_ROOT_PASSWORD_ZABBIX:?Defina MYSQL_ROOT_PASSWORD_ZABBIX no $ENV_FILE}"

RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
RETENTION_KEEP="${BACKUP_RETENTION_KEEP:-7}"

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="backups/${TIMESTAMP}"
mkdir -p "$OUT_DIR"

COMPOSE=(docker compose --env-file "$ENV_FILE" -p "$PROJECT")
UTILITY_IMAGE="$(resolve_utility_image "$ENV_FILE")"
HOST_PWD="$(resolve_host_pwd)"

log_step "1. Dump logico do banco GLPI (${MYSQL_DATABASE_GLPI:-glpidb})..."
"${COMPOSE[@]}" exec -T -e MYSQL_PWD="${MYSQL_ROOT_PASSWORD_GLPI}" banco-glpi \
    mariadb-dump --single-transaction --routines --triggers -u root "${MYSQL_DATABASE_GLPI:-glpidb}" \
    | gzip -c > "${OUT_DIR}/glpi.sql.gz"
log_ok "Dump salvo em ${OUT_DIR}/glpi.sql.gz"

log_step "2. Dump logico do banco Zabbix (${MYSQL_DATABASE_ZABBIX:-zabbix})..."
"${COMPOSE[@]}" exec -T -e MYSQL_PWD="${MYSQL_ROOT_PASSWORD_ZABBIX}" banco-zabbix \
    mariadb-dump --single-transaction --routines --triggers -u root "${MYSQL_DATABASE_ZABBIX:-zabbix}" \
    | gzip -c > "${OUT_DIR}/zabbix.sql.gz"
log_ok "Dump salvo em ${OUT_DIR}/zabbix.sql.gz"

log_step "3. Backup dos named volumes (glpi_data, grafana_data, scrutiny_influxdb)..."
for vol in glpi_data grafana_data scrutiny_influxdb; do
    full_vol="${PROJECT}_${vol}"
    if docker volume inspect "$full_vol" >/dev/null 2>&1; then
        MSYS_NO_PATHCONV=1 docker run --rm \
            -v "${full_vol}:/source:ro" \
            -v "${HOST_PWD}/${OUT_DIR}:/backup" \
            "$UTILITY_IMAGE" \
            tar -czf "/backup/${vol}.tar.gz" -C /source .
        log_ok "Volume ${full_vol} salvo em ${OUT_DIR}/${vol}.tar.gz"
    else
        log_warn "Volume ${full_vol} nao encontrado, pulando."
    fi
done

if [ -d "./dados/scrutiny" ] && [ -n "$(ls -A ./dados/scrutiny 2>/dev/null)" ]; then
    tar -czf "${OUT_DIR}/scrutiny-config.tar.gz" -C ./dados/scrutiny .
    log_ok "Config Scrutiny salva em ${OUT_DIR}/scrutiny-config.tar.gz"
fi

log_step "4. Gerando manifesto de integridade (SHA256SUMS)..."
(
    cd "$OUT_DIR"
    generate_sha256sums
)
log_ok "Checksums salvos em ${OUT_DIR}/SHA256SUMS"

log_step "5. Aplicando politica de retencao (manter ultimos ${RETENTION_KEEP} e >= ${RETENTION_DAYS} dias)..."
all_backups=()
while IFS= read -r dir; do
    [ -n "$dir" ] && all_backups+=("$dir")
done < <(
    find backups -maxdepth 1 -mindepth 1 -type d \
        -name '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]' 2>/dev/null \
        | sort -r || true
)

total="${#all_backups[@]}"
removed=0
if [ "$total" -gt "$RETENTION_KEEP" ]; then
    for ((i = RETENTION_KEEP; i < total; i++)); do
        candidate="${all_backups[$i]}"
        # Remove somente se tambem exceder RETENTION_DAYS (dupla protecao)
        if [ -n "$(find "$candidate" -maxdepth 0 -mtime +"$RETENTION_DAYS" 2>/dev/null)" ]; then
            log_warn "Removendo backup expirado: ${candidate}"
            rm -rf -- "$candidate"
            removed=$((removed + 1))
        fi
    done
fi
log_ok "Retencao concluida (backups atuais: $((total - removed)), removidos: ${removed})."

log_step "Backup concluido em: ${OUT_DIR}"
ls -lh "$OUT_DIR"
