# T2 – Visão geral e decisões (etapas 1 e 2)

Projeto: integração iEducar → Moodle, reescrita em microsserviços (PUCRS, Projeto e Arquitetura de Software).
Tudo aqui foi conferido contra o código e os ADRs do projeto; o que foi **executado de verdade** está marcado com ✅ e vem do `resultado-validacao.txt` (26/11/2026, 15 PASS / 0 FAIL).

## 1. O que é o trabalho

No T1 a gente fez um **monólito** (Java 17 + Spring Boot) que lê turmas, alunos e professores do iEducar e cria cursos, usuários e inscrições no Moodle. O T2 pede para quebrar isso em **pelo menos 3 serviços**, cada um com seu banco, conversando por **mensagens** (RabbitMQ) e aguentando falhas.

### Requisitos do professor × onde estão

| Requisito | Onde está |
|---|---|
| ≥ 3 serviços, banco próprio, ninguém lê o banco do outro | `monitor-ieducar`, `sincronizador`, `publicador-moodle`; 3 Postgres no compose (ADR 0005) |
| Fluxo assíncrono por broker, eventos com nome/formato/versão | `TurmaAlterada.v1`, `SincronizarTurma.v1`, `TurmaSincronizada.v1` (`docs/contratos.md`) |
| Consumidores idempotentes, timeout, retry, circuit breaker, DLQ | tabelas `evento_processado` / `comando_processado`, Resilience4j, filas `retry-5s`, `retry-30s`, `dlq` (ADR 0003) |
| 4 cenários de falha reproduzíveis | `scripts/cenarios/1..4` (+ 5, 6, 7 extras) |
| Observabilidade | correlationId nos logs/mensagens, `/actuator/health`, Prometheus, Grafana, Jaeger |
| Tudo com um `docker compose up` | `docker-compose.yml` (RabbitMQ, 3 bancos, 3 serviços, iEducar/Moodle reais ou fakes) |
| Entregáveis | README, `docs/architecture.md`, 7 ADRs, `docs/failure-scenarios.md` |

### A interpretação de "Domain Modeling" está certa?

Sim. O professor pede para decompor **pelo domínio / capacidade de negócio**, não por tabela nem por camada. Aqui cada serviço é uma etapa do processo de integração (detectar → coordenar → aplicar), e cada um esconde o "segredo" do seu lado: o monitor conhece o formato do iEducar, o publicador conhece o do Moodle, o sincronizador conhece o mapeamento entre os dois.
Exemplo no código: o evento `TurmaAlterada` fala em *turma, aluno, professor* (vocabulário do domínio), não em JSON do iEducar. O `idnumber` `IEDUCAR-TURMA-<id>` é a regra de domínio que liga os dois mundos.

## 2. Arquitetura em uma figura

```
iEducar ──HTTP──▶ monitor-ieducar ──TurmaAlterada.v1──▶ sincronizador ──SincronizarTurma.v1──▶ publicador-moodle ──HTTP──▶ Moodle
 (fonte)          (snapshot/hash)    exchange topic        (mapeamento      exchange direct       (retry/DLQ,           (destino)
                       │             ieducar.eventos       + estado)            ▲                  idempotência)
                   monitor-db                              sincronizador-db     │                    publicador-db
                                                                   ◀──TurmaSincronizada.v1──────────┘
```

Fluxo em 6 passos: (1) monitor lê o iEducar e calcula um hash por turma; (2) se mudou, publica `TurmaAlterada` e **só depois do confirm do RabbitMQ** atualiza o snapshot; (3) sincronizador ignora evento repetido, guarda a turma como `ENVIADA` e manda o comando; (4) publicador aplica no Moodle (categoria → curso → usuários → inscrições), buscando sempre pelo `idnumber` antes de criar; (5) publicador devolve `TurmaSincronizada` (SUCESSO / PARCIAL / FALHA); (6) sincronizador grava o mapeamento e muda a turma para `SINCRONIZADA`.

✅ Executado: turma nova com 1 professor e 1 aluno saiu do iEducar fake e chegou ao Moodle fake; `/api/estado` mostrou `SINCRONIZADA`, 1 curso criado, 2 usuários, 2 inscrições.

## 3. Tecnologias

Java 17, Spring Boot 4.1.1, Spring AMQP, RabbitMQ 4, PostgreSQL 17 (um por serviço), Flyway (migrações), JdbcClient, Resilience4j (retry + circuit breaker, uso programático), Jackson 3, Actuator + Micrometer + Prometheus + Grafana, OpenTelemetry + Jaeger, JUnit 5, Docker Compose. Fakes em Python (`tools/fakes/fake_sistemas.py`) para ensaio sem iEducar/Moodle reais.

## 4. Decisões, uma por uma

Formato: **o quê / onde / por quê / prós e contras / alternativas / se mudar**.

### D1. Decompor por capacidade de negócio em 3 serviços (ADR 0001)
- **Onde:** os 3 módulos em `services/`.
- **Por quê:** ocultação de informação (cada serviço esconde um sistema externo), coesão (o que muda junto fica junto), acoplamento baixo (só mensagens), architecture quantum (3 implantações independentes), posse do estado.
- **Prós:** mudou a API do iEducar → mexe só no monitor; trocar o Moodle → só o publicador. **Contras:** mais operação (3 processos, 3 bancos, broker) e consistência eventual.
- **Alternativas rejeitadas:** por entidade (turma/aluno/professor — uma inscrição depende de curso E usuário, geraria conversa e problema de ordem), por camada técnica, mais de 3 serviços.
- **Se mudar:** dividir "mapeamento" de "estado" só aumentaria conversa; juntar tudo volta ao monólito.

