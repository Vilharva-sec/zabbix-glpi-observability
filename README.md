# zabbix-glpi-observability

[![CI — Validate, Lint & Security](https://github.com/Vilharva-sec/zabbix-glpi-observability/actions/workflows/ci.yml/badge.svg)](https://github.com/Vilharva-sec/zabbix-glpi-observability/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Security Policy](https://img.shields.io/badge/Security-Hardened-brightgreen.svg)](SECURITY.md)
[![Docker Compose](https://img.shields.io/badge/Docker%20Compose-v2-2496ED.svg?logo=docker&logoColor=white)](docker-compose.yml)
[![Zabbix](https://img.shields.io/badge/Zabbix-7.0%20LTS-D40000.svg)](docker-compose.yml)
[![GLPI](https://img.shields.io/badge/GLPI-12.0.3-FEC95C.svg)](docker-compose.yml)
[![Grafana](https://img.shields.io/badge/Grafana-13.4.1-F46800.svg)](docker-compose.yml)

Stack de observabilidade e ITSM **Observability as Code** com hardening DevSecOps em **Docker Compose**, integrando monitoramento de infraestrutura (**Zabbix 7.0 LTS**), gestão de ativos e chamados (**GLPI 12**), dashboards pré-provisionados (**Grafana 13** + plugin Zabbix), saúde S.M.A.R.T. de discos (**Scrutiny**), laboratório de alertas (**profile `demo`** com Zabbix Agent 2 + Mailpit) e reverse proxy TLS opcional (**profile `proxy`** com Caddy).

> **Quer aprender cada conceito aplicado neste projeto?** Leia o guia didático **[`docs/guia-estudo-arquitetura.md`](docs/guia-estudo-arquitetura.md)** explicando segmentação de redes, Linux capabilities, Observability as Code, Caddy TLS, SHA-256 e CI/CD.

---

## Início Rápido (3 Passos no seu PC)

### Pré-requisitos
* **Docker Desktop** (Windows/macOS) ou **Docker Engine 24+ com Compose v2** (Linux)
* Portas `3000`, `8080`, `8081`, `8082` e `10051` livres em `127.0.0.1` *(ou ajustadas no `.env`)*

### Opção A — Windows (PowerShell, sem precisar instalar `make`)

Use a CLI [`scripts/stack.ps1`](scripts/stack.ps1) (com `-ExecutionPolicy Bypass` para rodar sem alterar a política do sistema):

```powershell
# 1. Gerar .env automaticamente com senhas fortes aleatorias (28 caracteres)
powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 init

# 2. Subir o stack completo (base + zabbix-agent2 + mailpit + caddy HTTPS)
#    (ou use "up" apenas para o stack principal, ou "up-demo" para base + demo)
powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 up-full

# 3. Validar tudo de ponta a ponta (saude, redes, APIs, Grafana, Caddy)
powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 smoke
```

### Opção B — Linux / macOS / WSL2 (`make` ou scripts Bash)

```bash
# 1. Gerar .env automaticamente com senhas fortes aleatorias (permissao 0600)
make init-env          # ou: ./scripts/init-env.sh

# 2. Subir o stack completo (ou: make up / make up-demo / make up-linux)
make up-full           # ou: docker compose --profile demo --profile proxy up -d

# 3. Validar tudo de ponta a ponta
make smoke             # ou: ./scripts/smoke-test.sh
```

> **Sem scripts auxiliares (Docker Compose puro):** `cp .env.example .env`, edite as 6 senhas obrigatórias e execute `docker compose up -d`.

---

## Comandos do Dia a Dia (Windows vs. Linux)

| Ação | Windows (PowerShell) | Linux / macOS / WSL2 (`Makefile`) |
| :--- | :--- | :--- |
| Gerar `.env` seguro | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 init` | `make init-env` |
| Validar Compose + JSON + Caddy | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 validate` | `make validate` |
| Subir stack principal | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 up` | `make up` |
| Subir com `demo` (Agent2 + Mailpit) | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 up-demo` | `make up-demo` |
| Subir com `proxy` (Caddy HTTPS) | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 up-proxy` | `make up-proxy` |
| Subir com S.M.A.R.T. físico (Linux) | *(exclusivo Linux físico)* | `make up-linux` |
| Ver status e healthchecks | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 ps` | `make ps` |
| Acompanhar logs (`glpi`, etc.) | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 logs -Service glpi` | `make logs SERVICE=glpi` |
| Rodar smoke test end-to-end | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 smoke` | `make smoke` |
| Fazer backup + SHA-256 + retenção | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 backup` | `make backup` |
| Restaurar backup verificado | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 restore -BackupDir backups/<ts>` | `make restore BACKUP_DIR=backups/<ts>` |
| Auditoria DevSecOps local (Docker) | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 audit` | `make audit` |
| Parar containers (mantém dados) | `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 down` | `make down` |

---

## Arquitetura da Solução

O ambiente segmenta os serviços em **duas redes**:
* **`frontend_net`** (`bridge`): apresentação, coleta de agentes, webhooks, proxy reverso e saída controlada.
* **`backend_net`** (`bridge`, `internal: true`): zona isolada sem acesso externo dedicada exclusivamente aos bancos **MariaDB 10.11 LTS** (`banco-glpi` e `banco-zabbix`).

Todas as portas expostas vinculam em **`127.0.0.1`** por padrão, com `no-new-privileges:true`, `cap_drop: [ALL]` (com `cap_add` mínimo), limites explícitos de CPU/RAM e rotação de logs (`10m` × 3).

```mermaid
flowchart LR
    User["Administrador / Operador"]
    Proxy["Caddy Reverse Proxy\n(profile: proxy | TLS local)\n127.0.0.1:80 / :443"]

    subgraph FRONT["frontend_net (bridge)"]
        GLPI["GLPI 12\n127.0.0.1:8080"]
        ZbxWeb["Zabbix Web 7.0\n127.0.0.1:8082"]
        ZbxSrv["Zabbix Server 7.0 LTS\n127.0.0.1:10051"]
        Grafana["Grafana 13\n127.0.0.1:3000"]
        Scrutiny["Scrutiny S.M.A.R.T.\n127.0.0.1:8081"]
        Agent["Zabbix Agent 2\n(profile: demo)"]
        Mailpit["Mailpit SMTP/UI\n(profile: demo)\n127.0.0.1:8025"]
    end

    subgraph BACK["backend_net (internal: true — sem acesso externo)"]
        DB_GLPI[("MariaDB 10.11\nbanco-glpi + TZ")]
        DB_ZBX[("MariaDB 10.11\nbanco-zabbix utf8mb4_bin")]
    end

    User -. "HTTPS (*.localhost)" .-> Proxy
    Proxy --> GLPI
    Proxy --> ZbxWeb
    Proxy --> Grafana
    Proxy --> Scrutiny
    Proxy --> Mailpit

    User -->|"Direto (127.0.0.1)"| GLPI
    User -->|"Direto (127.0.0.1)"| ZbxWeb
    User -->|"Direto (127.0.0.1)"| Grafana
    User -->|"Direto (127.0.0.1)"| Scrutiny

    GLPI --> DB_GLPI
    ZbxWeb --> DB_ZBX
    ZbxSrv --> DB_ZBX
    ZbxWeb --> ZbxSrv
    Grafana -- "Plugin Zabbix 6.13.0\n+ Dashboard JSON" --> ZbxWeb
    ZbxSrv -. "Webhook REST API\n(mediatype-glpi-webhook.yaml)" .-> GLPI
    Agent --> ZbxSrv
    ZbxSrv -. "SMTP :1025" .-> Mailpit
```

### Serviços, Imagens Fixadas e Limites

Todas as imagens utilizam **tags exatas** (sem `:latest` ou `:master-*`) verificadas nos registries oficiais:

| Serviço | Imagem Fixada | Profile | Porta Host (`127.0.0.1`) | Rede(s) | Limites (CPU / RAM) |
| :--- | :--- | :---: | :---: | :--- | :---: |
| **Banco GLPI** | `mariadb:10.11.20` | padrão | — | `backend_net` | `1.0` / `1G` |
| **GLPI** | `glpi/glpi:12.0.3` | padrão | `8080` | `frontend_net`, `backend_net` | `1.0` / `1G` |
| **Banco Zabbix** | `mariadb:10.11.20` | padrão | — | `backend_net` | `1.5` / `1536M` |
| **Zabbix Server** | `zabbix/zabbix-server-mysql:ubuntu-7.0.33` | padrão | `10051` | `frontend_net`, `backend_net` | `1.0` / `1G` |
| **Zabbix Web** | `zabbix/zabbix-web-nginx-mysql:ubuntu-7.0.33` | padrão | `8082` | `frontend_net`, `backend_net` | `0.5` / `512M` |
| **Grafana** | `grafana/grafana:13.4.1` | padrão | `3000` | `frontend_net` | `0.5` / `512M` |
| **Scrutiny** | `ghcr.io/analogj/scrutiny:v0.11.0-omnibus` | padrão | `8081` | `frontend_net` | `0.5` / `512M` |
| **Zabbix Agent 2** | `zabbix/zabbix-agent2:ubuntu-7.0.33` | `demo` | — | `frontend_net` | `0.25` / `128M` |
| **Mailpit** | `axllent/mailpit:v1.35.1` | `demo` | `8025` | `frontend_net` | `0.25` / `128M` |
| **Caddy Proxy** | `caddy:2.11.9-alpine` | `proxy` | `80`, `443` | `frontend_net` | `0.25` / `128M` |

> As portas `8086` (InfluxDB embutido no Scrutiny) e `1025` (SMTP do Mailpit) permanecem **fechadas no host**, acessíveis apenas dentro da rede interna.

---

## Acessos e Observability as Code

### Endpoints Locais

| Serviço | Acesso Direto (`127.0.0.1`) | Via Caddy (`--profile proxy`) | Credenciais Iniciais |
| :--- | :--- | :--- | :--- |
| **GLPI 12** | `http://127.0.0.1:8080` | `https://glpi.localhost` | `glpi` / `glpi` *(altere imediatamente)* |
| **Zabbix Web** | `http://127.0.0.1:8082` | `https://zabbix.localhost` | `Admin` / `zabbix` *(altere imediatamente)* |
| **Grafana 13** | `http://127.0.0.1:3000` | `https://grafana.localhost` | `GF_SECURITY_ADMIN_USER` / `GF_SECURITY_ADMIN_PASSWORD` |
| **Scrutiny** | `http://127.0.0.1:8081` | `https://scrutiny.localhost` | Sem autenticação local (restrito a `127.0.0.1`) |
| **Mailpit** (`demo`) | `http://127.0.0.1:8025` | `https://mailpit.localhost` | Caixa de entrada local de testes |

### Provisioning do Grafana
* **Plugin Zabbix:** `alexanderzobnin-zabbix-app@6.13.0` pré-instalado e habilitado ([`config/grafana/provisioning/plugins/zabbix.yml`](config/grafana/provisioning/plugins/zabbix.yml)).
* **Datasource:** `Zabbix` (`uid: zabbix-observability`) apontando para `http://zabbix-web:8080/api_jsonrpc.php` ([`config/grafana/provisioning/datasources/zabbix.yml`](config/grafana/provisioning/datasources/zabbix.yml)).
* **Dashboard inicial:** **Zabbix Stack — Visao Geral** ([`config/grafana/dashboards/zabbix-stack-overview.json`](config/grafana/dashboards/zabbix-stack-overview.json)) provisionado automaticamente em *Dashboards > Observabilidade*.

### Integração Zabbix → GLPI (ITSM)
* Media Type Webhook exportável (Zabbix 7.0): [`config/zabbix/mediatype-glpi-webhook.yaml`](config/zabbix/mediatype-glpi-webhook.yaml)
* Guia passo a passo + `sequenceDiagram` em Mermaid: **[`docs/integracao-zabbix-glpi.md`](docs/integracao-zabbix-glpi.md)**

---

## Guia Rápido de Manutenção

* **Atualizar uma imagem:** altere a tag exata em [`docker-compose.yml`](docker-compose.yml) (ou aprove o PR do Dependabot), rode `validate` + `pull` + `up` + `smoke`. Os scripts de backup/restore detectam automaticamente a tag ativa do MariaDB via [`scripts/lib/common.sh`](scripts/lib/common.sh).
* **Adicionar novos dashboards no Grafana:** salve o arquivo `.json` em `config/grafana/dashboards/` — o Grafana recarrega novos dashboards automaticamente a cada 30s (sem reconstruir imagem).
* **Rotacionar credenciais:** atualize o `.env` e recrie apenas o serviço afetado (`docker compose up -d --force-recreate <servico>`). Para senhas já persistidas em banco/volume, altere primeiro dentro do serviço (MariaDB/Zabbix/Grafana) e depois atualize o `.env`.
* **Auditar qualidade e segurança antes de commitar:** execute `make audit` (Linux/WSL2) ou `.\scripts\stack.ps1 audit` (Windows) — executa **ShellCheck**, **yamllint**, **Gitleaks** e **Trivy Config** via containers Docker sem instalar nada na máquina.

---

## Decisões de Arquitetura (ADR)

| ID | Decisão | Contexto e Justificativa |
| :--- | :--- | :--- |
| **ADR-001** | Bancos MariaDB segregados na rede `backend_net` (`internal: true`) | Isola falhas, backups e credenciais entre GLPI e Zabbix, bloqueando exposição direta dos bancos e tráfego de saída para a internet. |
| **ADR-002** | `MYSQL_ROOT_PASSWORD_GLPI` e `MYSQL_ROOT_PASSWORD_ZABBIX` separadas + fail-fast (`:?`) | Reduz *blast radius* em caso de comprometimento de uma credencial e impede subida acidental sem senhas. |
| **ADR-003** | Bind padrão em `127.0.0.1` + profile `proxy` (Caddy TLS local) | Elimina exposição acidental em `0.0.0.0` e fornece HTTPS com headers OWASP prontos para uso local ou evolução com ACME/PKI. |
| **ADR-004** | `GF_PLUGINS_PREINSTALL_SYNC=alexanderzobnin-zabbix-app@6.13.0` no lugar do legado `GF_INSTALL_PLUGINS` | No `grafana/grafana:13.4.1`, `GF_INSTALL_PLUGINS` foi depreciado e ignorado pelo `/run.sh` sem `GF_INSTALL_PLUGINS_FORCE=true`. `GF_PLUGINS_PREINSTALL_SYNC` é o padrão nativo, síncrono e determinístico no Grafana 13. |
| **ADR-005** | Tags exatas + CI completo (Compose, JSON, Caddy, `yamllint`, `ShellCheck`, Gitleaks, Trivy) + Dependabot | Garante reprodutibilidade, bloqueia segredos e valida sintaxe/segurança em cada PR, com atualizações semanais rastreáveis. |
| **ADR-006** | Override separado `docker-compose.linux.yml` para S.M.A.R.T. físico | Mantém o `docker-compose.yml` portátil (Windows/WSL2/macOS/Linux) e isola `SYS_RAWIO`/`SYS_ADMIN` e `/dev/*` apenas para hosts Linux dedicados. |

---

## Screenshots

As capturas de tela sanitizadas ficam organizadas em [`docs/images/`](docs/images/README.md) (consulte o checklist antes de subir imagens).

| Visão | Caminho reservado |
| :--- | :--- |
| Dashboard Grafana provisionado | `docs/images/grafana-dashboard.png` |
| Zabbix 7.0 LTS + Agent 2 (`demo`) | `docs/images/zabbix-monitoring.png` |
| Chamado GLPI 12 aberto via Webhook | `docs/images/glpi-ticket-zabbix.png` |
| Scrutiny S.M.A.R.T. / Mailpit (`demo`) | `docs/images/scrutiny-dashboard.png` e `docs/images/mailpit-alerts.png` |

---

## Troubleshooting

* **Erro de ExecutionPolicy ao rodar `.ps1` no Windows:**
  Execute com `-ExecutionPolicy Bypass`, por exemplo: `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 smoke`.
* **`docker compose` falha com `Defina MYSQL_ROOT_PASSWORD_GLPI no .env` (ou outra senha):**
  Gere um `.env` completo com `.\scripts\stack.ps1 init` (Windows) ou `./scripts/init-env.sh` (Linux/macOS).
* **Grafana exibe erro de autenticação no datasource Zabbix após trocar a senha do `Admin`:**
  Atualize `ZABBIX_API_USER` / `ZABBIX_API_PASSWORD` no `.env` (preferencialmente usando um usuário de leitura dedicado criado no Zabbix Web) e rode `docker compose up -d --force-recreate grafana`.
* **Grafana não aplica nova `GF_SECURITY_ADMIN_PASSWORD` em volume já existente:**
  Essa variável vale apenas para bancos novos. Para resetar em volume existente: `docker compose exec grafana grafana cli admin reset-admin-password <nova_senha>`.
* **Aviso de certificado no navegador ao acessar `https://*.localhost` (profile `proxy`):**
  O Caddy usa CA local (`tls internal`). Exporte e importe o certificado raiz localmente:
  `docker compose --profile proxy cp caddy:/data/caddy/pki/authorities/local/root.crt ./caddy-local-ca.crt` *(já ignorado no `.gitignore`)*.
* **Scrutiny não lista discos físicos no Windows/WSL2:**
  Discos virtuais não expõem S.M.A.R.T. físico. Em Linux físico, suba com `make up-linux` ajustando `SCRUTINY_DISK_DEVICE`.

---

## Roadmap

- [ ] Exportar template completo de Trigger Action do Zabbix vinculada ao `GLPI ITSM Webhook`.
- [ ] Adicionar dashboard Grafana dedicado a métricas S.M.A.R.T. (Scrutiny/InfluxDB) e SLA de chamados GLPI.
- [ ] Suporte opcional a Docker Secrets (`*_FILE`) para ambientes com Docker Swarm / Orchestrators.
- [ ] Criptografia opcional de backups em repouso (`age` / GPG) e envio off-site S3-compatível.
- [ ] Cadastro automatizado do host `zabbix-stack-demo` via API JSON-RPC ao subir o profile `demo`.

---

## Segurança, Licença e Autor

* Política de segurança e checklist de produção: **[`SECURITY.md`](SECURITY.md)**
* Licenciado sob a licença **MIT**: **[`LICENSE`](LICENSE)**
* **Autor:** **Renan Vilharva** ([@Vilharva-sec](https://github.com/Vilharva-sec)) — Engenharia DevSecOps, Observabilidade e Automação de Infraestrutura.

---

## Estrutura do Repositório

```text
.
├── .editorconfig                                    # Padrões UTF-8, LF e indentação
├── .env.example                                     # Modelo de variáveis (sem segredos)
├── .gitattributes                                   # Normalização LF / CRLF
├── .github/
│   ├── CODEOWNERS                                   # Propriedade e revisão padrão (@Vilharva-sec)
│   ├── dependabot.yml                               # Atualizações automáticas (Compose & Actions)
│   └── workflows/ci.yml                             # CI: Compose, JSON, Caddy, yamllint, ShellCheck, Gitleaks, Trivy
├── .gitignore                                       # Bloqueio de .env, certificados, dados/ e backups/
├── .gitleaks.toml                                   # Allowlist de artefatos locais (.env, dados/, backups/)
├── .yamllint.yml                                    # Configuração do yamllint
├── config/
│   ├── caddy/Caddyfile                              # Reverse proxy TLS local + headers OWASP
│   ├── grafana/
│   │   ├── dashboards/zabbix-stack-overview.json    # Dashboard JSON inicial provisionado
│   │   └── provisioning/
│   │       ├── dashboards/default.yml               # Provisioning automático de dashboards
│   │       ├── datasources/zabbix.yml               # Datasource Zabbix via env vars
│   │       └── plugins/zabbix.yml                   # Habilitação automática do plugin Zabbix
│   └── zabbix/mediatype-glpi-webhook.yaml           # Media Type Webhook Zabbix 7.0 -> GLPI 12
├── docker-compose.linux.yml                         # Override S.M.A.R.T. físico para Linux
├── docker-compose.yml                               # Stack completo com hardening e perfis demo/proxy
├── docs/
│   ├── guia-estudo-arquitetura.md                   # Guia didático explicando cada camada DevSecOps
│   ├── images/README.md                             # Espaço e checklist sanitizado de screenshots
│   └── integracao-zabbix-glpi.md                    # Guia + sequenceDiagram Mermaid da integração
├── init/banco-glpi/01-timezones.sh                  # Carga de timezones no MariaDB (GLPI)
├── LICENSE                                          # Licença MIT
├── Makefile                                         # Atalhos operacionais (Linux / macOS / WSL2)
├── README.md                                        # Documentação principal, Quick Start, ADRs e Troubleshooting
├── scripts/
│   ├── backup.sh                                    # Dump MariaDB + volumes + SHA-256 + retenção
│   ├── init-env.sh                                  # Gerador de .env com senhas fortes (Bash)
│   ├── lib/common.sh                                # Biblioteca compartilhada (logging, SHA-256, zero drift)
│   ├── migrate-from-poc.sh                          # Migração segura de versões anteriores
│   ├── restore.sh                                   # Restore verificado com SHA-256 e timeout seguro
│   ├── smoke-test.ps1                               # Smoke test end-to-end (Windows PowerShell)
│   ├── smoke-test.sh                                # Smoke test end-to-end (Bash)
│   └── stack.ps1                                    # CLI operacional Windows PowerShell (equivalente ao Makefile)
└── SECURITY.md                                      # Política de segurança e hardening
```
