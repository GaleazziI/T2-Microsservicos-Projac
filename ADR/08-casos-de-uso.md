# T2 – Casos de uso (etapa 8)

Legenda de situação: **Implementado e testado** = rodei de verdade (`resultado-validacao.txt`, 26/11/2026, 15 PASS / 0 FAIL); **Implementado** = existe no código mas não rodei; **Pendente** = não existe/precisa ajuste.

Atores: **Secretaria/iEducar** (sistema que origina os dados), **Agendador** (temporizador do monitor), **Operador** (quem chama a API operacional/demo), **Moodle** (sistema destino), **RabbitMQ** (infra).

## Diagrama (PlantUML)

```plantuml
@startuml
left to right direction
actor "Secretaria\n(iEducar)" as SEC
actor "Agendador" as AGE
actor "Operador" as OPE
actor "Moodle" as MOO

rectangle "Integração iEducar → Moodle" {
  usecase "UC01 Cadastrar turma\n(com professor e aluno)" as UC01
  usecase "UC02 Atualizar turma" as UC02
  usecase "UC03 Tratar iEducar fora do ar" as UC03
  usecase "UC04 Tratar Moodle fora do ar" as UC04
  usecase "UC05 Tratar os dois fora do ar" as UC05
  usecase "UC06 Reprocessar DLQ" as UC06
  usecase "UC07 Consultar estado" as UC07
  usecase "UC08 Varredura completa" as UC08
}
SEC --> UC01
SEC --> UC02
AGE --> UC01
AGE --> UC02
OPE --> UC06
OPE --> UC07
OPE --> UC08
UC01 --> MOO
UC02 --> MOO
UC03 ..> UC01 : <<extend>>
UC04 ..> UC01 : <<extend>>
UC05 ..> UC03 : <<include>>
UC05 ..> UC04 : <<include>>
UC04 ..> UC06 : <<include>>
@enduml
```

## UC01 – Cadastrar turma com professor e aluno
- **Atores:** Secretaria (cadastra no iEducar), Agendador ou Operador (dispara varredura), Moodle.
- **Pré-condições:** serviços e RabbitMQ no ar; iEducar e Moodle acessíveis; turma pertence a um curso já existente no iEducar.
- **Pós-condições:** existe no Moodle uma categoria (curso do iEducar), um curso (`IEDUCAR-TURMA-<id>`), usuários do professor e do aluno (`IEDUCAR-SERVIDOR-<id>`, `IEDUCAR-ALUNO-<id>`) e as inscrições; sincronizador mostra a turma `SINCRONIZADA`.
- **Fluxo principal:**
  1. Secretaria cadastra turma, vincula professor e matricula aluno no iEducar.
  2. A varredura (agendada ou `POST /api/varreduras`) lê turmas, matrículas e vínculos.
  3. Monitor calcula o hash; sem snapshot → mudança `CRIADA`.
  4. Monitor publica `TurmaAlterada.v1` e aguarda o confirm; salva o snapshot.
  5. Sincronizador registra o `eventId`, grava `ENVIADA` (versão 1) e publica `SincronizarTurma.v1`.
  6. Publicador busca por `idnumber`, cria categoria, curso, usuários e inscrições no Moodle; grava o comando processado.
  7. Publicador publica `TurmaSincronizada.v1` (SUCESSO) com ids do Moodle.
  8. Sincronizador grava mapeamento e passa a turma para `SINCRONIZADA`.
- **Fluxos alternativos:** A1 turma sem alunos/professores → só categoria e curso. A2 aluno sem e-mail/e-mail inválido → e-mail de contingência. A3 turma inativa → curso criado oculto.
- **Fluxos de exceção:** E1 um aluno falha por regra de negócio → resultado PARCIAL, demais itens aplicados. E2 mensagem repetida → ignorada (idempotência). E3 falhas de infraestrutura → UC03/UC04/UC05.
- **Regras de negócio:** idempotência por `idnumber`; nunca apagar no Moodle; professor e aluno entram com papéis distintos; snapshot só avança após confirm.
- **Situação: Implementado e testado** ✅ (turma 6 "Turma Validacao": 1 curso, 2 usuários, 2 inscrições, estado `SINCRONIZADA`). Observação: a checagem do teste confere nome da turma e do aluno no Moodle; o professor foi confirmado pelo resumo (2 usuários/2 inscrições), não por checagem separada.

