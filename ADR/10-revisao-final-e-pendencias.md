# T2 – Revisão final de consistência e pendências (etapa 10)

## Consistência conferida
| Verificação | Resultado |
|---|---|
| Nomes dos serviços/portas (monitor 8091, sincronizador 8092, publicador 8093) | consistentes entre README, compose, scripts e meus documentos |
| Mensagens `TurmaAlterada.v1`, `SincronizarTurma.v1`, `TurmaSincronizada.v1` e exchanges | consistentes entre ADR 0002, código e README |
| Fila principal e filas de retry/DLQ do publicador | `Topologia`/`RabbitConfig` batem com ADR 0003 e com o que vi nos testes |
| Nº de testes (30/18/59) | README original **bate** com o que rodou |
| Hexagonal por serviço, sem código compartilhado | confirmado pela estrutura de pacotes |
| README original × realidade | **divergia**: manda copiar `.env.example`, que não existe. README novo corrige |
| ADR 0003 diz "reprocesso manual" | confere com `/api/dlq/reprocessar` |
| Meus documentos × código | classes centrais lidas; classes triviais descritas pelo papel |

## Itens que NÃO conferi
- Modo real (iEducar e Moodle reais).
- Cenários 1 e 2 em sua versão de script oficial, 5, 6 e 7.
- Painéis Grafana/Jaeger/Prometheus e `LOG_FORMATO=json`.
- Todo o conteúdo de `docs/architecture.md`, `contratos.md`, `failure-scenarios.md`, `ROTEIRO_APRESENTACAO.md` (li ADRs 0001, 0002, 0003, 0005, 0006, 0007; 0004 não li).

## Pendências (em ordem de importância para hoje)
1. **Conferir o `principal=1`** do cenário 4 no painel do RabbitMQ.
2. **Ensaiar a demo uma vez** do começo ao fim (README novo, seção "Roteiro").
3. Atualizar o README no Git (você faz) e criar `.gitignore`.
4. Decidir como responder sobre "turma apagada do iEducar" (P3 do diagnóstico).
5. (Se sobrar tempo) rodar cenários 5, 6, 7 e abrir Grafana/Jaeger para ter print.
6. (Depois da entrega) corrigir P1–P7 em cópia, rerodar `mvn test` e `validar-casos.ps1`.

## Resultado das etapas
| Etapa | Entregável | Situação |
|---|---|---|
| 1 | `01-visao-geral-e-decisoes.md` | feito |
| 2 | idem (seção 4) | feito |
| 3 | `03-codigo-classe-por-classe.md` | feito |
| 4 | `04-diagnostico-do-projeto.md` | feito |
| 5 | `README_novo.md` | feito (você atualiza no Git) |
| 6 | `06-tutorial-windows-vscode.md` | feito |
| 7 | `07-plano-e-resultados-de-testes.md` | feito, com resultados reais |
| 8 | `08-casos-de-uso.md` | feito, com PlantUML |
| 9 | `09-estudo-e-perguntas-do-professor.md` | feito |
| 10 | este arquivo | feito |
| extra | `00-guia-para-apresentar.md` | feito |
