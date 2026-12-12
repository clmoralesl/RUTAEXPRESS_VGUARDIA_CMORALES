<#
.SYNOPSIS
    Script de Verificacion Autonoma del Cluster Kafka, Zookeeper y Kafka UI para RutaExpress (Issue #104).
.DESCRIPTION
    Verifica:
    1. Disponibilidad de los 3 brokers Kafka en 127.0.0.1 (puertos 9092, 9093 y 9094).
    2. Existencia y configuracion de los 4 topicos requeridos (3 particiones, ReplicationFactor 3, ISR 3).
    3. Produccion y consumo E2E de eventos JSON en shipments.events y audit.timeline con acks=all.
    4. Disponibilidad de Kafka UI en 127.0.0.1:8085 y reporte de 3 brokers via API.
    5. Con -PruebaFallo: tolerancia a la caida de 1 broker, rechazo con 2 brokers caidos y recuperacion de ISR=3.
    Codigos de salida: 0 OK, 1 FALLA, 2 BLOQUEADO.
#>

[CmdletBinding()]
param (
    [string]$BootstrapHost = "127.0.0.1",
    [int[]]$BrokerPorts = @(9092, 9093, 9094),
    [string]$KafkaUiUri = "http://127.0.0.1:8085",
    [switch]$PruebaFallo
)

$ErrorActionPreference = "Continue"

function Test-TcpPort {
    param (
        [string]$HostName,
        [int]$Port,
        [int]$TimeoutMs = 1500
    )
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
            return $false
        }
        $client.EndConnect($iar)
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function Write-Success ($msg) {
    Write-Host "[OK] $msg" -ForegroundColor Green
}

function Write-Info ($msg) {
    Write-Host "[INFO] $msg" -ForegroundColor Cyan
}

function Write-Failure ($msg) {
    Write-Host "[FAIL] $msg" -ForegroundColor Red
}

function Get-TopicPartitionsInfo {
    param (
        [string]$Container,
        [string]$Bootstrap,
        [string]$TopicName
    )
    $raw = & docker exec $Container kafka-topics --bootstrap-server $Bootstrap --describe --topic $TopicName 2>&1 | ForEach-Object { "$_" }
    if ($LASTEXITCODE -ne 0) {
        return $null
    }
    $text = ($raw -join "`n")
    $partCountMatch = [regex]::Match($text, "PartitionCount:\s*(\d+)")
    $rfMatch = [regex]::Match($text, "ReplicationFactor:\s*(\d+)")
    $partMatches = [regex]::Matches($text, "Partition:\s*(\d+)\s+Leader:\s*(\d+)\s+Replicas:\s*([0-9,]+)\s+Isr:\s*([0-9,]+)")

    $partitions = @()
    foreach ($m in $partMatches) {
        $isrList = @($m.Groups[4].Value -split "," | Where-Object { $_ -ne "" })
        $partitions += [pscustomobject]@{
            Partition = [int]$m.Groups[1].Value
            Leader    = [int]$m.Groups[2].Value
            Replicas  = $m.Groups[3].Value
            Isr       = $isrList
            IsrCount  = $isrList.Count
        }
    }

    return [pscustomobject]@{
        Topic             = $TopicName
        PartitionCount    = if ($partCountMatch.Success) { [int]$partCountMatch.Groups[1].Value } else { 0 }
        ReplicationFactor = if ($rfMatch.Success) { [int]$rfMatch.Groups[1].Value } else { 0 }
        Partitions        = $partitions
        Raw               = $text
    }
}

Write-Host "========================================================================" -ForegroundColor Yellow
Write-Host " VERIFICACION AUTONOMA CLUSTER KAFKA (3 ZK + 3 BROKERS) - ISSUE #104" -ForegroundColor Yellow
Write-Host "========================================================================" -ForegroundColor Yellow

# 0. Verificar que Docker esta disponible
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Failure "El comando 'docker' no se encuentra en el PATH."
    exit 2
}
& docker info --format '{{.ServerVersion}}' 2>&1 | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Failure "Docker daemon no responde. Inicie Docker Desktop e intente nuevamente."
    exit 2
}

