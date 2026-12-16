# PoC de Observabilidade, Monitoramento e Gestão de Ativos (Zabbix + GLPI + Grafana)

Prova de conceito (PoC) containerizada com **Docker Compose** que integra monitoramento de infraestrutura (**Zabbix**), gestão de ativos e chamados ITSM (**GLPI**), visualização de métricas (**Grafana**) e monitoramento de saúde S.M.A.R.T. de discos (**Scrutiny**).

---

## Arquitetura da Solução

Todos os serviços executam em uma rede bridge dedicada (`observability_net`), com bancos de dados **MariaDB 10.11** isolados por aplicação e inicialização ordenada via `healthcheck`.

```mermaid
flowchart LR
    User["Administrador / Técnico"] -->|":8080"| GLPI["GLPI (ITSM & Ativos)"]
    User -->|":8082"| ZbxWeb["Zabbix Web (Nginx)"]
    User -->|":3000"| Grafana["Grafana OSS"]
    User -->|":8081"| Scrutiny["Scrutiny (S.M.A.R.T.)"]

    GLPI --> DB_GLPI[("MariaDB 10.11\nbanco-glpi")]
    ZbxWeb --> ZbxSrv["Zabbix Server 6.4\n(:10051)"]
    ZbxWeb --> DB_ZBX[("MariaDB 10.11\nbanco-zabbix")]
    ZbxSrv --> DB_ZBX
    Grafana -. "Plugin Zabbix" .-> ZbxWeb
    ZbxSrv -. "Webhook / Integração" .-> GLPI
```

### Serviços e Portas

| Serviço | Container | Imagem | Porta Host | Função |
| :--- | :--- | :--- | :--- | :--- |
| **GLPI** | `poc-glpi` | `glpi/glpi:latest` | `8080` | ITSM, service desk e inventário de ativos |
| **Banco GLPI** | `poc-banco-glpi` | `mariadb:10.11` | — | Persistência isolada do GLPI |
| **Zabbix Server** | `poc-zabbix-server` | `zabbix/zabbix-server-mysql:ubuntu-6.4-latest` | `10051` | Coleta de métricas, triggers e alertas |
| **Zabbix Web** | `poc-zabbix-web` | `zabbix/zabbix-web-nginx-mysql:ubuntu-6.4-latest` | `8082` | Interface web de gerenciamento do Zabbix |
| **Banco Zabbix** | `poc-banco-zabbix` | `mariadb:10.11` | — | Persistência isolada do Zabbix |
| **Grafana** | `poc-grafana` | `grafana/grafana-oss:latest` | `3000` | Dashboards unificados de observabilidade |
| **Scrutiny** | `poc-scrutiny` | `ghcr.io/analogj/scrutiny:master-omnibus` | `8081` / `8086` | Monitoramento preditivo de discos (S.M.A.R.T.) |

---

## Pré-requisitos

* **Docker Engine** 24+ e **Docker Compose v2** (`docker compose`)
* Portas `3000`, `8080`, `8081`, `8082`, `8086` e `10051` disponíveis no host

---

## Como Executar

1. **Clone o repositório:**
   ```bash
   git clone https://github.com/Vilharva-sec/zabbix-glpi-observability.git
   cd zabbix-glpi-observability
   ```

2. **Configure as variáveis de ambiente:**
   Copie o modelo `.env.example` para `.env` e defina senhas fortes:
   ```bash
   cp .env.example .env
   ```
   *(No Windows PowerShell: `Copy-Item .env.example .env`)*

3. **Suba o ambiente:**
   ```bash
   docker compose up -d
   ```

4. **Valide a saúde dos containers:**
   ```bash
   docker compose ps
   ```

---

## Acessos e Configuração Inicial

* **GLPI:** `http://localhost:8080`
  * No assistente de instalação web, informe o servidor de banco `banco-glpi`, o banco `glpidb` e o usuário/senha definidos no `.env`.
* **Zabbix Web:** `http://localhost:8082`
  * Credenciais padrão iniciais: `Admin` / `zabbix` *(altere imediatamente após o primeiro login)*.
* **Grafana:** `http://localhost:3000`
  * Credenciais padrão iniciais: `admin` / `admin` *(altere no primeiro acesso)*.
  * Para conectar ao Zabbix, instale o plugin oficial `alexanderzobnin-zabbix-app` e aponte a URL da API para `http://zabbix-web:8080/api_jsonrpc.php`.
* **Scrutiny:** `http://localhost:8081`
  * *Nota técnica:* Em hosts Linux dedicados onde se deseja leitura física S.M.A.R.T., mapeie os dispositivos (ex.: `/dev/sda:/dev/sda`) e adicione a capability `SYS_RAWIO` no serviço `scrutiny`. Em ambientes Windows/WSL2, o painel sobe para demonstração/recepção de coletores externos.

---

## Segurança e Boas Práticas Aplicadas

* **Zero segredos versionados:** Arquivos `.env` e volumes locais (`dados/`) estão bloqueados no `.gitignore`.
* **Healthchecks nos bancos de dados:** `glpi`, `zabbix-server` e `zabbix-web` aguardam `service_healthy` do MariaDB antes de iniciar, evitando falhas de conexão na primeira subida.
* **Isolamento de rede:** Todos os containers comunicam-se apenas pela rede interna `observability_net`, expondo somente as portas necessárias ao host.
* **Princípio do menor privilégio:** O `zabbix-server` utiliza apenas as credenciais do usuário `MYSQL_USER_ZABBIX`, sem receber `MYSQL_ROOT_PASSWORD`.
* **Política de reinício:** `restart: unless-stopped` para manter disponibilidade sem reiniciar containers parados manualmente.

---

## Estrutura do Repositório

```text
.
├── .env.example          # Modelo de variáveis de ambiente (sem segredos)
├── .gitignore            # Bloqueio de .env, dados/, dumps e logs
├── docker-compose.yml    # Orquestração completa do stack
└── README.md             # Documentação técnica
```
