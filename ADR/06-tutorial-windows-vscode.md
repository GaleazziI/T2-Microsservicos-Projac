# Tutorial: rodar o T2 no Windows com VS Code

## 1. Antes de começar
1. Instale/abra o **Docker Desktop** e espere o ícone ficar verde ("Engine running").
2. Se o ambiente do T1 estiver rodando, pare: na pasta do T1, `docker compose down`.
3. (Só para testes unitários) JDK 17 e Maven. Para rodar o sistema não precisa.

## 2. Abrir o projeto no VS Code
1. VS Code → **File → Open Folder** → `C:\Users\Joao0\Projac\t2-Microsservicos_Projarc-main`.
2. **Terminal → New Terminal** (abre o PowerShell já na pasta). Confira com `pwd`.
3. Se bloquear scripts: `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass`.

## 3. Subir tudo (com fakes)
```powershell
.\scripts\subir-com-fakes.ps1
```
Primeira vez: alguns minutos (compila os 3 serviços). No fim, rode:
```powershell
docker compose ps
```
Esperado: `monitor-ieducar`, `sincronizador`, `publicador-moodle` `healthy`, e os containers `fake-ieducar` e `fake-moodle` rodando.

Teste rápido de saúde:
```powershell
Invoke-RestMethod http://localhost:8091/actuator/health
```
Esperado: `status: UP`.

## 4. Segundo terminal para logs
No VS Code, clique no **+** do terminal (ou `Ctrl+Shift+ç`) e rode:
```powershell
.\scripts\acompanhar.ps1
```
Deixe aberto durante a demo.

## 5. Fazer uma sincronização
```powershell
Invoke-RestMethod -Method Post http://localhost:8091/api/varreduras
Invoke-RestMethod http://localhost:8092/api/estado
```
Esperado: `estado: SINCRONIZADA` para as turmas.

## 6. Os casos que o professor vai ver
**Cadastro de turma com professor e aluno**
```powershell
Invoke-RestMethod "http://localhost:8080/__admin/nova-turma?curso=1&nome=Turma+Demo"
# pegue o id da turma nova: Invoke-RestMethod http://localhost:8080/__admin/estado
Invoke-RestMethod "http://localhost:8080/__admin/adicionar-professor?turma=<ID>&nome=Prof+Demo&email=prof@ex.com"
Invoke-RestMethod "http://localhost:8080/__admin/adicionar-aluno?turma=<ID>&nome=Aluno+Demo&email=aluno@ex.com"
Invoke-RestMethod -Method Post http://localhost:8091/api/varreduras
Invoke-RestMethod http://localhost:8081/__admin/estado
```
**Atualização**
```powershell
Invoke-RestMethod "http://localhost:8080/__admin/renomear-turma?id=<ID>&nome=Turma+Demo+Renomeada"
Invoke-RestMethod -Method Post http://localhost:8091/api/varreduras
```
**iEducar fora**
```powershell
Invoke-RestMethod "http://localhost:8080/__admin/down?seconds=0"
1..3 | % { Invoke-RestMethod -Method Post http://localhost:8091/api/varreduras; Start-Sleep 2 }
Invoke-RestMethod "http://localhost:8080/__admin/up"
```
**Moodle fora**
```powershell
Invoke-RestMethod "http://localhost:8081/__admin/down?seconds=0"
Invoke-RestMethod "http://localhost:8080/__admin/renomear-turma?id=<ID>&nome=Mudanca+Com+Moodle+Fora"
Invoke-RestMethod -Method Post http://localhost:8091/api/varreduras
# espere ~45 s; veja http://localhost:15672 (filas retry-5s, retry-30s, dlq)
Invoke-RestMethod "http://localhost:8081/__admin/up"
Invoke-RestMethod -Method Post http://localhost:8093/api/dlq/reprocessar
```
**Os dois fora:** derrube os dois (`down?seconds=0` nas portas 8080 e 8081), faça uma mudança, varra, confira que os `/actuator/health` seguem `UP`, depois suba os dois e reprocesse a DLQ.

Tudo isso já está automatizado em `.\scripts\validar-casos.ps1`.

## 7. Testes unitários
No terminal do VS Code:
```powershell
cd services\monitor-ieducar; mvn test
cd ..\sincronizador; mvn test
cd ..\publicador-moodle; mvn test
```
Esperado: `Tests run: 30`, `18` e `59`, `BUILD SUCCESS`.

## 8. Parar
```powershell
.\scripts\subir-com-fakes.ps1 -Parar
docker compose down
```
(`docker compose down -v` apaga os dados também.)

## 9. Se der erro
| Sintoma | O que fazer |
|---|---|
| "scripts desabilitados" | `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass` |
| "port is already allocated" | `netstat -ano \| findstr :8080`, pare o T1 |
| Docker 429 | `docker login` ou espere |
| Serviço `unhealthy` | `docker compose logs <servico>` |
| Nada sincroniza | `Invoke-RestMethod http://localhost:8091/api/varreduras/ultima` e leia `erro` |
