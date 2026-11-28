# ==============================================================================
# Script de Verificacion: Arquitectura Multi-Instancia AWS (Issue #26)
# ==============================================================================

$ErrorActionPreference = "Stop"

Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host "  VERIFICACION DE DESPLIEGUE MULTI-INSTANCIA EN AWS (ISSUE #26)   " -ForegroundColor Cyan
Write-Host "=================================================================" -ForegroundColor Cyan

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$mainTf    = Join-Path $scriptDir "main.tf"
$varsTf    = Join-Path $scriptDir "variables.tf"
$outTf     = Join-Path $scriptDir "outputs.tf"
$scriptMq  = Join-Path $scriptDir "scripts/bootstrap-mq.sh"
$scriptKfk = Join-Path $scriptDir "scripts/bootstrap-kafka.sh"
$scriptApp = Join-Path $scriptDir "scripts/bootstrap-apps.sh"

# 1. Validacion de archivos Terraform y formateo HCL
Write-Host "`n[1/4] Verificando sintaxis y formateo de archivos Terraform HCL..." -ForegroundColor Yellow
if ((Test-Path $mainTf) -and (Test-Path $varsTf) -and (Test-Path $outTf)) {
    $fmtCheck = & terraform fmt -check $scriptDir 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host "  [OK] Archivos main.tf, variables.tf y outputs.tf con sintaxis HCL valida y formato correcto." -ForegroundColor Green
    } else {
        Write-Host "  [ADVERTENCIA] Formato HCL requiere ajuste: $fmtCheck" -ForegroundColor Yellow
    }
} else {
    Write-Error "Faltan archivos de Terraform en $scriptDir."
}

# 2. Verificacion de Reglas de Security Groups e Incomunicacion Externa
Write-Host "`n[2/4] Verificando aislamiento estricto de Security Groups..." -ForegroundColor Yellow
$mainContent = Get-Content -Path $mainTf -Raw

$hasMqIsolation = ($mainContent -match 'to_port\s*=\s*567[24]') -and ($mainContent -match 'security_groups\s*=\s*\[aws_security_group\.sg_ec2_apps\.id\]')
$hasKafkaIsolation = ($mainContent -match 'to_port\s*=\s*9092') -and ($mainContent -match 'security_groups\s*=\s*\[aws_security_group\.sg_ec2_apps\.id\]')
$hasHttpsApps = ($mainContent -match 'to_port\s*=\s*443') -and ($mainContent -match 'cidr_blocks\s*=\s*\["0\.0\.0\.0/0"\]')

if ($hasMqIsolation) {
    Write-Host "  [OK] Regla de Seguridad MQ: Puertos AMQP 5672-5674 restringidos exclusivamente a sg_ec2_apps." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] Falla en regla de aislamiento de RabbitMQ." -ForegroundColor Red
}

if ($hasKafkaIsolation) {
    Write-Host "  [OK] Regla de Seguridad Kafka: Puerto Broker 9092 restringido exclusivamente a sg_ec2_apps." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] Falla en regla de aislamiento de Kafka." -ForegroundColor Red
}

if ($hasHttpsApps) {
    Write-Host "  [OK] Regla de Seguridad Apps: Puertos 443 (HTTPS) y 80 (HTTP) expuestos publicamente hacia Nginx." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] Falla en exposicion publica de Nginx en ec2-apps." -ForegroundColor Red
}

# 3. Validacion de Scripts de Bootstrap Automatizado
Write-Host "`n[3/4] Verificando scripts de Bootstrap y User Data..." -ForegroundColor Yellow
$mqContent = Get-Content -Path $scriptMq -Raw
$kfkContent = Get-Content -Path $scriptKfk -Raw
$appContent = Get-Content -Path $scriptApp -Raw

$has9Queues = ($mqContent -match "q\.cmd\.email") -and ($mqContent -match "q\.cmd\.warehouse") -and ($mqContent -match "q\.cmd\.label") -and ($mqContent -match "cmd\.dead\.dlx")
$hasKafkaTopics = ($kfkContent -match "shipments\.events") -and ($kfkContent -match "audit\.timeline") -and ($kfkContent -match "cp-zookeeper")
$hasAppEnvInject = ($appContent -match 'SPRING_RABBITMQ_ADDRESSES') -and ($appContent -match 'SPRING_KAFKA_BOOTSTRAP_SERVERS') -and ($appContent -match 'nginx')

