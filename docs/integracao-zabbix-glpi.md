# Integração Zabbix 7.0 LTS → GLPI 12 (Abertura Automática de Chamados)

Este guia descreve como conectar o **Zabbix Server 7.0 LTS** à API REST do **GLPI 12** dentro da rede interna `frontend_net`, automatizando abertura, atualização (follow-up) e solução de chamados ITSM a partir de triggers de monitoramento — sem expor credenciais no repositório.

---

## Fluxo de Integração (Ciclo de Vida do Incidente)

```mermaid
sequenceDiagram
    autonumber
    participant Agent as Zabbix Agent 2 / Host
    participant ZbxSrv as Zabbix Server 7.0
    participant Webhook as Media Type (GLPI Webhook)
    participant GLPI as GLPI 12 API REST (/apirest.php)
    participant DB as MariaDB (banco-glpi)

    Agent->>ZbxSrv: Envia métrica anômala (ex.: CPU > 90% ou serviço indisponível)
    ZbxSrv->>ZbxSrv: Dispara Trigger (PROBLEM) e aciona Trigger Action
    ZbxSrv->>Webhook: Executa script JS com parâmetros do evento
    Webhook->>GLPI: GET /initSession (App-Token + Authorization: user_token)
    GLPI-->>Webhook: 200 OK { session_token }
    Webhook->>GLPI: POST /Ticket (título, descrição, urgência mapeada, Session-Token)
    GLPI->>DB: Persiste chamado ITSM
    DB-->>GLPI: ID do Ticket (#42)
    GLPI-->>Webhook: 201 Created { id: 42 }
    Webhook->>GLPI: GET /killSession
    Webhook-->>ZbxSrv: Retorna Event Tags (__zbx_glpi_ticket_id=42)
    ZbxSrv->>ZbxSrv: Vincula link do chamado ao menu do evento

    Note over Agent,DB: Quando o incidente é normalizado (RECOVERY)
    Agent->>ZbxSrv: Métrica retorna ao estado normal
    ZbxSrv->>Webhook: Dispara Recovery com glpi_ticket_id=42
    Webhook->>GLPI: GET /initSession
    GLPI-->>Webhook: 200 OK { session_token }
    Webhook->>GLPI: POST /Ticket/42/ITILSolution (resumo e duração)
    GLPI->>DB: Atualiza chamado para Solucionado
    GLPI-->>Webhook: 201 Created
    Webhook->>GLPI: GET /killSession
```

---

## Mapeamento de Severidade (Zabbix → Urgência/Prioridade GLPI)

| Severidade no Zabbix (`EVENT.NSEVERITY`) | Nome Zabbix | Urgência / Prioridade no GLPI |
| :---: | :--- | :---: |
| `0` | Not classified | `1` (Muito baixa) |
| `1` | Information | `2` (Baixa) |
| `2` | Warning | `3` (Média) |
| `3` | Average | `3` (Média) |
| `4` | High | `4` (Alta) |
| `5` | Disaster | `5` (Muito alta) |

---

## Passo 1 — Habilitar API REST e Tokens no GLPI 12

1. Acesse o GLPI (`http://127.0.0.1:8080` ou `https://glpi.localhost` com o profile `proxy`).
2. Vá em **Configurar > Geral > API**:
   * **Habilitar API Rest:** `Sim`
   * **Habilitar acesso com token externo:** `Sim`
   * Clique em **Salvar**.
3. Crie um **Cliente de API** dedicado para o Zabbix:
   * Em **Configurar > Geral > API**, clique em **Adicionar cliente de API**.
   * **Nome:** `Zabbix Observability Webhook`
   * **Ativo:** `Sim`
   * **Faixa de IPv4:** restrinja à sub-rede Docker da `frontend_net` (ou deixe vazio apenas em laboratório local).
   * **Token da aplicação (`App-Token`):** marque *Regenerar*, salve e copie o valor gerado.
