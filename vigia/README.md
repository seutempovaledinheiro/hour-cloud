# Vigia da VPS da Hour — v0 (proposta)

Rotina de vigilância da VPS: saúde, segurança básica, backups verificados, alertas e auditoria semanal de dependências.
**Estado: proposta. Nada disto foi instalado nem testado numa VPS real.** Os scripts foram testados só em sandbox (`testes/correr.sh`, 11 casos).

## 1. Desenho em uma página

| Rotina | Quando | Script | O que faz | Sai crítico quando |
|---|---|---|---|---|
| Saúde e segurança | a cada 5 min | `bin/saude.sh` | disco, inodes, RAM, OOM, carga, unidades systemd falhadas, serviços esperados, URLs, validade TLS, ssh (root/senha), firewall, fail2ban, portas abertas, ataques ssh, atualizações de segurança, reinício pendente, NTP, idade do último backup verificado | disco ≥90%, RAM livre ≤5%, OOM, serviço parado, URL fora do esperado, TLS < 7 dias, root por senha, sem firewall, backup > 26h ou verificação falhada |
| Backup | diário 03:15 | `bin/backup.sh` | cópia consistente a quente das bases SQLite (API de backup do SQLite) + tar das pastas de config; `PRAGMA integrity_check` **antes** de cifrar; cifra com `age`; `SHA256SUMS`; envia para fora com `rclone`; retenção local 14 dias | base corrompida, nada para copiar, falha a cifrar/enviar, tentativa de enviar sem cifra |
| Verificação de backup | logo após o backup e às 09:30/21:30 | `bin/verificar-backup.sh` | idade, somas SHA-256, encolhimento anormal (< 50% do anterior), cópia remota igual à local (`rclone check`) | qualquer falha acima |
| Auditoria de dependências | semanal (segunda 08:00) | `bin/auditar-deps.sh` | `npm audit --package-lock-only` em cada `package-lock.json` (pastas ou `.zip` de código), relatório Markdown, comparação com a semana anterior | alerta (não crítico) se houver críticas, se subirem, ou se um projeto não puder ser auditado |

**Alertas** (`lib/comum.sh`): Telegram e/ou webhook. Só avisa quando o estado muda (OK→ALERTA, ALERTA→CRITICO, …→RESOLVIDO) e relembra a cada 6h se continuar mau, para não habituar ninguém a ignorar.
**Batimento externo**: cada rotina faz ping a um serviço tipo healthchecks.io. Se a VPS morrer, o vigia morre com ela; é o batimento em falta que avisa.

Princípios: só lê o sistema (nunca corrige sozinho), nenhum segredo nos scripts, backup nunca sai da VPS sem cifra, a chave privada do backup nunca está na VPS.

## 2. Suposições sobre a VPS (confirmar)

| # | Suposição | Onde se ajusta |
|---|---|---|
| S1 | Debian/Ubuntu com systemd, `apt`, acesso root/sudo | `instalar.sh` |
| S2 | Na VPS corre o `hour-agencia-nucleo` (Node 22, SQLite em `HOUR_DB`, painel web em 127.0.0.1) como unidade systemd `hour-agencia`, atrás de nginx | `VIGIA_SERVICOS`, `VIGIA_URLS`, `VIGIA_SQLITE_DBS` |
| S3 | Os apps HOUR/HOURS **não** têm backend próprio na VPS (dados em Firebase, pagamentos na Stripe). Logo o backup da VPS **não** cobre dados de clientes/prestadores | ver 4 |
| S4 | Portas públicas só 22, 80, 443 | `VIGIA_PORTAS_PERMITIDAS` |
| S5 | Firewall ufw ou nftables e fail2ban instalados (se não, o vigia vai acusar: é intencional) | — |
| S6 | Destino externo de backup compatível com rclone (Backblaze B2, S3, Google Drive) com versionamento/object lock | `RCLONE_DESTINO` |
| S7 | Alertas por Telegram | `TELEGRAM_*` |
| S8 | Fuso da VPS = UTC; horários dos timers seguem a hora da VPS | `systemd/*.timer` |

## 3. Auditoria de dependências: onde corre

Recomendação: **não correr na VPS.** Ali precisaria de um token GitHub com leitura dos repos privados, o que é mais um segredo exposto num servidor público. Melhor uma das duas:
- **Tarefa agendada na nuvem do Claude** (já tem acesso aos 3 repos): corre `auditar-deps.sh` toda segunda, guarda o relatório e avisa. Recomendado.
- GitHub Actions com `schedule` em cada repo (sem token extra, mas cada repo precisa do seu workflow).

Primeira corrida (2026-12-06, sandbox):

| Projeto | Crítica | Alta | Moderada | Diretas afetadas (crítica/alta) |
|---|---:|---:|---:|---|
| hour-agencia-nucleo | 2 | 1 | 3 | vitest (só dev; correção exige vitest 5, salto de versão maior) |
| HOUR_PRESTADOR_GH_SOURCE_20261016.zip | 3 | 16 | 25 | @react-native-firebase/app, @react-native-firebase/app-check, expo-router, firebase |

No `hour-agencia-nucleo` as dependências de produção estão limpas (0 vulnerabilidades com `--omit=dev`). No app do prestador as críticas são transitivas (`cross-spawn`, `shell-quote`, `websocket-driver`), na maioria ferramentas de build; as altas diretas (firebase, expo-router) mexem em autenticação, chat e navegação e exigem PR próprio com teste nos dois apps. **Nenhuma correção foi aplicada.**

## 4. O que este vigia não cobre (riscos)

- **Firebase/Firestore** (dados reais de clientes, prestadores, chat, carteira): precisa de export agendado do Firestore para um bucket GCS (`gcloud firestore export`) e regras de segurança revistas. Fora da VPS; proposta separada.
- **Stripe**: a fonte de verdade é a Stripe; vigiar webhooks falhados no painel Stripe.
- Ensaio de restauro: a verificação prova que o ficheiro é íntegro, não que se consegue reerguer o serviço. Fazer **um ensaio de restauro mensal** numa máquina descartável (decifrar com a chave privada, abrir a base, subir o núcleo).
- Detecção de intrusão a fundo (auditd, AIDE, logs centralizados) fica para v2.

## 5. Instalar (quando as suposições estiverem confirmadas)

```bash
git clone <hour-cloud> && cd hour-cloud/vigia
less instalar.sh                     # ler antes
sudo ./instalar.sh
sudo nano /etc/hour-vigia/vigia.env  # preencher; chmod 600
sudo /opt/hour-vigia/bin/saude.sh    # primeira corrida à mão, rever cada linha
sudo /opt/hour-vigia/bin/backup.sh && sudo /opt/hour-vigia/bin/verificar-backup.sh
sudo systemctl enable --now hour-vigia-saude.timer hour-vigia-backup.timer hour-vigia-verificar.timer
```

Chave do backup: gerar com `age-keygen -o hour-backup.key` **no seu computador**, guardar a privada num cofre (e cópia offline), pôr só a linha `public key: age1...` em `AGE_RECIPIENT`.

## 6. Testar

```bash
cd hour-cloud/vigia
./testes/correr.sh                                   # 11 casos, sem tocar no sistema
VIGIA_SEM_ENVIO=1 VIGIA_ESTADO=/tmp/v VIGIA_LOG=/tmp/v/log bin/saude.sh
VIGIA_SEM_ENVIO=1 VIGIA_ESTADO=/tmp/v VIGIA_LOG=/tmp/v/log bin/auditar-deps.sh ../../hour-agencia-nucleo
```

Códigos de saída de `saude.sh`: 0 tudo OK, 1 há alertas, 2 há críticos.
