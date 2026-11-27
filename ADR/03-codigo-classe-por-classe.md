# T2 – O código explicado (etapa 3)

Cada serviço segue a mesma estrutura hexagonal: `domain` (modelo + portas), `application` (casos de uso), `adapter` (in = entra, out = sai), `config`.
Pacote base: `com.pucrs.<servico>` (`monitorieducar`, `sincronizador`, `publicadormoodle`).

> Nota de honestidade: as classes centrais (marcadas ★) foram lidas linha a linha. Records e exceções triviais estão descritos pelo papel e pelos campos que o nome e o uso indicam.

---

## Visão geral do fluxo no código

```
VarreduraAgendada / VarreduraController ──▶ VarreduraService ──▶ SnapshotMontador ──▶ IEducarApiClient (via IEducarPort)
                                                  │                                      (timeout/retry/CB em Resiliencia)
                                                  ├─▶ SnapshotHasher (SHA-256)  ─▶ JdbcSnapshotRepository
                                                  └─▶ RabbitEventoPublisher ──TurmaAlterada.v1──▶
TurmaAlteradaListener ──▶ SincronizacaoService ──▶ JdbcEventoProcessadoRepository / JdbcTurmaSincronizacaoRepository
                                                  └─▶ RabbitComandoPublisher ──SincronizarTurma.v1──▶
ComandoListener ──▶ ProcessadorComando ──▶ SincronizadorTurma ──▶ MoodleResiliente ──▶ MoodleWsClient (HTTP)
                         └─▶ RabbitMensageria ──TurmaSincronizada.v1──▶ TurmaSincronizadaListener ──▶ SincronizacaoService
```

---

## 1. monitor-ieducar (detecta mudanças)

### application
- **★ `VarreduraService`** (implementa `VarreduraUseCase`). Coração do serviço. `varrer(tipo)`: tenta um `ReentrantLock` (se já há varredura, lança `VarreduraEmAndamentoException`), gera o `correlationId` (UUID) e põe no MDC. `executar`: registra a varredura no banco, lê tudo via `SnapshotMontador`, e para cada turma calcula o hash, compara com o snapshot e `decidir()`: COMPLETA → `REPUBLICADA`; sem snapshot → `CRIADA`; hash diferente → `ATUALIZADA`; igual → ignora. Publica o evento; **só se o publish for confirmado** chama `snapshots.salvar`. Se a leitura do iEducar falhar, status `FALHA` e nada é publicado; se alguma publicação falhar, `PARCIAL`. Importância: é onde estão as garantias "não perde mudança" e "não publica com dado ruim".
- **★ `SnapshotMontador`**: monta a lista de `TurmaSnapshot` (turma + alunos + professores) juntando turmas, matrículas e vínculos de professores lidos pela porta `IEducarPort`. Métodos privados `juntar`/`lista` deduplicam participantes por id.
- **★ `SnapshotHasher`**: texto canônico da turma (campos separados por `\u001F`, linhas por `\n`, participantes **ordenados por id**, nulos viram vazio, booleanos 1/0) e SHA-256 em hex. Ordenar é o que impede hash diferente só porque a API devolveu em outra ordem.

### domain/model (records imutáveis)
`Turma`, `Curso`, `Aluno`, `Professor`, `Participante` (id, nome, email, ativo), `Matricula`, `VinculoProfessor`, `TurmaSnapshot` (turma + listas), `EventoTurmaAlterada` (eventId, correlationId, ocorridoEm, mudança, hash, snapshot), `RegistroSnapshot` (o que está guardado no banco), `ResultadoVarredura`, e enums `StatusVarredura` (SUCESSO/PARCIAL/FALHA), `TipoMudanca` (CRIADA/ATUALIZADA/REPUBLICADA), `TipoVarredura` (INCREMENTAL/COMPLETA).

### domain/port
- `in/VarreduraUseCase`: `varrer`, `ultimaVarredura`, `snapshots`.
- `out/IEducarPort` (listar turmas, matrículas, vínculos), `PublicadorEventosPort`, `SnapshotRepositoryPort`, `VarreduraRepositoryPort`, `MetricasPort`.

### domain/exception
`SistemaExternoException` (base), `SistemaIndisponivelException` (rede/timeout/5xx — **é a que o retry e o circuit breaker tratam**), `PublicacaoFalhouException`, `VarreduraEmAndamentoException`.

### adapter/in
- `scheduler/VarreduraAgendada`: `@Scheduled(fixedDelay = monitor.intervalo, initialDelay = monitor.atraso-inicial)` chama `varrer(INCREMENTAL)`.
- `web/VarreduraController` (`/api`): `POST /varreduras`, `POST /varreduras/completa`, `GET /varreduras/ultima`, `GET /snapshots`.

