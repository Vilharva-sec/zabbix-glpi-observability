# Screenshots do Stack (`docs/images/`)

Este diretório reserva espaço para capturas de tela reais do ambiente rodando em laboratório.

## Checklist de Sanitização Antes de Adicionar Imagens

Antes de versionar qualquer captura de tela em repositório público:
- Certifique-se de que nenhum IP real, domínio interno, e-mail pessoal ou token de API apareça na imagem.
- Prefira URLs locais (`127.0.0.1` ou `*.localhost` via Caddy) e hosts de demonstração (`Zabbix server`, `zabbix-stack-demo`).

## Nomes Esperados no `README.md`

| Arquivo | Conteúdo sugerido |
| :--- | :--- |
| `grafana-dashboard.png` | Dashboard provisionado **Zabbix Stack — Visao Geral** exibindo problemas e métricas |
| `zabbix-monitoring.png` | Zabbix 7.0 LTS exibindo hosts monitorados (`Zabbix server` + `zabbix-stack-demo`) |
| `glpi-ticket-zabbix.png` | Chamado ITSM aberto automaticamente no GLPI 12 pelo webhook do Zabbix |
| `scrutiny-dashboard.png` | Interface web do Scrutiny exibindo status S.M.A.R.T. |
| `mailpit-alerts.png` | Caixa de entrada local do Mailpit com alertas disparados pelo Zabbix (profile `demo`) |