## UC02 – Atualizar turma
- **Atores:** Secretaria, Agendador/Operador, Moodle.
- **Pré-condição:** turma já sincronizada (UC01).
- **Pós-condição:** Moodle reflete a alteração; **sem duplicar** curso; estado com `versao + 1`.
- **Fluxo principal:** 1. Secretaria renomeia a turma (ou muda participantes). 2. Varredura calcula hash diferente → `ATUALIZADA`. 3. Evento → comando → publicador acha o curso pelo `idnumber` e chama `atualizarCurso`. 4. Resultado SUCESSO → `SINCRONIZADA` na versão nova.
- **Alternativos:** A1 matrícula cancelada → inscrição **suspensa**. A2 turma inativada → curso **oculto**. A3 nada mudou → varredura publica 0 eventos.
- **Exceção:** comando de versão menor que a aplicada → descartado como obsoleto.
- **Regras:** estado desejado completo no comando; versão por turma.
- **Situação: Implementado e testado** ✅ (renomear → "Renomeada" no Moodle; varredura seguinte: `eventosPublicados=0`, `turmasInalteradas=4`). Cancelar matrícula/inativar turma: **Implementado**, não rodei.

## UC03 – iEducar fora do ar
- **Atores:** Agendador/Operador, iEducar (indisponível).
- **Pós-condição:** nenhuma mensagem enviada; varredura registrada como `FALHA`; ao voltar, a integração retoma sozinha.
- **Fluxo:** 1. Varredura chama o iEducar → 503/timeout. 2. Retry com backoff (0,5 s, 1 s). 3. Falhas seguidas abrem o circuit breaker. 4. Varreduras seguintes falham na hora ("circuito aberto"). 5. iEducar volta; após ~20 s o circuito vai a meio-aberto e fecha. 6. Varredura volta a `SUCESSO`.
- **Regra:** sem leitura confiável não se publica nada.
- **Situação: Implementado e testado** ✅ (3 varreduras `FALHA`: HTTP 503 e depois "circuito aberto"; monitor UP; recuperou).

## UC04 – Moodle fora do ar
- **Atores:** Operador, Moodle (indisponível).
- **Fluxo:** 1. Atualização chega ao publicador. 2. Chamada ao Moodle falha → retry em memória → circuito abre. 3. Comando vai para `retry-5s`, depois `retry-30s`, depois `dlq`; publicador emite resultado `FALHA`; sincronizador mostra `FALHA`. 4. Moodle volta. 5. Operador chama `POST /api/dlq/reprocessar`. 6. Comando reaplicado → `SUCESSO` → `SINCRONIZADA`.
- **Regras:** DLQ não bloqueia as outras mensagens; reprocesso é manual de propósito.
- **Situação: Implementado e testado** ✅ (`dlq=1`, `reprocessadas:1`, Moodle recebeu "Turma Com Moodle Fora"). Observação: no log do teste os contadores das filas de retry estavam em 0 no momento da leitura (a mensagem já tinha chegado à DLQ).

## UC05 – Os dois sistemas fora do ar
- **Fluxo:** 1. Derrubar iEducar e Moodle. 2. Varredura falha (`FALHA`, 503). 3. Serviços continuam UP (saúde não depende dos externos). 4. Religar os dois; varreduras voltam a `SUCESSO`; reprocessar DLQ se houver; Moodle converge.
- **Situação: Implementado e testado** ✅ (health UP nos 3 serviços; Moodle convergiu para "Turma Ambos Fora"). Limite: no teste, o iEducar ficou fora e **nenhum evento foi publicado** na janela dos dois fora; a convergência veio depois que voltaram.

## UC06 – Reprocessar DLQ
- **Ator:** Operador. **Fluxo:** `POST /api/dlq/reprocessar` devolve as mensagens da DLQ à fila principal (`x-tentativa=1`). **Situação:** Implementado e testado ✅ (no UC04).

## UC07 – Consultar estado
- **Ator:** Operador. `GET /api/estado`, `/api/estado/{turmaId}`, `/api/mapeamentos` (sincronizador); `/api/varreduras/ultima`, `/api/snapshots` (monitor); `/api/comandos` (publicador). **Situação:** estado e última varredura testados ✅; mapeamentos/snapshots/comandos: Implementado.

## UC08 – Varredura completa
- **Ator:** Operador. `POST /api/varreduras/completa` republica todas as turmas (`REPUBLICADA`), mesmo sem mudança. **Situação:** usada no teste para zerar o cenário (turmas republicadas → sincronizador ficou com as 4 turmas `SINCRONIZADA`) ✅.

## Exigido pelo professor × implementado × pendente
| Item | Exigido | Situação |
|---|---|---|
| Cenário 1 iEducar fora | sim | testado ✅ |
| Cenário 2 Moodle fora | sim | testado ✅ |
| Cenário 3 resposta perdida | sim | testado ✅ (`cenario3.txt`: curso já existia ao reexecutar, `cursosCriados=0`, estado `SINCRONIZADA`) |
| Cenário 4 reinício no meio | sim | testado ✅ (`cenario4.txt`: `docker kill` no publicador, reentrega, `SINCRONIZADA`) |
| Turma que sumiu do iEducar publicada como inativa | sim (enunciado) | **Pendente / a confirmar** (candidato a correção) |
| Cadastro com professor+aluno, atualização, dois fora | pedido do João | testado ✅ |