### adapter/out
- **★ `ieducar/IEducarApiClient`**: fala com a API REST (Bearer, paginação com `show`) e a API legada de servidor. Usa o `ativo` de `enrollments[]` (o da raiz da matrícula não vale). Todo acesso passa por `chamar(...)`, que mede duração, loga `[HTTP-OUT]` e converte erro de rede/5xx em `SistemaIndisponivelException`.
- **`ieducar/Resiliencia`**: monta `Retry` (backoff exponencial) por fora e `CircuitBreaker` por dentro (Resilience4j, programático). Loga `[RETRY]` e `[CIRCUITO]`.
- **★ `messaging/RabbitEventoPublisher`**: serializa o envelope, define `message_id`, `type=TurmaAlterada.v1`, `correlation_id`, persistente; espera o publisher confirm (timeout 5 s) e trata mensagem não roteada (returns) como falha → `PublicacaoFalhouException`.
- `messaging/EnvelopeTurmaAlterada`: formato JSON do envelope (eventId, tipo, versao, ocorridoEm, correlationId, origem, dados).
- `persistence/JdbcSnapshotRepository` (tabela `turma_snapshot`), `JdbcVarreduraRepository` (tabela `varredura`; ⚠ `ultima()` devolve 0 em "inalteradas/falhas" — ver diagnóstico), `metrics/MicrometerMetricas`.

### config
`IEducarConfig` (RestClient + timeouts), `IEducarProperties`, `MonitorProperties`, `ResilienciaProperties`, `RabbitConfig` (exchange `ieducar.eventos`, routing key `turma.alterada`, confirms/returns).

---

## 2. sincronizador (dono do mapeamento e do estado)

### application
- **★ `SincronizacaoService`** (implementa `ProcessarMensagensUseCase`):
  - `processarTurmaAlterada`: dentro de uma **transação** (`Transacao`): registra o `eventId` em `evento_processado` (se já existia → `DUPLICADA`, log `[IDEMPOTENCIA]`), grava a turma como `ENVIADA` com nova `versao` (`registrarEnvio`), monta o `ComandoSincronizar` com `commandId` determinístico e publica. Se o publish falhar a transação desfaz, e a mensagem volta.
  - `processarResultado`: idem para `TurmaSincronizada`; `registrarResultado` só aplica se a `versao` não for obsoleta (senão `OBSOLETA`); salva os `mapeamentos` e atualiza estado/resumo/erro.
- `ConsultaService` (implementa `ConsultaEstadoUseCase`): leitura para o `EstadoController`.

### domain/model
`EventoTurmaAlterada`, `DadosTurma`, `TurmaInfo`, `Participante`, `ComandoSincronizar` (commandId, correlationId, versao, dados), `ResultadoSincronizacao` (eventId, turmaId, versao, status → `estado()`, ids Moodle, resumo, mapeamentos, erros, tentativas), `Resumo` (cursosCriados, usuariosCriados, inscricoesCriadas…), `MapeamentoItem` (tipo, ieducarId, moodleId, idnumber), `TurmaSincronizacao` (estado atual por turma), enums `EstadoSincronizacao` (ENVIADA/SINCRONIZADA/PARCIAL/FALHA) e `ResultadoProcessamento` (PROCESSADA/DUPLICADA/OBSOLETA). **`IdsDeterministicos.commandId`** = `UUID.nameUUIDFromBytes("cmd:" + eventId)`: o mesmo evento sempre gera o mesmo comando → o publicador reconhece a duplicata.

### domain/port
`in/ProcessarMensagensUseCase`, `in/ConsultaEstadoUseCase`; `out/ComandoPublisher`, `EventoProcessadoRepository`, `MapeamentoRepository`, `TurmaSincronizacaoRepository`, `Transacao`. Exceção `PublicacaoException`.

### adapter/in
- **★ `messaging/TurmaAlteradaListener`**: `@RabbitListener` na fila de `TurmaAlterada`. Põe o `correlationId` no MDC, chama `EnvelopeParser`; mensagem ilegível → `AmqpRejectAndDontRequeueException` (vai direto para a DLQ, sem tentativas inúteis); válida → `PoliticaDeTentativas.executar` (3 tentativas, 1 s) → esgotou, rejeita sem requeue → DLQ. Conta métrica `integracao.mensagens.consumidas`.
- `messaging/TurmaSincronizadaListener`: mesmo padrão para o resultado.
- `messaging/EnvelopeParser` + `Envelope` + `MensagemInvalidaException`: validam tipo/versão e leem o JSON de forma **tolerante** (ignoram campos desconhecidos).
- `messaging/PoliticaDeTentativas`: retry manual no consumidor (opção do ADR 0003).
- `web/EstadoController` (`/api`): `GET /estado`, `GET /estado/{turmaId}`, `GET /mapeamentos`.

### adapter/out
`messaging/RabbitComandoPublisher` (publica `SincronizarTurma.v1` no exchange `sincronizacao.comandos` com confirm/mandatory), `persistence/JdbcEventoProcessadoRepository`, `JdbcMapeamentoRepository`, `JdbcTurmaSincronizacaoRepository`, `JdbcTransacao` (envolve `TransactionTemplate`).

### config
`RabbitConfig` (declara `ieducar.eventos`, fila de TurmaAlterada, `moodle.eventos`, fila de resultados, DLX/DLQs; ⚠ declara só o exchange dos comandos, não a fila), `JsonConfig` (Jackson tolerante).

