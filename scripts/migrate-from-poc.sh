#!/usr/bin/env bash
# ==============================================================================
# Auxiliar de migracao da versao antiga (bind mounts + Zabbix 6.4) para a nova
# - Cria backup de seguranca de ./dados/banco-zabbix em ./backups/
# - Copia ./dados/grafana -> named volume <project>_grafana_data ajustando UID 472:472
# - Nao apaga nenhum diretorio antigo
# Uso: ./scripts/migrate-from-poc.sh [projeto_compose] [arquivo_env]
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"

PROJECT="${1:-zabbix-glpi-observability}"
ENV_FILE="${2:-.env.example}"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="backups/pre-migration-${TIMESTAMP}"
UTILITY_IMAGE="$(resolve_utility_image "$ENV_FILE")"

mkdir -p "$BACKUP_DIR"

if [ -d "./dados/banco-zabbix" ]; then
    log_step "Fazendo copia de seguranca de ./dados/banco-zabbix em ${BACKUP_DIR}/banco-zabbix.tar.gz..."
    tar -czf "${BACKUP_DIR}/banco-zabbix.tar.gz" -C ./dados banco-zabbix
    log_ok "Copia de seguranca criada."
else
    log_warn "./dados/banco-zabbix nao encontrado (instalacao nova ou dados em outro caminho)."
fi

if [ -d "./dados/grafana" ] && [ -n "$(ls -A ./dados/grafana 2>/dev/null)" ]; then
    target_vol="${PROJECT}_grafana_data"
    HOST_PWD="$(resolve_host_pwd)"
    log_step "Migrando ./dados/grafana para named volume '${target_vol}' (UID 472:472)..."
    docker volume create \
        --label "com.docker.compose.project=${PROJECT}" \
        --label "com.docker.compose.volume=grafana_data" \
        "$target_vol" >/dev/null
    MSYS_NO_PATHCONV=1 docker run --rm \
        -v "${HOST_PWD}/dados/grafana:/src:ro" \
        -v "${target_vol}:/dst" \
        "$UTILITY_IMAGE" \
        sh -c 'cp -a /src/. /dst/ && chown -R 472:472 /dst'
    log_ok "Migracao do Grafana concluida (./dados/grafana original preservado)."
else
    log_warn "./dados/grafana ausente ou vazio; nada a migrar para grafana_data."
fi

log_step "Pronto! Atualize seu .env com as variaveis do .env.example e execute: docker compose up -d"
echo "    O Zabbix Server 7.0 LTS atualizara automaticamente o schema do banco 6.4 -> 7.0."
