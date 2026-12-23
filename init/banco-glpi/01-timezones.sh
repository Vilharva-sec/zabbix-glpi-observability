#!/bin/bash
# Carrega tabelas de fuso horario no MariaDB na primeira inicializacao
# e concede permissao de leitura ao usuario do GLPI (elimina alerta de timezone).
# Executa em subshell para nao alterar opcoes do shell quando sourced pelo entrypoint.
(
    set -euo pipefail
    echo "[init-glpi-tz] Carregando tabelas de timezone no MariaDB..."
    mariadb-tzinfo-to-sql /usr/share/zoneinfo 2>/dev/null \
        | mariadb --protocol=socket -u root -p"${MYSQL_ROOT_PASSWORD}" mysql
    mariadb --protocol=socket -u root -p"${MYSQL_ROOT_PASSWORD}" \
        -e "GRANT SELECT ON mysql.time_zone_name TO '${MYSQL_USER}'@'%'; FLUSH PRIVILEGES;"
    echo "[init-glpi-tz] Timezones carregados e permissao concedida para '${MYSQL_USER}'."
)