4. Crie um usuário técnico dedicado (princípio do menor privilégio) ou obtenha o `User-Token`:
   * Vá em **Administração > Usuários** e crie o usuário `svc-zabbix-webhook` com perfil restrito para abertura e acompanhamento de chamados.
   * Na aba **Configurações** (ou **API**) desse usuário, gere o **Token de API (`user_token`)** e salve.

> **Segurança:** nunca versionar `App-Token` ou `User-Token` em arquivos Git. Configure-os exclusivamente na interface do Zabbix após importar o template.

---

## Passo 2 — Importar o Media Type no Zabbix 7.0

1. Acesse o Zabbix Web (`http://127.0.0.1:8082` ou `https://zabbix.localhost`).
2. Navegue até **Alerts > Media types** e clique em **Import**.
3. Selecione o arquivo [`config/zabbix/mediatype-glpi-webhook.yaml`](../config/zabbix/mediatype-glpi-webhook.yaml) e confirme a importação.
4. Abra o Media Type recém-criado (**GLPI ITSM Webhook**) e ajuste os parâmetros:
   * `glpi_url`: `http://glpi/apirest.php` *(comunicação interna direta via `frontend_net` — sem passar pelo host)*.
   * `glpi_public_url`: `http://127.0.0.1:8080` *(ou `https://glpi.localhost` com o profile `proxy` — usada para gerar o link clicável do chamado no menu de eventos do Zabbix Web)*.
   * `glpi_app_token`: cole o `App-Token` gerado no Passo 1.
   * `glpi_user_token`: cole o `User-Token` do usuário `svc-zabbix-webhook`.
   * `glpi_entity_id`: ID da entidade destino no GLPI (padrão `0` = entidade raiz).
   * `glpi_itilcategories_id`: ID opcional da categoria ITIL (deixe `0` para não atribuir categoria fixa).
5. Salve e clique em **Test** no Media Type preenchendo valores simulados (`event_source=0`, `event_value=1`, `event_update_status=0`, `event_nseverity=4`, `alert_subject=[Teste] Integracao Zabbix-GLPI`, `alert_message=Validacao de webhook`).
6. Confirme no GLPI que o chamado de teste foi aberto e que o Zabbix retornou `tags.__zbx_glpi_ticket_id`.

---

## Passo 3 — Configurar Usuário e Trigger Action no Zabbix

1. Em **Users > Users**, associe a mídia **GLPI ITSM Webhook** ao usuário/grupo responsável (campo *Send to* pode receber um identificador simbólico como `glpi-itsm`, pois o destino é definido por `glpi_url`).
2. Em **Alerts > Actions > Trigger actions**, crie uma ação (ex.: `Abrir chamado no GLPI para incidentes >= High`):
   * **Conditions:** `Trigger severity >= High` (ou o limiar desejado).
   * **Operations:** enviar mensagem ao usuário/grupo usando **Send only to: GLPI ITSM Webhook**.
   * **Recovery operations:** enviar mensagem de recuperação usando **GLPI ITSM Webhook** (fecha/soluciona automaticamente o chamado usando a tag `__zbx_glpi_ticket_id`).
   * **Update operations:** enviar atualizações (acknowledge/comentários) para registrar follow-ups no chamado.

---

## Passo 4 — Testando Alertas por E-mail com o Profile `demo` (Mailpit)

Para validar alertas por e-mail em paralelo sem usar um servidor SMTP real:

1. Suba o stack com o profile `demo`:
   ```bash
   docker compose --profile demo up -d
   # ou: make up-demo
   ```
2. No Zabbix Web (**Alerts > Media types > Email**), configure:
   * **SMTP server:** `mailpit`
   * **SMTP server port:** `1025`
   * **SMTP helo:** `zabbix.local`
   * **SMTP email:** `zabbix-alerts@observability.local`
   * **Connection security:** `None` (apenas laboratório local; o Mailpit não sai da `frontend_net`)
3. Envie um alerta de teste e visualize a caixa de entrada simulada em `http://127.0.0.1:8025` (ou `https://mailpit.localhost` com o profile `proxy`).
