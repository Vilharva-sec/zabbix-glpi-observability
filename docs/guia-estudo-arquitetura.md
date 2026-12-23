# Guia Didático — Entendendo Cada Camada DevSecOps deste Stack

Este documento explica **o que** foi construído em `zabbix-glpi-observability`, **por que** cada decisão técnica foi tomada e **como** cada controle funciona por baixo dos panos. Ele serve tanto como material de estudo quanto como referência para explicar o projeto em entrevistas técnicas.

---

## 1. Por que vincular portas em `127.0.0.1` em vez de `0.0.0.0`?

Quando você escreve `ports: ["8080:80"]` no Docker Compose, o Docker publica a porta em `0.0.0.0:8080` — ou seja, **em todas as interfaces de rede da máquina** (Wi-Fi, Ethernet, VPN). Em redes corporativas ou Wi-Fi compartilhado, qualquer máquina na mesma rede poderia tentar acessar seu GLPI, Zabbix, Grafana ou Scrutiny.

Ao definir `ports: ["${BIND_ADDRESS:-127.0.0.1}:${GLPI_PORT:-8080}:80"]`:
* Por padrão, apenas o próprio host (`localhost` / `127.0.0.1`) alcança os serviços.
* Se um dia você realmente quiser expor na rede local, precisa tomar uma **decisão explícita** alterando `BIND_ADDRESS` no `.env` (ou melhor ainda, manter `127.0.0.1` e publicar via VPN/Zero Trust ou reverse proxy com TLS e autenticação).

---

## 2. Segmentação de Redes: `frontend_net` vs. `backend_net (internal: true)`

Em ambientes reais, bancos de dados nunca devem ficar na mesma zona de rede que serviços expostos nem ter saída livre para a internet (o que dificulta exfiltração de dados ou download de payloads em caso de comprometimento).

Neste stack temos duas redes bridge:
* **`frontend_net` (`driver: bridge`):** onde vivem os serviços de interface, proxy, agentes e alertas (`glpi`, `zabbix-web`, `zabbix-server`, `grafana`, `scrutiny`, `zabbix-agent2`, `mailpit`, `caddy`).
* **`backend_net` (`driver: bridge`, `internal: true`):** rede **sem gateway de saída para a internet** e sem portas publicadas no host.
  * `banco-glpi` e `banco-zabbix` estão conectados **somente** à `backend_net`.
  * Apenas as aplicações que precisam conversar com o banco (`glpi`, `zabbix-server`, `zabbix-web`) possuem uma interface em cada rede (*dual-homed*).
  * `grafana`, `scrutiny`, `mailpit`, `zabbix-agent2` e `caddy` **não conseguem nem alcançar a porta 3306** dos bancos MariaDB!

```mermaid
flowchart TB
    Internet(("Internet / Host"))
    subgraph F["frontend_net (com saída controlada)"]
        Caddy["caddy"]
        Grafana["grafana"]
        Scrutiny["scrutiny"]
        Mailpit["mailpit"]
        Agent["zabbix-agent2"]
        GLPI["glpi"]
        ZbxWeb["zabbix-web"]
        ZbxSrv["zabbix-server"]
    end
    subgraph B["backend_net (internal: true — sem rota externa)"]
        DB1[("banco-glpi :3306")]
        DB2[("banco-zabbix :3306")]
    end
    Internet <--> F
    GLPI --> DB1
    ZbxWeb --> DB2
    ZbxSrv --> DB2
```

---

## 3. Hardening de Containers: `no-new-privileges`, `cap_drop` e Limites

### 3.1 `security_opt: [no-new-privileges:true]`
Impede que processos dentro do container ganhem novos privilégios por meio de binários `setuid`/`setgid` ou capabilities de arquivo. Mesmo que exista um binário vulnerável dentro da imagem, ele não consegue escalar privilégios.

### 3.2 Linux Capabilities (`cap_drop: [ALL]` + `cap_add` mínimo)
Por padrão, o Docker entrega ~14 capabilities do kernel Linux a cada container (como `NET_RAW`, `CHOWN`, `SETUID`, `SYS_CHROOT`, `AUDIT_WRITE`, etc.). A abordagem profissional de **menor privilégio** é **remover tudo (`cap_drop: [ALL]`)** e devolver apenas o estritamente necessário para cada daemon iniciar e operar:

