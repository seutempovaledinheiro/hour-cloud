# Vigia da VPS da Hour — v0 (proposta)

Rotina de vigilância da VPS: saúde, segurança básica, backups verificados, alertas e auditoria semanal de dependências.
**Estado: proposta. Nada disto foi instalado nem testado numa VPS real.** Os scripts foram testados só em sandbox (`testes/correr.sh`, 16 casos).

**Regra do projeto: ninguém entra na VPS.** Tudo o que antes seria "confirmar à mão" é feito por autodescoberta (`bin/descobrir.sh`) e a instalação é feita por um workflow do GitHub (`.github/workflows/vigia-vps.yml`).

## 1. Desenho em uma página

| Rotina | Quando | Script | O que faz | Sai crítico quando |
|---|---|---|---|---|
| Autodescoberta | na instalação | `bin/descobrir.sh` | encontra bases SQLite, pastas de config, domínios, serviços e portas, e grava `vigia.auto.env` | — |
| Saúde e segurança | a cada 5 min | `bin/saude.sh` | disco, inodes, RAM, OOM, carga, unidades systemd falhadas, serviços esperados, URLs, validade TLS, ssh (root/senha), firewall, fail2ban, portas abertas, ataques ssh, atualizações de segurança, reinício pendente, NTP, idade do último backup verificado | disco ≥90%, RAM livre ≤5%, OOM, serviço parado, URL fora do esperado, TLS < 7 dias, root por senha, sem firewall, backup > 26h ou verificação falhada |
| Backup | diário 03:15 | `bin/backup.sh` | cópia consistente a quente das bases SQLite (API de backup do SQLite) + tar das pastas de config; `PRAGMA integrity_check` **antes** de cifrar; cifra com `age`; `SHA256SUMS`; envia para fora com `rclone`; retenção local 14 dias | base corrompida, nada para copiar, falha a cifrar/enviar, tentativa de enviar sem cifra |
| Verificação de backup | logo após o backup e às 09:30/21:30 | `bin/verificar-backup.sh` | idade, somas SHA-256, encolhimento anormal (< 50% do anterior), cópia remota igual à local (`rclone check`) | qualquer falha acima |
| Auditoria de dependências | semanal (segunda 08:00) | `bin/auditar-deps.sh` | `npm audit --package-lock-only` em cada `package-lock.json` (pastas ou `.zip` de código), relatório Markdown, comparação com a semana anterior | alerta (não crítico) se houver críticas, se subirem, ou se um projeto não puder ser auditado |

**Alertas** (`lib/comum.sh`): Telegram e/ou webhook. Só avisa quando o estado muda (OK→ALERTA, ALERTA→CRITICO, …→RESOLVIDO) e relembra a cada 6h se continuar mau, para não habituar ninguém a ignorar.
**Batimento externo**: cada rotina faz ping a um serviço tipo healthchecks.io. Se a VPS morrer, o vigia morre com ela; é o batimento em falta que avisa.

Princípios: só lê o sistema (nunca corrige sozinho), nenhum segredo nos scripts, backup nunca sai da VPS sem cifra, a chave privada do backup nunca está na VPS.

## 2. Suposições e como cada uma é resolvida sem entrar na VPS

| # | Suposição | Como fica resolvida |
|---|---|---|
| S1 | Debian/Ubuntu com systemd e `apt` | o `diagnosticar` mostra; se não for, o `instalar` falha logo no `apt-get` sem mexer em nada |
| S2 | O que corre na VPS (memória do projeto diz que o núcleo de marketing hoje corre no computador do Marcelo, então a VPS pode ter pouco ou nada da Hour) | **autodescoberta**: serviços systemd que correm node/python/nginx/caddy/docker passam a ser vigiados |
| S3 | Bases de dados locais | **autodescoberta**: todo ficheiro `.db/.sqlite` com cabeçalho SQLite real em `/opt /srv /var/www /home /root` (fora de `node_modules`) entra no backup |
| S4 | Domínios com TLS | **autodescoberta**: `server_name` do nginx + `/etc/letsencrypt/live` |
| S5 | Portas públicas | **linha de base** = portas abertas no dia da instalação; qualquer porta nova depois gera alerta |
| S6 | Apps HOUR/HOURS guardam dados no Firebase, não na VPS | não muda o vigia; ver seção 4 |
| S7 | Canal de alertas = Telegram | segredo `TELEGRAM_*` no GitHub; sem ele os alertas ficam só no log e no resumo do workflow |
| S8 | Backup fora da VPS (B2/S3/Drive via rclone) | segredos `RCLONE_*` + `AGE_RECIPIENT`; sem eles o backup fica só local (cifrado não, mas com permissão 700 de root) |

Ajustes à autodescoberta, se um dia forem precisos, vão em `/etc/hour-vigia/vigia.env` (o workflow nunca o sobrescreve).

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

## 5. Instalar sem entrar na VPS

O que é preciso fazer **uma vez**, tudo fora da VPS:
1. No painel do provedor da VPS (não por SSH): adicionar uma chave SSH pública dedicada ao vigia (ou criar um utilizador com `sudo` sem senha só para ela).
2. No GitHub do `hour-cloud` > Settings > Secrets > Actions: `VPS_HOST`, `VPS_USER`, `VPS_SSH_KEY` (privada), `VPS_SSH_KNOWN_HOSTS` (impressão digital do servidor, para não aceitar um servidor falso). Opcionais: `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `AGE_RECIPIENT`, `RCLONE_DESTINO`, `RCLONE_CONF`, `HC_*`.
3. Actions > **vigia-vps** > Run workflow > `diagnosticar`. Só lê: mostra o que a autodescoberta encontrou e o estado de saúde, sem instalar nada.
4. Revisto o diagnóstico, Run workflow > `instalar`. Instala scripts e timers, grava os segredos com permissão 600, faz o primeiro backup e a primeira checagem. Correr de novo atualiza.

O workflow só aparece no GitHub depois de estar no branch padrão (`main`) do `hour-cloud`, que ainda não existe.

Chave do backup (`age`): gerada no computador do Marcelo, nunca na VPS. A pública vai para o segredo `AGE_RECIPIENT`; a privada fica num cofre e é a única forma de restaurar.

## 6. Testar

```bash
cd hour-cloud/vigia
./testes/correr.sh                                   # 16 casos, sem tocar no sistema
VIGIA_SEM_ENVIO=1 VIGIA_ESTADO=/tmp/v VIGIA_LOG=/tmp/v/log bin/saude.sh
VIGIA_SEM_ENVIO=1 VIGIA_ESTADO=/tmp/v VIGIA_LOG=/tmp/v/log bin/auditar-deps.sh ../../hour-agencia-nucleo
```

Códigos de saída de `saude.sh`: 0 tudo OK, 1 há alertas, 2 há críticos.