$bootstrapInterno = "kafka1:29092,kafka2:29092,kafka3:29092"
$contenedorPrincipal = "rutaexpress-kafka1"

# 1. Verificar conectividad TCP de los 3 brokers
Write-Info "1. Verificando conectividad TCP con los 3 brokers en $BootstrapHost ($($BrokerPorts -join ', '))..."
foreach ($port in $BrokerPorts) {
    $brokerReady = $false
    for ($i = 1; $i -le 15; $i++) {
        if (Test-TcpPort -HostName $BootstrapHost -Port $port) {
            $brokerReady = $true
            break
        }
        Write-Host "   Esperando puerto $port en $BootstrapHost... (intento $i de 15)" -ForegroundColor DarkGray
        Start-Sleep -Seconds 2
    }
    if ($brokerReady) {
        Write-Success "Puerto $port de Kafka respondiendo conexiones TCP en $BootstrapHost."
    } else {
        Write-Failure "No se pudo conectar a Kafka en ${BootstrapHost}:${port}."
        exit 1
    }
}

# 2. Verificar topicos requeridos, RF=3 e ISR=3
Write-Info "`n2. Verificando los 4 topicos requeridos (3 particiones, ReplicationFactor 3, ISR 3)..."
$expectedTopics = @("shipments.events", "audit.timeline", "shipments.events.DLT", "audit.timeline.DLT")

$topicsListOutput = & docker exec $contenedorPrincipal kafka-topics --bootstrap-server $bootstrapInterno --list 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Failure "No se pudo listar topicos en $contenedorPrincipal`: $topicsListOutput"
    exit 2
}
$topicsList = @($topicsListOutput | ForEach-Object { "$_".Trim() })

foreach ($topicName in $expectedTopics) {
    if ($topicsList -notcontains $topicName) {
        Write-Failure "Topico '$topicName' NO existe en el cluster."
        exit 1
    }
    $info = Get-TopicPartitionsInfo -Container $contenedorPrincipal -Bootstrap $bootstrapInterno -TopicName $topicName
    if ($null -eq $info) {
        Write-Failure "No se pudo describir el topico '$topicName'."
        exit 1
    }
    if ($info.PartitionCount -ne 3) {
        Write-Failure "Topico '$topicName' tiene $($info.PartitionCount) particiones en lugar de 3."
        exit 1
    }
    if ($info.ReplicationFactor -ne 3) {
        Write-Failure "Topico '$topicName' tiene ReplicationFactor=$($info.ReplicationFactor) en lugar de 3."
        exit 1
    }
    if ($info.Partitions.Count -ne 3) {
        Write-Failure "Topico '$topicName' reporto $($info.Partitions.Count) particiones detalladas."
        exit 1
    }
    foreach ($p in $info.Partitions) {
        if ($p.IsrCount -ne 3) {
            Write-Failure "Topico '$topicName' particion $($p.Partition) tiene ISR=$($p.IsrCount) ($($p.Isr -join ',')) en lugar de 3."
            exit 1
        }
    }
    Write-Success "Topico '$topicName' verificado [Particiones: 3, RF: 3, ISR: 3 en todas las particiones]."
}

