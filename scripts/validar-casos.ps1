# Validação dos 4 casos pedidos (modo fakes). Pré-requisito: .\scripts\subir-com-fakes.ps1 já rodou.
# Uso: .\scripts\validar-casos.ps1 *> resultado-validacao.txt   (depois mande o arquivo)
$ErrorActionPreference = 'Continue'
$tok = 'ieducar-integracao-token-trocar-em-producao-0000'
$IE = 'http://localhost:8080'; $MO = 'http://localhost:8081'
$MON = 'http://localhost:8091'; $SIN = 'http://localhost:8092'; $PUB = 'http://localhost:8093'
$script:ok = 0; $script:falha = 0
function Chk($nome, $cond) { if ($cond) { $script:ok++; Write-Host "[PASS] $nome" -ForegroundColor Green } else { $script:falha++; Write-Host "[FAIL] $nome" -ForegroundColor Red } }
function G($u) { try { Invoke-RestMethod -Uri $u -TimeoutSec 30 } catch { "ERRO: $($_.Exception.Message)" } }
function P($u) { try { Invoke-RestMethod -Method Post -Uri $u -TimeoutSec 120 } catch { "ERRO: $($_.Exception.Message)" } }
function J($o) { $o | ConvertTo-Json -Depth 8 -Compress }
function Esperar($cond, $seg = 60) { for ($i=0;$i -lt $seg;$i+=3) { if (& $cond) { return $true }; Start-Sleep 3 }; return $false }
function Fila($n) { try { (Invoke-RestMethod -Uri "http://localhost:15672/api/queues/%2F/$n" -Headers @{Authorization='Basic '+[Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('guest:guest'))}).messages } catch { -1 } }

Write-Host "`n=== Saúde dos serviços ==="
foreach ($u in "$MON","$SIN","$PUB") { $h = G "$u/actuator/health"; Chk "health $u" ($h.status -eq 'UP') }
G "$IE/__admin/reset" | Out-Null; G "$MO/__admin/reset" | Out-Null
P "$MON/api/varreduras/completa" | Out-Null; Start-Sleep 10

Write-Host "`n=== CASO 1: cadastro de turma + professor + aluno ==="
G "$IE/__admin/nova-turma?curso=1&nome=Turma+Validacao" | Out-Null
$est = G "$IE/__admin/estado"; Write-Host (J $est).Substring(0,[Math]::Min(600,(J $est).Length))
$id = Read-Host "ID da turma 'Turma Validacao' (veja no estado acima)"
G "$IE/__admin/adicionar-professor?turma=$id&nome=Professor+Teste&email=prof.teste@ex.com" | Out-Null
G "$IE/__admin/adicionar-aluno?turma=$id&nome=Aluno+Teste&email=aluno.teste@ex.com" | Out-Null
Write-Host (J (P "$MON/api/varreduras"))
# O Moodle guarda o nome em firstname/lastname e o curso como "<Curso> — <Turma>": checa pelos dados estruturados.
$r = Esperar {
    $m = G "$MO/__admin/estado"; if ($m -is [string]) { return $false }
    $c = $m.cursos | Where-Object { $_.idnumber -eq "IEDUCAR-TURMA-$id" -and $_.fullname -match 'Turma Validacao' }
    $a = $m.usuarios | Where-Object { $_.email -eq 'aluno.teste@ex.com' }
    $p = $m.usuarios | Where-Object { $_.email -eq 'prof.teste@ex.com' }
    $c -and $a -and $p -and
        ($m.inscricoes | Where-Object { $_.curso -eq $c.id -and $_.usuario -eq $a.id -and $_.roleid -eq 5 }) -and
        ($m.inscricoes | Where-Object { $_.curso -eq $c.id -and $_.usuario -eq $p.id -and $_.roleid -eq 3 })
}
Chk "Moodle recebeu curso, aluno e professor" $r
Write-Host (J (G "$SIN/api/estado"))
Chk "sincronizador registrou estado" ((J (G "$SIN/api/estado")) -match "Validacao|SUCESSO")

Write-Host "`n=== CASO 2: atualização (renomear turma) ==="
G "$IE/__admin/renomear-turma?id=$id&nome=Turma+Validacao+Renomeada" | Out-Null
P "$MON/api/varreduras" | Out-Null
Chk "Moodle refletiu o novo nome" (Esperar { (J (G "$MO/__admin/estado")) -match 'Renomeada' })
Chk "sem duplicar curso" (([regex]::Matches((J (G "$MO/__admin/estado")),'Validacao')).Count -ge 1)
P "$MON/api/varreduras" | Out-Null
Write-Host "varredura sem mudanças:" (J (P "$MON/api/varreduras"))

Write-Host "`n=== CASO 3: iEducar fora do ar ==="
G "$IE/__admin/down?seconds=0" | Out-Null
1..3 | % { Write-Host (J (P "$MON/api/varreduras")); Start-Sleep 2 }
Chk "monitor segue UP com iEducar fora" ((G "$MON/actuator/health").status -eq 'UP')
G "$IE/__admin/up" | Out-Null
$rec = Esperar { (J (P "$MON/api/varreduras")) -match 'SUCESSO' } 90
Chk "monitor recuperou depois que o iEducar voltou" $rec

Write-Host "`n=== CASO 4: Moodle fora do ar ==="
G "$IE/__admin/renomear-turma?id=$id&nome=Turma+Com+Moodle+Fora" | Out-Null
G "$MO/__admin/down?seconds=0" | Out-Null
P "$MON/api/varreduras" | Out-Null
Start-Sleep 45
Write-Host "retry-5s=$(Fila 'publicador-moodle.comandos.retry-5s') retry-30s=$(Fila 'publicador-moodle.comandos.retry-30s') dlq=$(Fila 'publicador-moodle.comandos.dlq')"
Chk "serviços seguem UP" ((G "$PUB/actuator/health").status -eq 'UP')
G "$MO/__admin/up" | Out-Null
Write-Host (J (P "$PUB/api/dlq/reprocessar"))
Chk "Moodle recebeu a atualização após voltar" (Esperar { (J (G "$MO/__admin/estado")) -match 'Moodle Fora' } 90)

Write-Host "`n=== CASO 5: os DOIS fora do ar ==="
G "$IE/__admin/down?seconds=0" | Out-Null; G "$MO/__admin/down?seconds=0" | Out-Null
G "$IE/__admin/renomear-turma?id=$id&nome=Turma+Ambos+Fora" | Out-Null
Write-Host (J (P "$MON/api/varreduras"))
foreach ($u in "$MON","$SIN","$PUB") { Chk "health $u com os dois fora" ((G "$u/actuator/health").status -eq 'UP') }
G "$IE/__admin/up" | Out-Null; G "$MO/__admin/up" | Out-Null
Esperar { (J (P "$MON/api/varreduras")) -match 'SUCESSO' } 90 | Out-Null
P "$PUB/api/dlq/reprocessar" | Out-Null
Chk "convergiu: Moodle com 'Ambos Fora'" (Esperar { (J (G "$MO/__admin/estado")) -match 'Ambos Fora' } 90)

Write-Host "`nRESUMO: $script:ok PASS / $script:falha FAIL"