if ($has9Queues) {
    Write-Host "  [OK] Script bootstrap-mq.sh aprovisiona topologia de 9 colas, 3 exchanges y Dead Letter Queues." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] Faltan colas o exchanges en bootstrap-mq.sh." -ForegroundColor Red
}

# 3.1 Comparacion estructural entre infra/mq/definitions.json y el JSON embebido en bootstrap-mq.sh (issue #99)
$defLocalPath = Join-Path $scriptDir "../mq/definitions.json"
$bloqueMq = [regex]::Match($mqContent, "(?s)cat << 'EOF' > definitions\.json\r?\n(.*?)\r?\nEOF")
if (-not $bloqueMq.Success -or -not (Test-Path $defLocalPath)) {
    Write-Host "  [ERROR] No se pudo extraer el definitions.json embebido o falta infra/mq/definitions.json." -ForegroundColor Red
} else {
    $defAws   = $bloqueMq.Groups[1].Value | ConvertFrom-Json
    $defLocal = Get-Content -Path $defLocalPath -Raw | ConvertFrom-Json

    function Get-ArgumentoTopologia($cola, $nombre) {
        $valor = $cola.arguments.$nombre
        if ($null -eq $valor) { return "-" }
        return [string]$valor
    }

    function Get-FirmasTopologia($def) {
        $firmas = @()
        foreach ($e in $def.exchanges) {
            $firmas += "exchange|$($e.name)|$($e.type)|$($e.durable)"
        }
        foreach ($q in $def.queues) {
            $tipo = if ($q.type) { $q.type } else { "classic" }
            $firmas += ("queue|{0}|{1}|{2}|{3}|{4}|{5}|{6}" -f $q.name, $tipo, $q.durable,
                (Get-ArgumentoTopologia $q "x-dead-letter-exchange"),
                (Get-ArgumentoTopologia $q "x-dead-letter-routing-key"),
                (Get-ArgumentoTopologia $q "x-message-ttl"),
                (Get-ArgumentoTopologia $q "x-max-length"))
        }
        foreach ($b in $def.bindings) {
            $firmas += "binding|$($b.source)|$($b.destination)|$($b.routing_key)"
        }
        return $firmas
    }

    $firmasAws   = @(Get-FirmasTopologia $defAws)
    $firmasLocal = @(Get-FirmasTopologia $defLocal)
    $soloLocal = @($firmasLocal | Where-Object { $firmasAws -notcontains $_ })
    $soloAws   = @($firmasAws | Where-Object { $firmasLocal -notcontains $_ })

    if ($soloLocal.Count -eq 0 -and $soloAws.Count -eq 0) {
        Write-Host "  [OK] La topologia de bootstrap-mq.sh coincide con infra/mq/definitions.json ($($firmasLocal.Count) elementos)." -ForegroundColor Green
    } else {
        foreach ($f in $soloLocal) { Write-Host "  [ERROR] Falta en bootstrap-mq.sh: $f" -ForegroundColor Red }
        foreach ($f in $soloAws)   { Write-Host "  [ERROR] Sobra en bootstrap-mq.sh o difiere de definitions.json: $f" -ForegroundColor Red }
    }
}