# 3. Prueba E2E de produccion y consumo en shipments.events
Write-Info "`n3. Ejecutando prueba E2E de produccion (acks=all) y lectura en 'shipments.events'..."
$testEventId = "evt-" + [Guid]::NewGuid().ToString().Substring(0, 8)
$testPayload = "{`"eventoId`":`"$testEventId`",`"envioId`":1001,`"estadoNuevo`":`"ACEPTADO`",`"origen`":`"TEST_AUTONOMO`"}"

$produceCmd = "printf '%s\n' '1001:$testPayload' | kafka-console-producer --bootstrap-server $bootstrapInterno --topic shipments.events --property parse.key=true --property key.separator=: --producer-property acks=all"
$prodOut = & docker exec $contenedorPrincipal /bin/sh -c $produceCmd 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Failure "Fallo la produccion en 'shipments.events': $prodOut"
    exit 1
}
Write-Success "Evento publicado en 'shipments.events' con clave '1001' y acks=all [ID: $testEventId]."

$consumeCmd = "kafka-console-consumer --bootstrap-server $bootstrapInterno --topic shipments.events --from-beginning --timeout-ms 10000 2>/dev/null || true"
$consumedMsg = (& docker exec $contenedorPrincipal /bin/sh -c $consumeCmd) -join "`n"
if ($consumedMsg -match [regex]::Escape($testEventId)) {
    Write-Success "Evento confirmado en 'shipments.events' [ID: $testEventId]."
} else {
    Write-Failure "El evento producido no fue encontrado en 'shipments.events' [ID: $testEventId]."
    exit 1
}

# 4. Prueba E2E en audit.timeline
Write-Info "`n4. Ejecutando prueba E2E de produccion (acks=all) y lectura en 'audit.timeline'..."
$auditId = "aud-" + [Guid]::NewGuid().ToString().Substring(0, 8)
$auditPayload = "{`"auditId`":`"$auditId`",`"envioId`":1001,`"usuario`":`"admin@rutaexpress.cl`",`"accion`":`"CREAR_ENVIO`"}"
$produceAuditCmd = "printf '%s\n' '1001:$auditPayload' | kafka-console-producer --bootstrap-server $bootstrapInterno --topic audit.timeline --property parse.key=true --property key.separator=: --producer-property acks=all"
$prodAuditOut = & docker exec $contenedorPrincipal /bin/sh -c $produceAuditCmd 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Failure "Fallo la produccion en 'audit.timeline': $prodAuditOut"
    exit 1
}
Write-Success "Registro publicado en 'audit.timeline' [ID: $auditId]."

$consumeAuditCmd = "kafka-console-consumer --bootstrap-server $bootstrapInterno --topic audit.timeline --from-beginning --timeout-ms 10000 2>/dev/null || true"
$consumedAudit = (& docker exec $contenedorPrincipal /bin/sh -c $consumeAuditCmd) -join "`n"
if ($consumedAudit -match [regex]::Escape($auditId)) {
    Write-Success "Registro confirmado en 'audit.timeline' [ID: $auditId]."
} else {
    Write-Failure "El registro producido no fue encontrado en 'audit.timeline' [ID: $auditId]."
    exit 1
}

# 5. Verificar Kafka UI en 127.0.0.1:8085 y 3 brokers via API
Write-Info "`n5. Verificando disponibilidad de Kafka UI ($KafkaUiUri) y conteo de brokers..."
$uiReady = $false
for ($i = 1; $i -le 15; $i++) {
    try {
        $uiResponse = Invoke-WebRequest -Uri "$KafkaUiUri/actuator/health" -UseBasicParsing -TimeoutSec 3 -ErrorAction SilentlyContinue
        if ($uiResponse.StatusCode -eq 200) {
            $uiReady = $true
            break
        }
    } catch {
        try {
            $rootResp = Invoke-WebRequest -Uri "$KafkaUiUri" -UseBasicParsing -TimeoutSec 3 -ErrorAction SilentlyContinue
            if ($rootResp.StatusCode -eq 200) {
                $uiReady = $true
                break
            }
        } catch {}
    }
    Write-Host "   Esperando inicializacion de Kafka UI... (intento $i de 15)" -ForegroundColor DarkGray
    Start-Sleep -Seconds 2
}

if (-not $uiReady) {
    Write-Failure "Kafka UI no respondio en $KafkaUiUri tras multiples reintentos."
    exit 1
}
Write-Success "Kafka UI disponible en $KafkaUiUri."

