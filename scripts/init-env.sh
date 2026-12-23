#!/usr/bin/env bash
# ==============================================================================
# Gera um arquivo .env local a partir de .env.example com senhas fortes aleatorias
# Nunca sobrescreve um .env existente (a menos que --force seja informado).
# Uso: ./scripts/init-env.sh [destino=.env] [--force]
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/common.sh
. "${SCRIPT_DIR}/lib/common.sh"

TARGET="${1:-.env}"
FORCE="${2:-}"

if [ "$TARGET" = "--force" ]; then
    TARGET=".env"
    FORCE="--force"
fi

if [ ! -f ".env.example" ]; then
    log_err "Arquivo '.env.example' nao encontrado no diretorio atual."
    exit 1
fi

if [ -f "$TARGET" ] && [ "$FORCE" != "--force" ]; then
    log_warn "Arquivo '${TARGET}' ja existe. Nenhuma alteracao realizada (use --force para recriar)."
    exit 0
fi

gen_secret() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | head -c 28
    else
        LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 28
    fi
}

ROOT_GLPI="$(gen_secret)"
PASS_GLPI="$(gen_secret)"
ROOT_ZBX="$(gen_secret)"
PASS_ZBX="$(gen_secret)"
PASS_GRAFANA="$(gen_secret)"

log_step "Gerando '${TARGET}' a partir de '.env.example' com senhas aleatorias (28 caracteres)..."

umask 077
awk \
    -v rg="$ROOT_GLPI" \
    -v pg="$PASS_GLPI" \
    -v rz="$ROOT_ZBX" \
    -v pz="$PASS_ZBX" \
    -v gr="$PASS_GRAFANA" '
    /^MYSQL_ROOT_PASSWORD_GLPI=/   { print "MYSQL_ROOT_PASSWORD_GLPI=" rg; next }
    /^MYSQL_PASSWORD_GLPI=/        { print "MYSQL_PASSWORD_GLPI=" pg; next }
    /^MYSQL_ROOT_PASSWORD_ZABBIX=/ { print "MYSQL_ROOT_PASSWORD_ZABBIX=" rz; next }
    /^MYSQL_PASSWORD_ZABBIX=/      { print "MYSQL_PASSWORD_ZABBIX=" pz; next }
    /^GF_SECURITY_ADMIN_PASSWORD=/ { print "GF_SECURITY_ADMIN_PASSWORD=" gr; next }
    /^ZABBIX_API_PASSWORD=/        { print "ZABBIX_API_PASSWORD=zabbix"; next }
    { print }
' .env.example > "$TARGET"

log_ok "Arquivo '${TARGET}' criado com permissao restrita (0600)."
log_warn "ZABBIX_API_PASSWORD foi preenchido com 'zabbix' (padrao de 1a subida do Zabbix)."
log_warn "Apos o primeiro login no Zabbix Web, altere a senha do Admin (ou crie usuario de leitura) e atualize '${TARGET}'."