| Serviço | `cap_drop` | `cap_add` mínimo | Por quê? |
| :--- | :---: | :--- | :--- |
| `zabbix-web` | `ALL` | *(nenhuma)* | Roda como usuário não-root (UID `1997`) na porta `8080`. |
| `zabbix-agent2` | `ALL` | *(nenhuma)* | Roda como usuário não-root (UID `1997`) na porta `10050`. |
| `grafana` | `ALL` | *(nenhuma)* | Roda como usuário não-root (UID `472`) na porta `3000`. |
| `mailpit` | `ALL` | *(nenhuma)* | Binário Go puro escutando em portas não-privilegiadas (`1025`, `8025`). |
| `caddy` | `ALL` | `NET_BIND_SERVICE` | Precisa abrir portas privilegiadas `< 1024` (`80` e `443`). |
| `zabbix-server` | `ALL` | `NET_RAW` | Permite que o utilitário `fping` faça checagens ICMP (ping) em hosts. |
| `banco-glpi` / `banco-zabbix` | `ALL` | `CHOWN`, `DAC_OVERRIDE`, `SETGID`, `SETUID` | O entrypoint do MariaDB inicia como `root`, ajusta permissões do volume e faz drop para o usuário `mysql`. |
| `glpi` | `ALL` | `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `NET_BIND_SERVICE`, `SETGID`, `SETUID` | Inicia supervisord + Apache na porta `80` + worker cron ajustando permissões em `/var/glpi`. |
| `scrutiny` | `ALL` | `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `KILL`, `SETGID`, `SETUID` | A imagem omnibus usa `s6-overlay` para gerenciar InfluxDB + webapp + collector. |
| `scrutiny` *(somente `docker-compose.linux.yml`)* | — | `+ SYS_RAWIO`, `SYS_ADMIN` | Exigidas pelo `smartctl` para ler atributos S.M.A.R.T. diretamente de discos SATA/SAS e NVMe em Linux físico. |

### 3.3 Limites de Recursos e Rotação de Logs
* **`deploy.resources.limits` (`cpus` e `memory`):** impede que um vazamento de memória ou consulta pesada em um container derrube o host inteiro (mitigação de DoS local).
* **`x-logging` (`max-size: 10m`, `max-file: 3`):** cada container ocupa no máximo ~30 MB de logs JSON, evitando que logs silenciosamente lotem o disco do servidor.

---

## 4. Gestão de Segredos: Segregação e *Fail-Fast* (`:?`)

1. **Segregação de credenciais (`MYSQL_ROOT_PASSWORD_GLPI` ≠ `MYSQL_ROOT_PASSWORD_ZABBIX`):** se a senha de um serviço vazar, o atacante não ganha acesso administrativo ao banco do outro serviço (*blast radius* reduzido).
2. **Validação *Fail-Fast* (`${VAR:?mensagem}`):** no Docker Compose, `${VAR:-padrao}` usa um valor padrão se a variável estiver vazia; já `${VAR:?mensagem}` **aborta a execução imediatamente** se a variável estiver ausente ou vazia. Assim é impossível subir o stack por acidente com senha em branco.
3. **Geração automática local:** tanto `./scripts/init-env.sh` quanto `.\scripts\stack.ps1 init` criam seu `.env` local (ignorado pelo `.gitignore`) gerando senhas aleatórias de 28 caracteres via gerador criptográfico (`openssl rand` / `.NET RandomNumberGenerator`).

---

## 5. Observability as Code no Grafana 13

Em vez de clicar manualmente na interface toda vez que o stack sobe do zero, declaramos tudo em arquivos versionados:
* **Instalação determinística do plugin:** no Grafana 13.4.1, a variável antiga `GF_INSTALL_PLUGINS` foi depreciada e ignorada por padrão no `/run.sh`. Usamos `GF_PLUGINS_PREINSTALL_SYNC=alexanderzobnin-zabbix-app@6.13.0` + `GF_PLUGINS_PREINSTALL_AUTO_UPDATE=false`, que garante sempre a mesma versão testada antes do Grafana abrir a porta HTTP.
* **Habilitação do app:** [`config/grafana/provisioning/plugins/zabbix.yml`](../config/grafana/provisioning/plugins/zabbix.yml).
* **Datasource via env vars:** [`config/grafana/provisioning/datasources/zabbix.yml`](../config/grafana/provisioning/datasources/zabbix.yml) injeta `ZABBIX_API_USER` e `ZABBIX_API_PASSWORD` em tempo de execução sem gravar senhas no Git.
* **Dashboard JSON inicial:** [`config/grafana/provisioning/dashboards/default.yml`](../config/grafana/provisioning/dashboards/default.yml) carrega automaticamente [`config/grafana/dashboards/zabbix-stack-overview.json`](../config/grafana/dashboards/zabbix-stack-overview.json) na pasta *Observabilidade*.

