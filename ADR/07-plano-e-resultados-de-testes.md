# T2 – Plano de testes e resultados reais (etapa 7)

Tudo abaixo foi **executado em 26/11/2026** na máquina do João (Windows + Docker Desktop), em modo **fakes** (iEducar e Moodle falsos em Python). Evidências: arquivos `resultado-validacao.txt`, `cenario3.txt`, `cenario4.txt`, `teste-monitor.txt`, `teste-sincronizador.txt`, `teste-publicador.txt` na raiz do projeto.

## 1. Plano (tipos de teste)
| Tipo | O que cobre | Como |
|---|---|---|
| Unitário | hash canônico, decisão CRIADA/ATUALIZADA/REPUBLICADA, resiliência, idempotência, retry/DLQ, regras do Moodle | `mvn test` em cada serviço |
| Integração/funcional | fluxo completo monitor → sincronizador → publicador → Moodle | `scripts/validar-casos.ps1` com fakes + compose |
| Falha/exceção | iEducar fora, Moodle fora, dois fora, resposta perdida, kill no meio | `validar-casos.ps1`, `cenarios/3`, `cenarios/4` |
| Persistência | estado por turma, snapshot, inbox | `/api/estado` após cada caso |
| Validação/entrada inválida | mensagem ilegível → DLQ | `TurmaAlteradaListenerTest`; cenário extra `7-mensagem-veneno` (não rodado) |
| Borda | varredura sem mudanças, versão obsoleta, duplicata | `VarreduraServiceTest`, `SincronizacaoServiceTest`, `ProcessadorComandoTest` |

## 2. Resultados

### Testes unitários (`mvn test`)
| Serviço | Testes | Resultado |
|---|---|---|
| monitor-ieducar | 30 | 0 falhas, `BUILD SUCCESS` |
| sincronizador | 18 | 0 falhas, `BUILD SUCCESS` |
| publicador-moodle | 59 | 0 falhas, `BUILD SUCCESS` |
(Os `ERROR` impressos no log são de cenários de falha **simulados** pelos próprios testes.)

### Casos de validação (`validar-casos.ps1`): 15 PASS / 0 FAIL
Cadastro com professor e aluno ✅ · atualização ✅ · sem duplicar ✅ · iEducar fora (FALHA 503 → circuito aberto → recuperou) ✅ · Moodle fora (DLQ=1 → reprocessar → convergiu) ✅ · os dois fora ✅ · health UP nos 3 serviços ✅.

### Cenário 3: resposta perdida
Falha injetada: Moodle criou o curso e a resposta "se perdeu". Resultado: comando foi para `retry-5s` (tentativa 2/3), reentregue, achou o curso por `idnumber`, turma `SINCRONIZADA`, `cursosCriados=0` (não duplicou), 1 usuário e 1 inscrição criados.

### Cenário 4: kill no meio
Publicador lento (1,5 s por chamada), `docker kill` no meio. A mensagem voltou à fila (`principal=1`), o serviço reiniciou e reprocessou; turma `SINCRONIZADA` com 5 usuários e 5 inscrições, `cursosCriados=0`, sem DLQ.

## 3. Limites e observações (honestidade)
- Rodamos com **fakes**; iEducar/Moodle reais não foram exercitados.
- Cenário 4 imprimiu `principal=1` também no fim. Pode ser leitura em cache do painel do RabbitMQ ou mensagem sem ack; **vale conferir em `http://localhost:15672`** antes da apresentação.
- Cenários 1, 2 (versões oficiais em script), 5, 6 e 7 não foram rodados; o 1 e o 2 foram cobertos de forma equivalente pelo `validar-casos.ps1`.
- A validação do professor no caso 1 é indireta (resumo: 2 usuários/2 inscrições).
