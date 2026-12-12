<#
.SYNOPSIS
    Script de Verificación Autónoma de la Topología y Alta Disponibilidad de RabbitMQ (Issue #100).
.DESCRIPTION
    Verifica:
    1. Disponibilidad del clúster RabbitMQ y Management API en puerto 15672 (3 nodos activos y sin alarmas).
    1b. Feature flag 'stream_queue' activo (requerido para at-least-once).
    2. Existencia y configuración de los 3 Exchanges (cmd.direct, cmd.topic, cmd.dead.dlx).
    3. Existencia y configuración de las 12 Colas Quorum (4 principales + 4 DLQ + 3 de espera + 1 de registro), sus miembros y líder.
    4. Existencia de los 21 Bindings requeridos (y ausencia de bindings explícitos hacia colas de espera).
    5. Prueba E2E de enrutamiento y derivación automática a DLQ ante rechazo (NACK requeue=false).
    6. Prueba opcional de conmutación de líder y cero pérdida de mensajes ante caída de rabbitmq1 (-PruebaCaida).
#>

[CmdletBinding()]
param (
    [string]$HostUri = "http://localhost:15672",
    [string]$User = "guest",
    [string]$Password = "guest",
    [string[]]$NodosEsperados = @('rabbit@rabbitmq1', 'rabbit@rabbitmq2', 'rabbit@rabbitmq3'),
    [switch]$PruebaCaida,
    [string]$HostUriRespaldo = "http://localhost:15673"
)

$ErrorActionPreference = "Stop"

function Write-Success ($msg) {
    Write-Host "[OK] $msg" -ForegroundColor Green
}

function Write-Info ($msg) {
    Write-Host "[INFO] $msg" -ForegroundColor Cyan
}

function Write-Failure ($msg) {
    Write-Host "[FAIL] $msg" -ForegroundColor Red
}

$auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${User}:${Password}"))
$headers = @{
    Authorization = "Basic $auth"
    "Content-Type" = "application/json"
}

Write-Host "========================================================================" -ForegroundColor Yellow
Write-Host " VERIFICACIÓN AUTÓNOMA TOPOLOGÍA RABBITMQ CLUSTER - RUTAEXPRESS" -ForegroundColor Yellow
Write-Host "========================================================================" -ForegroundColor Yellow

# 1. Verificar Disponibilidad del Broker y Nodos del Cluster
Write-Info "1. Verificando conectividad HTTP con RabbitMQ Management API ($HostUri)..."
$overview = $null
$maxRetries = 15
for ($attempt = 1; $attempt -le $maxRetries; $attempt++) {
    try {
        $overview = Invoke-RestMethod -Uri "$HostUri/api/overview" -Headers $headers -TimeoutSec 3
        if ($overview -and $overview.rabbitmq_version) {
            break
        }
    } catch {
        Write-Host "   Esperando inicialización de RabbitMQ... (intento $attempt de $maxRetries)" -ForegroundColor DarkGray
        Start-Sleep -Seconds 2
    }
}

if ($overview -and $overview.rabbitmq_version) {
    Write-Success "RabbitMQ v$($overview.rabbitmq_version) en clúster '$($overview.cluster_name)' respondiendo correctamente."
} else {
    Write-Failure "No se pudo conectar a la API de RabbitMQ en $HostUri tras $maxRetries intentos."
    exit 1
}

# 1.1 Verificar Nodos Esperados, Estado Running y Alarmas de Memoria
Write-Info "   Verificando nodos del cluster en /api/nodes..."
$nodos = Invoke-RestMethod -Uri "$HostUri/api/nodes" -Headers $headers -TimeoutSec 5
$nombresNodos = @($nodos | ForEach-Object { $_.name })
$nodosInesperados = @($nombresNodos | Where-Object { $NodosEsperados -notcontains $_ })
$nodosFaltantes = @($NodosEsperados | Where-Object { $nombresNodos -notcontains $_ })

if ($nodosInesperados.Count -gt 0 -or $nodosFaltantes.Count -gt 0) {
    Write-Failure "Los nodos del cluster no coinciden con los esperados. Encontrados: $($nombresNodos -join ', '). Esperados: $($NodosEsperados -join ', ')."
    exit 1
}

foreach ($nodo in $nodos) {
    if (-not $nodo.running) {
        Write-Failure "El nodo '$($nodo.name)' no esta en ejecucion (running = false)."
        exit 1
    }
    if ($nodo.mem_alarm) {
        Write-Failure "El nodo '$($nodo.name)' tiene alarma de memoria activa (mem_alarm = true)."
        exit 1
    }
}
Write-Success "Cluster con exactamente 3 nodos activos y sin alarmas de memoria: $($nombresNodos -join ', ')."

# 1b. Verificar Feature Flag stream_queue
Write-Info "`n1b. Verificando feature flag stream_queue..."
$ffs = Invoke-RestMethod -Uri "$HostUri/api/feature-flags" -Headers $headers -TimeoutSec 5
$sq = $ffs | Where-Object { $_.name -eq 'stream_queue' }
if ($sq -and $sq.state -eq 'enabled') {
    Write-Success "Feature flag 'stream_queue' habilitado."
} else {
    Write-Failure "Feature flag 'stream_queue' no encontrado o no habilitado (requerido para at-least-once)."
    exit 1
}

# 2. Verificar los 3 Exchanges
Write-Info "`n2. Verificando los 3 Exchanges requeridos..."
$expectedExchanges = @(
    @{ Name = "cmd.direct"; Type = "direct" },
    @{ Name = "cmd.topic"; Type = "topic" },
    @{ Name = "cmd.dead.dlx"; Type = "direct" }
)

$allExchanges = Invoke-RestMethod -Uri "$HostUri/api/exchanges" -Headers $headers
foreach ($exp in $expectedExchanges) {
    $found = $allExchanges | Where-Object { $_.name -eq $exp.Name }
    if ($found -and $found.type -eq $exp.Type -and $found.durable -eq $true) {
        Write-Success "Exchange '$($exp.Name)' [Tipo: $($exp.Type), Durable: True] presente y saludable."
    } else {
        Write-Failure "Exchange '$($exp.Name)' NO encontrado o mal configurado."
        exit 1
    }
}

# 3. Verificar las 12 Colas Quorum
Write-Info "`n3. Verificando las 12 Colas Quorum (4 principales + 4 DLQ + 3 de espera + 1 de registro)..."
$expectedQueues = @(
    @{ Name = "q.cmd.email"; Tipo = "Principal"; Dlk = "email.dead" },
    @{ Name = "q.cmd.email.dlq"; Tipo = "Dlq" },
    @{ Name = "q.cmd.email.retry"; Tipo = "Espera"; Dlk = "email.send" },
    @{ Name = "q.cmd.warehouse"; Tipo = "Principal"; Dlk = "warehouse.dead" },
    @{ Name = "q.cmd.warehouse.dlq"; Tipo = "Dlq" },
    @{ Name = "q.cmd.warehouse.retry"; Tipo = "Espera"; Dlk = "warehouse.ticket" },
    @{ Name = "q.cmd.label"; Tipo = "Principal"; Dlk = "label.dead" },
    @{ Name = "q.cmd.label.dlq"; Tipo = "Dlq" },
    @{ Name = "q.cmd.label.retry"; Tipo = "Espera"; Dlk = "label.gen" },
    @{ Name = "q.evt.ticket.generado"; Tipo = "Principal"; Dlk = "ticket.generado.dead" },
    @{ Name = "q.evt.ticket.generado.dlq"; Tipo = "Dlq" },
    @{ Name = "q.cmd.dead.registro"; Tipo = "Dlq" }
)

foreach ($q in $expectedQueues) {
    try {
        $found = Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/$([Uri]::EscapeDataString($q.Name))" -Headers $headers
    } catch {
        Write-Failure "Cola '$($q.Name)' NO encontrada."
        exit 1
    }

    if ($found.type -ne 'quorum') {
        Write-Failure "Cola '$($q.Name)' es de tipo '$($found.type)', se esperaba 'quorum'."
        exit 1
    }

    $members = @($found.members)
    if ($members.Count -ne 3) {
        Write-Failure "Cola '$($q.Name)' tiene $($members.Count) miembros (se esperaban 3): $($members -join ', ')."
        exit 1
    }

    if ([string]::IsNullOrWhiteSpace($found.leader)) {
        Write-Failure "Cola '$($q.Name)' no tiene lider asignado."
        exit 1
    }

    $argumentos = $found.arguments
    $argCount = 0
    if ($argumentos) { $argCount = ($argumentos | Get-Member -MemberType NoteProperty).Count }

    switch ($q.Tipo) {
        "Principal" {
            $dlx = $argumentos.'x-dead-letter-exchange'
            $dlk = $argumentos.'x-dead-letter-routing-key'
            $ttl = $argumentos.'x-message-ttl'
            $maxLen = $argumentos.'x-max-length'
            $qType = $argumentos.'x-queue-type'
            $overflow = $argumentos.'x-overflow'
            $dlStrategy = $argumentos.'x-dead-letter-strategy'

            if ($dlx -eq "cmd.dead.dlx" -and $dlk -eq $q.Dlk -and $ttl -eq 86400000 -and $maxLen -eq 10000 -and $qType -eq "quorum" -and -not $overflow -and -not $dlStrategy -and $argCount -eq 5) {
                Write-Success "Cola Quorum Principal '$($q.Name)' [Lider: $($found.leader), 3 miembros, 5 args OK] configurada correctamente."
            } else {
                Write-Failure "Cola '$($q.Name)' tiene argumentos incorrectos: args=$argCount (esperado 5), DLX=$dlx, DLK=$dlk, TTL=$ttl, MaxLength=$maxLen, overflow=$overflow, strategy=$dlStrategy."
                exit 1
            }
        }
        "Dlq" {
            $ttl = $argumentos.'x-message-ttl'
            $maxLen = $argumentos.'x-max-length'
            $qType = $argumentos.'x-queue-type'
            $dlx = $argumentos.'x-dead-letter-exchange'
            $overflow = $argumentos.'x-overflow'

            if ($ttl -eq 604800000 -and $maxLen -eq 50000 -and $qType -eq "quorum" -and -not $dlx -and -not $overflow -and $argCount -eq 3) {
                Write-Success "Cola Quorum DLQ '$($q.Name)' [Lider: $($found.leader), 3 miembros, 3 args OK] configurada correctamente."
            } else {
                Write-Failure "Cola DLQ '$($q.Name)' tiene argumentos incorrectos: args=$argCount (esperado 3), TTL=$ttl, MaxLength=$maxLen, DLX=$dlx, overflow=$overflow."
                exit 1
            }
        }
        "Espera" {
            $dlx = $argumentos.'x-dead-letter-exchange'
            $dlk = $argumentos.'x-dead-letter-routing-key'
            $ttl = $argumentos.'x-message-ttl'
            $qType = $argumentos.'x-queue-type'
            $strategy = $argumentos.'x-dead-letter-strategy'
            $overflow = $argumentos.'x-overflow'

            if ($dlx -eq "cmd.direct" -and $dlk -eq $q.Dlk -and $ttl -eq 10000 -and $qType -eq "quorum" -and $strategy -eq "at-least-once" -and $overflow -eq "reject-publish" -and $argCount -eq 6) {
                Write-Success "Cola Quorum de espera '$($q.Name)' [Lider: $($found.leader), 3 miembros, 6 args OK, at-least-once] configurada correctamente."
            } else {
                Write-Failure "Cola de espera '$($q.Name)' tiene argumentos incorrectos: args=$argCount (esperado 6), DLX=$dlx, DLK=$dlk, TTL=$ttl, strategy=$strategy, overflow=$overflow."
                exit 1
            }
        }
    }
}

# 4. Verificar Bindings
Write-Info "`n4. Verificando Bindings requeridos..."
$allBindings = Invoke-RestMethod -Uri "$HostUri/api/bindings" -Headers $headers

# Validar que ninguna cola .retry tenga bindings explícitos hacia exchanges
$retryBindings = $allBindings | Where-Object { $_.source -and $_.destination -and $_.destination.EndsWith(".retry") }
if ($retryBindings) {
    Write-Failure "Existe un binding explícito hacia cola de espera (.retry), lo cual es invalido."
    exit 1
}
Write-Success "Ausencia de bindings hacia colas de espera (.retry) verificada."

$keyBindings = @(
    @{ Source = "cmd.direct"; Dest = "q.cmd.email"; Key = "email.send" },
    @{ Source = "cmd.topic"; Dest = "q.cmd.email"; Key = "email.*" },
    @{ Source = "cmd.direct"; Dest = "q.cmd.warehouse"; Key = "warehouse.ticket" },
    @{ Source = "cmd.topic"; Dest = "q.cmd.warehouse"; Key = "warehouse.#" },
    @{ Source = "cmd.direct"; Dest = "q.cmd.label"; Key = "label.gen" },
    @{ Source = "cmd.topic"; Dest = "q.cmd.label"; Key = "label.*" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.email.dlq"; Key = "email.dead" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.warehouse.dlq"; Key = "warehouse.dead" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.label.dlq"; Key = "label.dead" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.email.dlq"; Key = "email.send" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.email.dlq"; Key = "q.cmd.email.dlq" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.warehouse.dlq"; Key = "warehouse.ticket" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.warehouse.dlq"; Key = "q.cmd.warehouse.dlq" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.label.dlq"; Key = "label.gen" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.label.dlq"; Key = "q.cmd.label.dlq" },
    @{ Source = "cmd.direct"; Dest = "q.evt.ticket.generado"; Key = "ticket.generado" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.evt.ticket.generado.dlq"; Key = "ticket.generado.dead" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.dead.registro"; Key = "email.dead" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.dead.registro"; Key = "warehouse.dead" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.dead.registro"; Key = "label.dead" },
    @{ Source = "cmd.dead.dlx"; Dest = "q.cmd.dead.registro"; Key = "ticket.generado.dead" }
)

foreach ($b in $keyBindings) {
    $found = $allBindings | Where-Object { $_.source -eq $b.Source -and $_.destination -eq $b.Dest -and $_.routing_key -eq $b.Key }
    if ($found) {
        Write-Success "Binding '$($b.Source)' -> '$($b.Dest)' [Key: '$($b.Key)'] verificado."
    } else {
        Write-Failure "Binding '$($b.Source)' -> '$($b.Dest)' [Key: '$($b.Key)'] NO encontrado."
        exit 1
    }
}

# 5. Prueba E2E de Flujo de Mensajería y Derivación a DLQ
Write-Info "`n5. Ejecutando prueba E2E de publicación y derivación a DLQ (NACK)..."

# Limpiar colas de prueba
try {
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.label/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.label.retry/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.label.dlq/contents" -Method Delete -Headers $headers | Out-Null
} catch {}

# Publicar comando a cmd.direct
$testMsg = '{"properties":{},"routing_key":"label.gen","payload":"{\"envioId\":2001,\"tipo\":\"GENERAR_ETIQUETA_QR\"}","payload_encoding":"string"}'
$pubResult = Invoke-RestMethod -Uri "$HostUri/api/exchanges/%2F/cmd.direct/publish" -Method Post -Headers $headers -Body $testMsg
if (-not $pubResult.routed) {
    Write-Failure "Mensaje publicado a cmd.direct no pudo ser enrutado."
    exit 1
}
Write-Success "Mensaje de prueba publicado a 'cmd.direct' [Key: 'label.gen'] -> Enrutado exitosamente a 'q.cmd.label'."

# Simular NACK con requeue=false
$getPayload = '{"count":1,"ackmode":"reject_requeue_false","encoding":"auto"}'
$msgConsumido = Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.label/get" -Method Post -Headers $headers -Body $getPayload
if (-not $msgConsumido) {
    Write-Failure "No se pudo obtener el mensaje de 'q.cmd.label' para simular el fallo."
    exit 1
}
Write-Success "Consumidor simulado ejecutó NACK (requeue=false) emulando fallo irrecuperable de procesamiento."

# 5.1 Verificar recepción inmediata en la cola DLQ
$dlqCheckPayload = '{"count":1,"ackmode":"ack_requeue_true","encoding":"auto"}'
$dlqMsg = $null
for ($i = 0; $i -lt 5; $i++) {
    Start-Sleep -Milliseconds 200
    $dlqMsg = Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.label.dlq/get" -Method Post -Headers $headers -Body $dlqCheckPayload
    if ($dlqMsg -and $dlqMsg.payload) {
        break
    }
}

if ($dlqMsg -and $dlqMsg.payload) {
    $deathReason = $dlqMsg.properties.headers.'x-first-death-reason'
    $origQueue = $dlqMsg.properties.headers.'x-first-death-queue'
    Write-Success "Mensaje capturado en tiempo real en 'q.cmd.label.dlq'."
    Write-Success "   -> Routing Key en DLQ: $($dlqMsg.routing_key)"
    Write-Success "   -> Exchange en DLQ: $($dlqMsg.exchange)"
    Write-Success "   -> Origen de rechazo: $origQueue [Motivo: $deathReason]"
    Write-Success "   -> Payload: $($dlqMsg.payload)"
} else {
    Write-Failure "No se encontró el mensaje en 'q.cmd.label.dlq'."
    exit 1
}

# Limpiar colas de prueba al terminar
try {
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.email/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.email.retry/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.email.dlq/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.warehouse/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.warehouse.retry/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.warehouse.dlq/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.label/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.label.retry/contents" -Method Delete -Headers $headers | Out-Null
    Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/q.cmd.label.dlq/contents" -Method Delete -Headers $headers | Out-Null
} catch {}

# 6. Prueba de Caida y Conmutacion de Lider (-PruebaCaida)
if ($PruebaCaida) {
    Write-Info "`n6. Ejecutando prueba de alta disponibilidad y conmutacion de lider ante caida de rabbitmq1..."
    $testQueue = "q.verificacion.caida"
    $headersRespaldo = @{
        Authorization = "Basic $auth"
        "Content-Type" = "application/json"
    }

    $restauracionFallida = $false
    try {
        # 1. Declarar q.verificacion.caida como quorum en HostUri (rabbitmq1)
        Write-Info "   Declarando cola quorum '$testQueue' en $HostUri..."
        $declareBody = '{"durable":true,"arguments":{"x-queue-type":"quorum"}}'
        Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/$testQueue" -Method Put -Headers $headers -Body $declareBody | Out-Null

        # 2. Esperar hasta 60 s a que tenga 3 miembros y comprobar que su lider es rabbit@rabbitmq1
        $liderInicial = $null
        $esperaMiembros = 60
        for ($i = 0; $i -lt $esperaMiembros; $i += 2) {
            Start-Sleep -Seconds 2
            try {
                $qInfo = Invoke-RestMethod -Uri "$HostUri/api/queues/%2F/$testQueue" -Headers $headers
                if ($qInfo.members.Count -ge 3 -and $qInfo.leader) {
                    $liderInicial = $qInfo.leader
                    break
                }
            } catch {}
        }

        if (-not $liderInicial) {
            Write-Failure "La cola '$testQueue' no alcanzo 3 miembros o lider en $esperaMiembros s."
            exit 1
        }
        if ($liderInicial -ne 'rabbit@rabbitmq1') {
            Write-Failure "El lider inicial de '$testQueue' es $liderInicial (se esperaba rabbit@rabbitmq1); la prueba no ejercitaria la reeleccion."
            exit 1
        }
        Write-Success "Cola '$testQueue' inicializada con 3 miembros. Lider inicial: $liderInicial"

        # 3. Publicar 50 mensajes persistentes (delivery_mode = 2) en el exchange por defecto
        Write-Info "   Publicando 50 mensajes persistentes en '$testQueue' a traves de $HostUri..."
        for ($m = 1; $m -le 50; $m++) {
            $msgBody = @{
                properties = @{ delivery_mode = 2 }
                routing_key = $testQueue
                payload = "Mensaje de prueba $m antes de caida"
                payload_encoding = "string"
            } | ConvertTo-Json -Compress
            $resPub = Invoke-RestMethod -Uri "$HostUri/api/exchanges/%2F/amq.default/publish" -Method Post -Headers $headers -Body $msgBody
            if (-not $resPub.routed) {
                Write-Failure "Mensaje $m no pudo ser enrutado a '$testQueue'."
                exit 1
            }
        }
        Write-Success "50 mensajes persistentes publicados correctamente en '$testQueue'."

        # 4. Detener rutaexpress-rabbitmq1
        Write-Info "   Deteniendo contenedor rutaexpress-rabbitmq1..."
        & docker stop rutaexpress-rabbitmq1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Failure "Fallo al detener contenedor rutaexpress-rabbitmq1."
            exit 1
        }
        Write-Success "Contenedor rutaexpress-rabbitmq1 detenido."

        # 5. Sondear HostUriRespaldo cada 2 s, hasta 60 s, hasta que el lider sea distinto de rabbit@rabbitmq1
        Write-Info "   Sondeando $HostUriRespaldo esperando reeleccion de lider..."
        $nuevoLider = $null
        for ($s = 0; $s -lt 60; $s += 2) {
            Start-Sleep -Seconds 2
            try {
                $qResp = Invoke-RestMethod -Uri "$HostUriRespaldo/api/queues/%2F/$testQueue" -Headers $headersRespaldo -TimeoutSec 3
                if ($qResp.leader -and $qResp.leader -ne "rabbit@rabbitmq1") {
                    $nuevoLider = $qResp.leader
                    break
                }
            } catch {}
        }

        if (-not $nuevoLider) {
            Write-Failure "No se reeligio un nuevo lider en $HostUriRespaldo tras 60 s de la caida de rabbitmq1."
            exit 1
        }
        Write-Success "Nuevo lider reelegido por consenso Raft: $nuevoLider (antes: $liderInicial)."

        # 6. Exigir messages = 50 (esperar propagacion de metricas en Management API si es necesario)
        $mensajesRecuperados = $null
        for ($s = 0; $s -lt 30; $s += 2) {
            try {
                $qResp = Invoke-RestMethod -Uri "$HostUriRespaldo/api/queues/%2F/$testQueue" -Headers $headersRespaldo -TimeoutSec 3
                if ($null -ne $qResp.messages) {
                    $mensajesRecuperados = [int]$qResp.messages
                    if ($mensajesRecuperados -eq 50) { break }
                }
            } catch {}
            Start-Sleep -Seconds 2
        }

        if ($mensajesRecuperados -ne 50) {
            Write-Failure "El conteo de mensajes tras la conmutacion es $mensajesRecuperados (se esperaban 50)."
            exit 1
        }
        Write-Success "Integridad de datos confirmada: los 50 mensajes persistentes se conservan sin perdidas."

        # 7. Publicar 50 mensajes mas por el nodo de respaldo, exigir messages = 100
        Write-Info "   Publicando 50 mensajes adicionales por nodo de respaldo $HostUriRespaldo..."
        for ($m = 51; $m -le 100; $m++) {
            $msgBody = @{
                properties = @{ delivery_mode = 2 }
                routing_key = $testQueue
                payload = "Mensaje de prueba $m durante caida"
                payload_encoding = "string"
            } | ConvertTo-Json -Compress
            $resPub = Invoke-RestMethod -Uri "$HostUriRespaldo/api/exchanges/%2F/amq.default/publish" -Method Post -Headers $headersRespaldo -Body $msgBody
            if (-not $resPub.routed) {
                Write-Failure "Mensaje $m no pudo ser enrutado a traves del nodo de respaldo."
                exit 1
            }
        }

        $mensajesFinales = $null
        for ($s = 0; $s -lt 30; $s += 2) {
            try {
                $qFinal = Invoke-RestMethod -Uri "$HostUriRespaldo/api/queues/%2F/$testQueue" -Headers $headersRespaldo
                if ($null -ne $qFinal.messages) {
                    $mensajesFinales = [int]$qFinal.messages
                    if ($mensajesFinales -eq 100) { break }
                }
            } catch {}
            Start-Sleep -Seconds 2
        }

        if ($mensajesFinales -ne 100) {
            Write-Failure "El conteo final de mensajes es $mensajesFinales (se esperaban 100)."
            exit 1
        }
        Write-Success "Publicacion continua validada: 100 mensajes en cola tras publicar con rabbitmq1 caido."

    } finally {
        Write-Info "   Limpieza y restauracion del cluster..."
        try {
            Invoke-RestMethod -Uri "$HostUriRespaldo/api/queues/%2F/$testQueue" -Method Delete -Headers $headersRespaldo | Out-Null
            Write-Success "Cola de prueba '$testQueue' eliminada."
        } catch {}

        Write-Info "   Reiniciando rutaexpress-rabbitmq1..."
        & docker start rutaexpress-rabbitmq1 | Out-Null

        Write-Info "   Esperando que el cluster recupere los 3 nodos activos (hasta 120 s)..."
        $recuperado = $false
        for ($r = 0; $r -lt 120; $r += 5) {
            Start-Sleep -Seconds 5
            try {
                $nodes = Invoke-RestMethod -Uri "$HostUri/api/nodes" -Headers $headers -TimeoutSec 3
                $running = @($nodes | Where-Object { $_.running })
                if ($running.Count -ge 3) {
                    $recuperado = $true
                    break
                }
            } catch {}
        }
        if ($recuperado) {
            Write-Success "Cluster restaurado con exito: 3 nodos en ejecucion."
        } else {
            Write-Failure "No se recuperaron los 3 nodos en 120 s tras reiniciar rabbitmq1."
            $restauracionFallida = $true
        }
    }
    if ($restauracionFallida) { exit 1 }
}

Write-Host "`n========================================================================" -ForegroundColor Green
Write-Host " TODAS LAS PRUEBAS DE LA TOPOLOGÍA RABBITMQ FINALIZARON EN VERDE (OK)" -ForegroundColor Green
Write-Host "========================================================================" -ForegroundColor Green
