# Política de Segurança (Security Policy)

## Versões Suportadas

Este projeto mantém a branch `main` com imagens fixadas em versões estáveis e verificação contínua via CI e Dependabot.

| Componente | Versão Alvo | Status de Suporte |
| :--- | :--- | :--- |
| Stack (`main`) | Zabbix 7.0 LTS / GLPI 12 / Grafana 13 / MariaDB 10.11 LTS | Ativamente mantido |
| Versões anteriores (Zabbix 6.4 / tags mutáveis) | Legado | Não suportado |

---

## Controles de Segurança Implementados

Este repositório foi estruturado segundo princípios de **DevSecOps** e **menor privilégio**:

1. **Superfície de rede mínima (`127.0.0.1` por padrão):** todas as portas publicadas no host fazem bind em `127.0.0.1`, impedindo exposição acidental na rede local/internet sem decisão explícita (`BIND_ADDRESS`) ou reverse proxy autenticado.
2. **Segmentação de redes (`frontend_net` e `backend_net`):** os bancos MariaDB (`banco-glpi` e `banco-zabbix`) operam exclusivamente na rede `backend_net` configurada com `internal: true`, bloqueando tráfego de saída para a internet e publicação de portas no host.
3. **Segregação de credenciais e fail-fast:** as senhas de `root` dos bancos (`MYSQL_ROOT_PASSWORD_GLPI` e `MYSQL_ROOT_PASSWORD_ZABBIX`), usuários de aplicação, Grafana (`GF_SECURITY_ADMIN_PASSWORD`) e API do Zabbix são independentes e obrigatórias (`${VAR:?...}`). Nenhum segredo real é versionado no Git.
4. **Hardening de containers:**
   * `security_opt: [no-new-privileges:true]` em todos os serviços.
   * `cap_drop: [ALL]` em todos os serviços, com `cap_add` restrito estritamente às capabilities mínimas exigidas por cada daemon (ex.: `NET_RAW` para ICMP no `zabbix-server`; `SYS_RAWIO`/`SYS_ADMIN` isolados apenas no override `docker-compose.linux.yml`).
   * Limites explícitos de CPU e memória (`deploy.resources.limits`) para mitigação de exaustão de recursos (DoS local).
   * Rotação de logs (`json-file`, `10m` × 3 arquivos) prevenindo esgotamento de disco.
5. **Segurança da cadeia de suprimentos (Supply Chain):**
   * Tags exatas em todas as imagens e plugins (proibição automatizada no CI de `:latest`, `:master-*`, `:nightly`).
   * Atualizações monitoradas via `.github/dependabot.yml` (`docker-compose` e `github-actions`).
   * Verificação contínua no CI (`.github/workflows/ci.yml`) com **Gitleaks** (detecção de segredos), **Trivy Config** (misconfigurations IaC/Docker Compose), **yamllint** e **ShellCheck**.
6. **Reverse proxy opcional com TLS e headers HTTP:** o profile `proxy` (`Caddy`) fornece HTTPS local (`tls internal`) com `HSTS`, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy` e `Permissions-Policy`.

---

## Checklist Obrigatório Antes de Uso em Produção

Este repositório serve como laboratório avançado e base de referência. Antes de utilizar em ambiente produtivo:

- [ ] Gere senhas aleatórias de alta entropia (≥ 24 caracteres) em `.env` para todas as variáveis (`MYSQL_ROOT_PASSWORD_*`, `MYSQL_PASSWORD_*`, `GF_SECURITY_ADMIN_PASSWORD`, `ZABBIX_API_PASSWORD`).
- [ ] Altere imediatamente as contas padrão do **GLPI 12** (`glpi`, `tech`, `normal`, `post-only`) e do **Zabbix 7.0** (`Admin / zabbix`).
- [ ] Crie um usuário de **somente leitura** na API do Zabbix exclusivo para o datasource do Grafana e um **API Client** restrito no GLPI para o webhook do Zabbix.
- [ ] Substitua `tls internal` no Caddy por certificados emitidos por ACME (Let's Encrypt) ou PKI corporativa, e restrinja acesso externo via VPN/Zero Trust ou firewall de borda.
- [ ] Armazene backups (`./backups/`) em destino externo (off-site / object storage imutável) com criptografia em repouso (ex.: `age` ou GPG) e teste restaurações periodicamente com `scripts/restore.sh`.
- [ ] Não habilite o profile `demo` (`mailpit` aceita SMTP sem autenticação na rede interna) em ambientes de produção.

---

## Reportando Vulnerabilidades

Se você encontrar uma vulnerabilidade de segurança, misconfiguration ou possível exposição neste repositório:

1. **Não** abra uma *issue* pública com detalhes exploráveis.
2. Utilize **GitHub Security Advisories** (*Security > Advisories > Report a vulnerability*) no repositório, descrevendo:
   * Componente ou arquivo afetado;
   * Passos para reprodução ou prova de conceito;
   * Impacto estimado e sugestão de mitigação (se houver).
3. Você receberá confirmação inicial em até **5 dias úteis** e atualizações sobre a correção antes da divulgação pública.