try {
    $brokersJson = Invoke-RestMethod -Uri "$KafkaUiUri/api/clusters/rutaexpress-cluster/brokers" -TimeoutSec 5 -ErrorAction Stop
    $brokersCount = @($brokersJson).Count
    if ($brokersCount -eq 3) {
        Write-Success "Kafka UI reporta exactamente 3 brokers en el cluster 'rutaexpress-cluster'."
    } else {
        Write-Failure "Kafka UI reporto $brokersCount brokers en 'rutaexpress-cluster' (esperado: 3)."
        exit 1
    }
} catch {
    Write-Failure "Error al consultar la API de brokers de Kafka UI ($KafkaUiUri/api/clusters/rutaexpress-cluster/brokers): $($_.Exception.Message)"
    exit 1
}

# 6. Prueba de tolerancia a fallos (opcional, -PruebaFallo)
if ($PruebaFallo) {
    Write-Info "`n6. Ejecutando prueba de tolerancia a fallos (-PruebaFallo)..."
    $falloOk = $true
    try {
        # Fase A: Detener 1 broker (rutaexpress-kafka2)
        Write-Info "   [Fase A] Deteniendo rutaexpress-kafka2 (1 de 3 brokers caido)..."
        & docker stop rutaexpress-kafka2 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Failure "No se pudo detener el contenedor rutaexpress-kafka2."
            exit 1
        }

        $degradadoOk = $false
        for ($i = 1; $i -le 15; $i++) {
            $infoShip = Get-TopicPartitionsInfo -Container $contenedorPrincipal -Bootstrap "kafka1:29092,kafka3:29092" -TopicName "shipments.events"
            if ($null -ne $infoShip -and $infoShip.Partitions.Count -eq 3) {
                $sinLider2 = @($infoShip.Partitions | Where-Object { $_.Leader -eq 2 }).Count -eq 0
                $isr2 = @($infoShip.Partitions | Where-Object { $_.IsrCount -ne 2 }).Count -eq 0
                if ($sinLider2 -and $isr2) {
                    $degradadoOk = $true
                    break
                }
            }
            Start-Sleep -Seconds 2
        }

        if (-not $degradadoOk) {
            Write-Failure "Con rutaexpress-kafka2 detenido, las particiones de 'shipments.events' no convergieron a ISR=2 sin lider 2."
            $falloOk = $false
        } else {
            Write-Success "Con broker 2 detenido, ninguna particion tiene lider 2 e ISR=2 en todas las particiones."
        }

        $failoverId = "fo1-" + [Guid]::NewGuid().ToString().Substring(0, 8)
        $failoverPayload = "{`"eventoId`":`"$failoverId`",`"envioId`":2002,`"estadoNuevo`":`"ACEPTADO`",`"origen`":`"PRUEBA_FALLO_1`"}"
        $prodFoCmd = "printf '%s\n' '2002:$failoverPayload' | kafka-console-producer --bootstrap-server kafka1:29092,kafka3:29092 --topic shipments.events --property parse.key=true --property key.separator=: --producer-property acks=all"
        $prodFoOut = & docker exec $contenedorPrincipal /bin/sh -c $prodFoCmd 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Failure "Fallo la publicacion con 1 broker caido (se esperaba exito con ISR=2 y min.insync.replicas=2): $prodFoOut"
            $falloOk = $false
        } else {
                        $consFoCmd = "kafka-console-consumer --bootstrap-server kafka1:29092,kafka3:29092 --topic shipments.events --from-beginning --timeout-ms 10000 2>/dev/null || true"
            $consFo = (& docker exec $contenedorPrincipal /bin/sh -c $consFoCmd) -join "`n"
            if ($consFo -match [regex]::Escape($failoverId)) {
                Write-Success "Produccion (acks=all) y consumo exitosos con 1 broker detenido [ID: $failoverId]."
            } else {
                Write-Failure "El evento publicado con 1 broker detenido no fue consumido [ID: $failoverId]."
                $falloOk = $false
            }
        }

        # Fase B: Detener un segundo broker (rutaexpress-kafka3) -> debe fallar acks=all
        Write-Info "   [Fase B] Deteniendo rutaexpress-kafka3 (2 de 3 brokers caidos; ISR=1 < min.insync.replicas=2)..."
        & docker stop rutaexpress-kafka3 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Failure "No se pudo detener el contenedor rutaexpress-kafka3."
            $falloOk = $false
        } else {
            Start-Sleep -Seconds 3
            $failover2Id = "fo2-" + [Guid]::NewGuid().ToString().Substring(0, 8)
            $failover2Payload = "{`"eventoId`":`"$failover2Id`",`"envioId`":2003,`"estadoNuevo`":`"ACEPTADO`",`"origen`":`"PRUEBA_FALLO_2`"}"
            $prod2Cmd = "printf '%s\n' '2003:$failover2Payload' | kafka-console-producer --bootstrap-server kafka1:29092 --topic shipments.events --property parse.key=true --property key.separator=: --producer-property acks=all --producer-property retries=0 --producer-property max.block.ms=5000 --producer-property delivery.timeout.ms=5000 --producer-property request.timeout.ms=3000"
            $prod2Out = & docker exec $contenedorPrincipal /bin/sh -c $prod2Cmd 2>&1 | ForEach-Object { "$_" }
            $prod2Exit = $LASTEXITCODE
            $prod2Text = $prod2Out -join "`n"
            $rechazado = ($prod2Exit -ne 0) -or ($prod2Text -match "NotEnoughReplicas|Error when sending message|TimeoutException|ERROR")
            if ($rechazado) {
                Write-Success "Productor con acks=all fallo segun lo esperado al quedar solo 1 broker (min.insync.replicas=2)."
            } else {
                Write-Failure "El productor confirmo la escritura con 2 brokers caidos; debia fallar por min.insync.replicas=2. Salida: $prod2Text"
                $falloOk = $false
            }
        }
    } finally {
        # Fase C: Reiniciar ambos brokers y esperar recuperacion de ISR=3
        Write-Info "   [Fase C] Reiniciando rutaexpress-kafka2 y rutaexpress-kafka3 y esperando ISR=3 (max 60 s)..."
        & docker start rutaexpress-kafka2 rutaexpress-kafka3 | Out-Null
    }

    $recuperado = $false
    for ($i = 1; $i -le 30; $i++) {
        $todosIsr3 = $true
        foreach ($topicName in $expectedTopics) {
            $infoRec = Get-TopicPartitionsInfo -Container $contenedorPrincipal -Bootstrap $bootstrapInterno -TopicName $topicName
            if ($null -eq $infoRec -or $infoRec.Partitions.Count -ne 3) {
                $todosIsr3 = $false
                break
            }
            if (@($infoRec.Partitions | Where-Object { $_.IsrCount -ne 3 }).Count -gt 0) {
                $todosIsr3 = $false
                break
            }
        }
        if ($todosIsr3) {
            $recuperado = $true
            break
        }
        Write-Host "   Esperando reingreso de replicas al ISR=3... (intento $i de 30)" -ForegroundColor DarkGray
        Start-Sleep -Seconds 2
    }

    if ($recuperado) {
        Write-Success "Cluster recuperado: los 4 topicos volvieron a ISR=3 en todas sus particiones."
    } else {
        Write-Failure "Los topicos no recuperaron ISR=3 dentro de los 60 segundos tras reiniciar los brokers."
        $falloOk = $false
    }

    if (-not $falloOk) {
        exit 1
    }
}

Write-Host "`n========================================================================" -ForegroundColor Green
Write-Host " TODAS LAS VERIFICACIONES DEL CLUSTER KAFKA EN VERDE (OK)" -ForegroundColor Green
Write-Host "========================================================================" -ForegroundColor Green
exit 0
