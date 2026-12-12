# Comprueba, sin modificar nada, lo que las consolas deben mostrar (issue #141).
param(
    [string]$KafkaUiUrl = "http://127.0.0.1:8085",
    [string]$RabbitUrl = "http://127.0.0.1:15672",
    [string]$UsuarioRabbit = "guest"
)
$ErrorActionPreference = "Stop"
$clave = $env:RUTAEXPRESS_RABBIT_CLAVE
if (-not $clave) { Write-Host "BLOQUEADO: definir la variable RUTAEXPRESS_RABBIT_CLAVE"; exit 2 }

$script:fallas = 0
function Test-Condicion([bool]$Ok, [string]$Texto) {
    if ($Ok) { Write-Host "[OK] $Texto" } else { Write-Host "[FALLA] $Texto"; $script:fallas++ }
}

try {
    $clusters = Invoke-RestMethod "$KafkaUiUrl/api/clusters" -TimeoutSec 15
    $cluster = @($clusters)[0]
    $respuesta = Invoke-RestMethod "$KafkaUiUrl/api/clusters/$($cluster.name)/topics?perPage=100" -TimeoutSec 15
    $topicos = @($respuesta.topics)

    $par = "{0}:{1}" -f $UsuarioRabbit, $clave
    $cab = @{ Authorization = "Basic " + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($par)) }
    $nodos = Invoke-RestMethod "$RabbitUrl/api/nodes" -Headers $cab -TimeoutSec 15
    $colas = Invoke-RestMethod "$RabbitUrl/api/queues/%2F" -Headers $cab -TimeoutSec 15
    $intercambios = Invoke-RestMethod "$RabbitUrl/api/exchanges/%2F" -Headers $cab -TimeoutSec 15
} catch {
    Write-Host "BLOQUEADO: $($_.Exception.Message)"; exit 2
}

Test-Condicion ($cluster.brokerCount -eq 3) "Kafka: 3 brokers (hay $($cluster.brokerCount))"
foreach ($nombre in "shipments.events", "audit.timeline", "shipments.events.DLT", "audit.timeline.DLT") {
    $t = $topicos | Where-Object { $_.name -eq $nombre }
    Test-Condicion ($null -ne $t -and $t.replicationFactor -eq 3 -and $t.partitionCount -eq 3 -and $t.underReplicatedPartitions -eq 0) "Topico $nombre con 3 particiones y 3 replicas al dia"
}

$activos = @(@($nodos) | Where-Object { $_.running })
Test-Condicion ($activos.Count -eq 3) "RabbitMQ: 3 nodos en ejecucion (hay $($activos.Count))"

$esperadas = @("q.evt.ticket.generado", "q.evt.ticket.generado.dlq", "q.cmd.dead.registro")
foreach ($base in "q.cmd.email", "q.cmd.warehouse", "q.cmd.label") { $esperadas += $base, "$base.retry", "$base.dlq" }
foreach ($nombre in $esperadas) {
    $c = @($colas) | Where-Object { $_.name -eq $nombre }
    Test-Condicion ($null -ne $c -and @($c.members).Count -eq 3) "Cola $nombre con 3 miembros"
}
foreach ($nombre in "cmd.direct", "cmd.topic", "cmd.dead.dlx") {
    Test-Condicion (@(@($intercambios) | Where-Object { $_.name -eq $nombre }).Count -eq 1) "Exchange $nombre"
}

if ($script:fallas -gt 0) { Write-Host "ROJO: $script:fallas fallas"; exit 1 }
Write-Host "VERDE"; exit 0