### D2. RabbitMQ, mensagens assíncronas (ADR 0002)
- **Onde:** `RabbitConfig` de cada serviço, `Topologia` do publicador.
- **Por quê:** evita acoplamento temporal (se o Moodle cair, o monitor não trava). Três mensagens: evento (fato), comando (pedido), evento de resultado.
- **Prós:** serviços desacoplados, mensagens esperam na fila. **Contras:** consistência eventual, mais peças, entrega "pelo menos uma vez" exige idempotência.
- **Alternativas:** REST encadeado (cascata de falhas), Kafka (exagero para essa carga; RabbitMQ já tem TTL/DLQ), evento só com ID (obrigaria voltar ao iEducar).
- **Se mudar:** trocar para REST faria o cenário "Moodle fora" derrubar o monitor.

### D3. Evento completo (event-carried state transfer)
- **Onde:** `TurmaAlterada` leva turma + alunos + professores.
- **Por quê:** o consumidor não precisa chamar o iEducar de volta. **Contra:** mensagem maior e conteúdo a versionar.

### D4. Idempotência em todo consumidor
- **Onde:** `evento_processado(event_id)` no sincronizador (na mesma transação do efeito, `ON CONFLICT DO NOTHING`); `comando_processado(command_id)` no publicador; busca por `idnumber` no Moodle; ids determinísticos (`UUID.nameUUIDFromBytes`).
- **Por quê:** entrega "pelo menos uma vez" duplica mensagem. **Se mudar:** sem isso, reentrega cria curso duplicado.
- **Detalhe que o professor pode gostar:** bug real achado nos testes — o `eventId` do resultado FALHA era igual ao do SUCESSO e o sincronizador descartava o sucesso como duplicata; corrigido: FALHA usa UUID novo, SUCESSO/PARCIAL incluem o status no id (`EventIdResultadoTest`).

### D5. Publisher confirm + mandatory, snapshot só depois do confirm
- **Onde:** `RabbitEventoPublisher`, `VarreduraService`.
- **Por quê:** se publicar falhar, o snapshot não avança e a mudança é republicada na próxima varredura. **Alternativa:** outbox transacional (mais forte, mais complexo); aqui, duplicata é absorvida pela idempotência.

### D6. Hash SHA-256 canônico por turma (detecção de mudança por polling)
- **Onde:** `SnapshotHasher`, `SnapshotMontador`.
- **Por quê:** iEducar não emite eventos; comparar hash é barato e inclui os participantes (ordenados por id, para o hash não variar). **Contra:** polling tem latência (varredura periódica).

### D7. Resiliência: timeout + retry com backoff + circuit breaker (ADR 0003)
- **Onde:** `Resiliencia` (monitor), `MoodleResiliente` (publicador).
- **Parâmetros:** timeout 3 s/10 s; 3 tentativas com 0,5 s ×2; circuit breaker janela 6, falha ≥ 50 %, aberto 20 s.
- **Detalhe fino:** **criação no Moodle não tem retry dentro da chamada** (se o Moodle criou mas a resposta se perdeu, repetir duplicaria). A reentrega da mensagem recomeça pela busca por `idnumber`.
- ✅ Executado: com o iEducar fora, a varredura vira `FALHA` (HTTP 503), o circuito abre ("chamada recusada sem tentar a rede"), o monitor segue UP e se recupera ao voltar.

### D8. Retry por fila (TTL) + DLQ com reprocesso manual
- **Onde:** `Topologia`, `ProcessadorComando` (`MAX_TENTATIVAS = 3`), `DlqController` (`POST /api/dlq/reprocessar`).
- **Por quê:** falha longa (Moodle fora por minutos) pede **espera**, sem bloquear a fila principal. Tentativa 1 → `retry-5s`, 2 → `retry-30s`, 3 → `dlq` + resultado FALHA.
- ✅ Executado: Moodle fora → `dlq=1`; religou o Moodle → `{"reprocessadas":1}` → Moodle recebeu a atualização.

### D9. Um banco por serviço (ADR 0005)
- 3 Postgres separados, Flyway por serviço. **Contra:** sem transação distribuída; a coerência vem de idempotência + versão por turma + reprocesso. O estado (`ENVIADA → SINCRONIZADA/PARCIAL/FALHA`) fica visível em `GET /api/estado`.

### D10. Comando grosso por turma, sem saga (ADR 0007)
- Um `SincronizarTurma` por turma com o estado desejado completo. Seguro porque tudo é idempotente por `idnumber` e **nunca se apaga nada** (turma inativa → curso oculto; matrícula cancelada → inscrição suspensa), então não há o que compensar.
- **Contra:** comando grande em turma enorme, menos paralelismo, falha repete o comando inteiro.

### D11. Sem API Gateway e sem service mesh (ADR 0006)
- Não há cliente externo; o tráfego principal passa pelo broker (fora do alcance de um mesh); são só 3 serviços. Resiliência e telemetria ficam no código.

### D12. Arquitetura hexagonal em cada serviço, sem código compartilhado
- Pacotes `domain` (modelo + portas), `application` (serviços), `adapter` (in/out), `config`. Trocar RabbitMQ ou JDBC mexe só nos adapters. **Contra:** duplicação (cada serviço tem seu `Participante`, `Resumo` etc.), aceita de propósito para não acoplar.

### D13. Nomes em português sem acento, stack igual ao T1 (ADR 0004)
- Pedido do enunciado; Spring Boot 4.1.1 e Java 17 iguais ao T1 para reaproveitar clientes e testes.

### D14. Fakes em Python (iEducar/Moodle falsos)
- Permitido pelo kickoff; dá para ensaiar e derrubar sistemas na hora (`/__admin/down`). Os sistemas reais continuam disponíveis no compose.