---

## 3. publicador-moodle (aplica no Moodle)

### application
- **★ `ProcessadorComando`**: `processar(comando, tentativa)`: (1) se `command_id` já foi concluído → reenvia o resultado salvo e **não toca no Moodle**; (2) se a versão é menor que a maior já processada → descarta como obsoleto; (3) chama `SincronizadorTurma.aplicar`; (4) `SistemaIndisponivelException` ou erro inesperado → `falhaTransitoria`: tentativa 1 → `retry-5s`, 2 → `retry-30s`, 3 (`MAX_TENTATIVAS`) → `dlq` + publica resultado `FALHA`; (5) sucesso/parcial → salva em `comando_processado` e publica o resultado. `rejeitarIlegivel` manda corpo ilegível direto à DLQ.
- **★ `SincronizadorTurma.aplicar`**: ordem categoria → curso → participantes. `garantirCategoria` e curso: busca por `idnumber`, cria se não existe; `atualizarCursoSeNecessario` (nome/visibilidade; turma inativa oculta o curso); `sincronizarParticipantes` lista inscritos ativos e aplica aluno (papel estudante) e professor; item que falha por regra de negócio vai para `erros` e o status vira PARCIAL, sem derrubar a turma; matrícula cancelada/vínculo removido → inscrição **suspensa**; e-mail inválido → e-mail de contingência. `dividirNome` quebra nome em primeiro/sobrenome.
- `AdministracaoService` (suporte aos controllers de DLQ/comandos), `ComandoRecebido` (comando + ids), `OpcoesMoodle` (papéis, e-mail de contingência).

### domain
`model`: `TurmaComando`, `TurmaDados`, `Participante`, `ResultadoSincronizacao` (com `falha(...)` e `comTentativas`), `Resumo`, `Mapeamento`, `StatusSincronizacao` (SUCESSO/PARCIAL/FALHA), `ComandoProcessado`, `CursoMoodle`, `UsuarioMoodle`, `NovoUsuarioMoodle`. `port/out`: `MoodlePort`, `MensageriaPort`, `ComandoRepositorio`, `DlqPort`, `Metricas`, e o enum `Destino` (RETRY_5S, RETRY_30S, DLQ). `exception`: `MoodleException` (erro de negócio, sem retry), `SistemaIndisponivelException`, `SistemaExternoException`, `FalhaDePublicacaoException`.

### adapter/in
- **★ `messaging/ComandoListener`**: lê o header `x-tentativa` (padrão 1), parseia com `ComandoParser`; ilegível → `rejeitarIlegivel`; senão `processar`. Reentrega se o serviço cair antes do ack.
- `messaging/ComandoParser`, `ComandoIlegivelException`.
- `web/DlqController` (`POST /api/dlq/reprocessar`), `ComandosController` (`GET /api/comandos`), `FalhasController` (`/api/falhas`: injeção de falha).

### adapter/out
- **★ `moodle/MoodleWsClient`**: HTTP para os Web Services do Moodle (`core_course_*`, `core_user_*`, `enrol_*`…). Como o Moodle responde 200 até em erro, detecta o JSON `exception`. Token recusado/rede/5xx → `SistemaIndisponivelException`.
- **★ `moodle/MoodleResiliente`**: decorator sobre `MoodlePort`: `executar` (retry + circuit breaker + injeção de falha) para leituras/atualizações/inscrições; **`criar`** (só timeout + circuit breaker) para `criarCategoria/criarCurso/criarUsuario`.
- **`moodle/FalhaInjetavel`**: só ativa com `FALHA_INJETAVEL=true`; `indisponivel`, `perderRespostaNaCriacao(n)` (executa a criação e "perde" a resposta), `latenciaMs`.
- **★ `messaging/RabbitMensageria`**: `publicarResultado` (eventId determinístico para SUCESSO/PARCIAL, novo UUID para FALHA), `reenfileirar` (header `x-tentativa`, destino por `Destino`), `enviarIlegivelParaDlq`.
- `messaging/RabbitDlq` (lê/devolve mensagens da DLQ), `persistence/JdbcComandoRepositorio` (`comando_processado`), `metrics/MicrometerMetricas`.

### config
**`Topologia`** (nomes: `publicador-moodle.comandos`, `.retry-5s`, `.retry-30s`, `.dlq`; `HEADER_TENTATIVA = x-tentativa`), `RabbitConfig` (declara filas com TTL e dead-letter de volta para a principal), `AppConfig` (beans: circuit breaker com `automaticTransitionFromOpenToHalfOpenEnabled`, retry, cliente HTTP), `MoodleProperties`, `ResilienciaProperties`, `JsonSupport`.

---

## 4. Outros arquivos que fazem parte do todo
`docker-compose.yml` (infra + serviços + observabilidade), `docker/ieducar` e Moodle reais do T1, `tools/fakes/fake_sistemas.py`, `scripts/` (subir, cenários, acompanhar, status), `observabilidade/` (Prometheus, Grafana), migrações `V1__*.sql` em cada serviço, `docs/`.