---

## 6. Reverse Proxy com TLS Local e Headers HTTP (Caddy)

Ativado sob demanda com `--profile proxy`, o [Caddyfile](../config/caddy/Caddyfile) oferece HTTPS automático com uma Autoridade Certificadora local (`tls internal`) para `*.localhost` e injeta os principais cabeçalhos recomendados pelo OWASP:

| Header | Valor | Proteção oferecida |
| :--- | :--- | :--- |
| `Strict-Transport-Security` | `max-age=31536000; includeSubDomains` | Força o navegador a usar sempre HTTPS (evita downgrade HTTP). |
| `X-Content-Type-Options` | `nosniff` | Impede que o navegador "adivinhe" MIME types (mitiga XSS por upload). |
| `X-Frame-Options` | `SAMEORIGIN` | Bloqueia *Clickjacking* impedindo incorporação em `<iframe>` externo. |
| `Referrer-Policy` | `strict-origin-when-cross-origin` | Evita vazar URLs/parâmetros internos em requisições externas. |
| `Permissions-Policy` | `geolocation=(), microphone=(), camera=()` | Desabilita APIs sensíveis do navegador que o stack não usa. |
| `-Server` | *(removido)* | Reduz *fingerprinting* ao ocultar assinatura do servidor HTTP. |

---

## 7. Backup Consistente, Integridade SHA-256 e Restore

* **Consistência (`mariadb-dump --single-transaction`):** gera um snapshot consistente das tabelas InnoDB **sem travar** leituras/escritas do GLPI e do Zabbix durante o backup.
* **Integridade (`SHA256SUMS`):** cada backup grava o hash criptográfico SHA-256 de todos os `.gz`. Antes de restaurar qualquer dado, [`scripts/restore.sh`](../scripts/restore.sh) executa `sha256sum -c SHA256SUMS`; se um único byte estiver corrompido ou adulterado, a restauração é abortada antes de parar os serviços.
* **Retenção com dupla proteção:** o script remove backups antigos apenas quando **ambas** as condições são atendidas: exceder `BACKUP_RETENTION_KEEP` (quantidade mínima preservada) **e** exceder `BACKUP_RETENTION_DAYS` (idade em dias).
* **Zero drift de imagem nos scripts:** [`scripts/lib/common.sh`](../scripts/lib/common.sh) consulta dinamicamente qual tag do `mariadb` está ativa no `docker-compose.yml` para compactar/restaurar os volumes — quando o Dependabot atualizar a tag do MariaDB, os scripts continuam alinhados automaticamente.

---

## 8. Pipeline DevSecOps (CI + Dependabot)

Todo `push` ou `pull_request` dispara [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) com 3 jobs independentes (e permissão mínima `contents: read`):
1. **`compose-and-lint`:** valida todas as combinações do Compose, JSON do dashboard, `Caddyfile`, obrigatoriedade de senhas (`:?`), bind `127.0.0.1`, rede `backend_net` internal, ausência de tags mutáveis (`:latest`), fins de linha LF, **`yamllint`** e **`ShellCheck -x`**.
2. **`gitleaks`:** varre todo o histórico Git em busca de chaves, tokens e senhas vazadas.
3. **`trivy-config`:** escaneia arquivos IaC em busca de misconfigurations `HIGH`/`CRITICAL`.

Você pode rodar exatamente essas mesmas 4 verificações no seu PC antes de fazer commit usando Docker:
* **Windows:** `powershell -ExecutionPolicy Bypass -File .\scripts\stack.ps1 audit`
* **Linux / macOS / WSL2:** `make audit`
