# T2 – Diagnóstico do estado do projeto (etapa 4)

Feito **sem alterar o ZIP original nem o código**. Fontes: leitura do código/docs + execução real em 26/11/2026 (fakes; `mvn test`; `validar-casos.ps1`; cenários 3 e 4).
Classificação: **Concluído** (funciona e vi rodar) · **Concluído, não verificado em execução** · **Precisa de ajustes** · **Não implementado** · **Não foi possível verificar**.

## 1. Resumo
O projeto está **funcional**: compila, os 107 testes unitários passam (30 + 18 + 59), o compose sobe com fakes e os fluxos principais e de falha convergem. Não achei erro de compilação, import errado nem dependência faltando (o build com Maven rodou nos 3 serviços). Os problemas são pequenos e de borda.

## 2. Por item

| Área | Situação | Evidência |
|---|---|---|
| Compilação e testes dos 3 serviços | **Concluído** | `BUILD SUCCESS`; 30/18/59 testes, 0 falhas |
| `docker compose` com fakes sobe tudo | **Concluído** | `subir-com-fakes.ps1` + health UP nos 3 |
| Fluxo cadastro turma + professor + aluno | **Concluído** | 1 curso, 2 usuários, 2 inscrições, `SINCRONIZADA` |
| Atualização sem duplicar | **Concluído** | nome novo no Moodle; varredura seguinte 0 eventos |
| iEducar fora (timeout/retry/CB) | **Concluído** | `FALHA` 503 → "circuito aberto" → recuperou |
| Moodle fora (retry → DLQ → reprocesso) | **Concluído** | `dlq=1` → `reprocessadas:1` → convergiu |
| Os dois fora | **Concluído** | health UP; convergiu depois |
| Cenário 3 resposta perdida | **Concluído** | `cursosCriados=0`, 1 curso só |
| Cenário 4 reinício no meio | **Concluído** | `docker kill` → reentrega → `SINCRONIZADA` |
| Cenários 5, 6, 7 (extras) | **Concluído, não verificado em execução** | scripts existem; não rodei |
| iEducar e Moodle **reais** (modo A) | **Não foi possível verificar** | não rodei; build do iEducar demora e depende de GitHub/Composer |
| Observabilidade (Prometheus/Grafana/Jaeger) | **Concluído, não verificado em execução** | arquivos e compose ok (`compose config` passa); não abri os painéis |
| Logs em JSON (`LOG_FORMATO=json`) | **Concluído, não verificado em execução** | só vi o formato texto |
| `docs/` e ADRs | **Concluído** | 7 ADRs, architecture, contratos, failure-scenarios, roteiro; coerentes com o código nas partes que conferi |

## 3. Problemas e ajustes encontrados

| # | Problema | Gravidade | Classificação | Detalhe |
|---|---|---|---|---|
| P1 | **`.env.example` não existe**, mas o README manda `Copy-Item .env.example .env` e lista o arquivo na árvore | Baixa (o compose funciona com os padrões) | Precisa de ajustes | Quem seguir o README ao pé da letra recebe erro. Solução: criar o arquivo ou tornar o passo opcional (o README novo já faz isso) |
| P2 | **Não há `.gitignore`** | Baixa | Precisa de ajustes | Risco de commitar `target/`, `.env`, logs. Sugestão no fim deste arquivo |
| P3 | **Turma que some do iEducar não é publicada como inativa.** `VarreduraService` só percorre as turmas lidas; não compara com os snapshots antigos | Média (o enunciado do T2 cita "turma que sumiu é publicada como inativa") | Não implementado | Turma só *inativada* (ativa=0) funciona (curso fica oculto). Turma *apagada* do iEducar nunca gera evento. Ressalva honesta na apresentação |
| P4 | **`JdbcVarreduraRepository.ultima()` devolve 0** em `turmasInalteradas` e `falhasPublicacao` | Baixa | Precisa de ajustes | O `POST /api/varreduras` devolve os números certos, mas `GET /api/varreduras/ultima` mostra 0 nesses dois campos (a tabela não guarda) |
| P5 | **Fila de comandos só é declarada pelo publicador.** O sincronizador declara só o exchange | Baixa | Precisa de ajustes | Se o sincronizador publicar antes do publicador ter subido, a mensagem é *não roteada*; como há `mandatory`, vira falha e é repetida (não se perde silenciosamente). No compose o risco é pequeno. Corrigir: declarar a fila também no sincronizador |
| P6 | **Publicador sem `default-requeue-rejected=false`** (o sincronizador tem) | Baixa | Precisa de ajustes | Erro não tratado no listener pode reenfileirar a mesma mensagem em laço. Mensagem ilegível já é tratada à parte; o risco é um erro inesperado ao publicar o resultado |
| P7 | **Divergência de nome no `FalhaDePublicacaoException`**: o texto diz que "deve repetir (requeue)", mas o comportamento depende da config acima | Baixa | Precisa de ajustes | Documentar/ajustar junto com P6 |
| P8 | **Contador `principal=1` no fim do cenário 4** | A conferir | Não foi possível verificar | Pode ser leitura em cache do painel; conferir no RabbitMQ (15672) |
| P9 | **APIs operacionais sem autenticação** | Aceito | Decisão documentada | ADR 0006; ambiente acadêmico |
| P10 | **Teste do caso 1 não valida o professor separadamente** | Baixa | Limite do *meu* script | O resumo mostra 2 usuários/2 inscrições |

## 4. O que NÃO é problema (para não se assustar)
- Linhas `ERROR` no log de `mvn test`: são falhas **simuladas** de propósito.
- Acentos quebrados em `resultado-validacao.txt`: é codificação do arquivo gerado pelo PowerShell, não do sistema.
- Fakes no lugar dos sistemas reais: permitido pelo kickoff, e o compose tem o modo real.

## 5. Correções: decisão
Como a apresentação é **hoje** e o sistema está funcionando, **não alterei código**. As correções P1–P7 são pequenas e podem ser feitas depois, em cópia do projeto, com os testes rodando de novo. P1 já está tratado no README novo.

### `.gitignore` sugerido (P2)
```
target/
.env
*.log
.idea/
.vscode/
resultado-validacao.txt
cenario*.txt
teste-*.txt
```