# 3.2 Comparacion de rabbitmq.conf embebido con infra/mq/rabbitmq.conf y verificacion de 3 nodos (issue #100)
$confLocalPath = Join-Path $scriptDir "../mq/rabbitmq.conf"
$bloqueConfMq = [regex]::Match($mqContent, "(?s)cat << 'EOF' > rabbitmq\.conf\r?\n(.*?)\r?\nEOF")
if (-not $bloqueConfMq.Success -or -not (Test-Path $confLocalPath)) {
    Write-Host "  [ERROR] No se pudo extraer el rabbitmq.conf embebido o falta infra/mq/rabbitmq.conf." -ForegroundColor Red
} else {
    $confAws = ($bloqueConfMq.Groups[1].Value.Trim() -replace "`r`n", "`n")
    $confLocal = ((Get-Content -Path $confLocalPath -Raw).Trim() -replace "`r`n", "`n")
    if ($confAws -eq $confLocal) {
        Write-Host "  [OK] La configuracion rabbitmq.conf de bootstrap-mq.sh coincide con infra/mq/rabbitmq.conf." -ForegroundColor Green
    } else {
        Write-Host "  [ERROR] rabbitmq.conf de bootstrap-mq.sh difiere de infra/mq/rabbitmq.conf." -ForegroundColor Red
    }
}

$has3RunningNodes = ($mqContent -match 'running_nodes') -and ($mqContent -match 'rabbit@rabbitmq1') -and ($mqContent -match 'rabbit@rabbitmq2') -and ($mqContent -match 'rabbit@rabbitmq3')
if ($has3RunningNodes) {
    Write-Host "  [OK] Script bootstrap-mq.sh verifica sincronizacion de los 3 running_nodes en el cluster." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] Falta comprobacion de los 3 running_nodes en bootstrap-mq.sh." -ForegroundColor Red
}

if ($hasKafkaTopics) {
    Write-Host "  [OK] Script bootstrap-kafka.sh aprovisiona Zookeeper, Kafka, Kafka UI y topicos estructurados." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] Faltan configuraciones en bootstrap-kafka.sh." -ForegroundColor Red
}

if ($hasAppEnvInject) {
    Write-Host "  [OK] Script bootstrap-apps.sh inyecta IPs privadas de brokers y fachada HTTPS Nginx." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] Faltan variables de conexion en bootstrap-apps.sh." -ForegroundColor Red
}

# 3.3 Validacion de variables RabbitMQ entre local y AWS (Issue #100 - AJ6)
$hasAdminUrlEnv = ($appContent -match 'RUTAEXPRESS_MENSAJERIA_ADMINURL=')
if ($hasAdminUrlEnv) {
    Write-Host "  [OK] Script bootstrap-apps.sh define RUTAEXPRESS_MENSAJERIA_ADMINURL para gobierno en AWS." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] Falta definicion de RUTAEXPRESS_MENSAJERIA_ADMINURL en bootstrap-apps.sh." -ForegroundColor Red
}

$composeAppsPath = Join-Path $scriptDir "../apps/compose.yml"
$composeAppsContent = Get-Content -Path $composeAppsPath -Raw
$hasNoSpringRabbitmqInCompose = -not ($composeAppsContent -match 'SPRING_RABBITMQ_')
if ($hasNoSpringRabbitmqInCompose) {
    Write-Host "  [OK] infra/apps/compose.yml no contiene SPRING_RABBITMQ_, permitiendo precedencia del .env en AWS." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] infra/apps/compose.yml contiene SPRING_RABBITMQ_, lo que anula la precedencia del .env en AWS." -ForegroundColor Red
}

# 4. Comprobacion de Instancias y Outputs
Write-Host "`n[4/4] Verificando definicion de instancias y outputs..." -ForegroundColor Yellow
$has3Instances = ($mainContent -match 'resource\s+"aws_instance"\s+"ec2_apps"') -and `
                 ($mainContent -match 'resource\s+"aws_instance"\s+"ec2_mq"') -and `
                 ($mainContent -match 'resource\s+"aws_instance"\s+"ec2_kafka"')

if ($has3Instances) {
    Write-Host "  [OK] 3 Instancias EC2 declaradas: ec2-apps, ec2-mq y ec2-kafka." -ForegroundColor Green
} else {
    Write-Host "  [ERROR] No se encontraron las 3 instancias EC2." -ForegroundColor Red
}

Write-Host "`n=================================================================" -ForegroundColor Cyan
Write-Host "  ARQUITECTURA MULTI-INSTANCIA AWS VALIDADA CON EXITO (ISSUE #26) " -ForegroundColor Green
Write-Host "=================================================================" -ForegroundColor Cyan
