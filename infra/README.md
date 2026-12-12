# Guia de Consolas de Mensajeria para la Presentacion (Issue #141)

Procedimiento operativo para demostrar Kafka UI y RabbitMQ Management en entorno local y en AWS EC2 sin modificar topologias de negocio.

---

## 1. Antes de iniciar (AWS)

1. Iniciar el laboratorio de AWS Academy y cargar las credenciales temporales en PowerShell.
2. Obtener la IP publica actual y actualizar `allowed_admin_cidr = "<ip-actual>/32"` en `infra/aws-ec2/terraform.tfvars` (no se admite `/0` ni valor omitido).
3. Refrescar el estado si el laboratorio fue reiniciado (las IP publicas pueden cambiar):
   ```powershell
   cd infra/aws-ec2
   terraform apply -refresh-only
   terraform output urls_acceso
   cd ../..
   ```
   Nota: en Windows, Terraform requiere Avast desactivado para cargar el proveedor AWS.
   Si cambio la red del presentador (por ejemplo en la sede), actualizar `allowed_admin_cidr` y ejecutar `terraform plan` comprobando que solo modifique *security groups*, luego `terraform apply`. Las instancias tienen `ignore_changes = [ami]` para evitar reemplazos accidentales.
   Si las instancias fueron reemplazadas con `-replace`, volver a inyectar el wallet de Oracle con `infra/aws-ec2/inyectar_wallet.ps1`.
4. Verificar el estado de ambas consolas (solo lectura, desde la raiz del repositorio):
   ```powershell
   $env:RUTAEXPRESS_RABBIT_CLAVE = "<clave-rabbit>"
   powershell -ExecutionPolicy Bypass -File infra/verificar_consolas.ps1 -KafkaUiUrl "http://<ec2_kafka_public_ip>:8085" -RabbitUrl "http://<ec2_mq_public_ip>:15672"
   Remove-Item Env:RUTAEXPRESS_RABBIT_CLAVE
   ```
   Codigo `0` (`VERDE`) confirma 3 brokers Kafka, 4 topicos con 3 particiones y 3 replicas al dia, 3 nodos RabbitMQ activos, 12 colas quorum con 3 miembros y 3 exchanges. Kafka UI puede tardar en reflejar la caida de un broker en su contador de brokers; ante cualquier discrepancia, manda el resultado de `infra/verificar_consolas.ps1`.

---

## 2. Acceso a las consolas y riesgo aceptado

| Consola | Local (`127.0.0.1`) | AWS EC2 (`terraform output urls_acceso`) |
| :--- | :--- | :--- |
| Kafka UI | `http://127.0.0.1:8085/` | `http://<ec2_kafka_public_ip>:8085/` |
| RabbitMQ Management (nodo 1) | `http://127.0.0.1:15672/` | `http://<ec2_mq_public_ip>:15672/` |
| RabbitMQ Management (nodo 2) | `http://127.0.0.1:15673/` | `http://<ec2_mq_public_ip>:15673/` |
| RabbitMQ Management (nodo 3) | `http://127.0.0.1:15674/` | `http://<ec2_mq_public_ip>:15674/` |

En local, los puertos de las consolas se publican solo en `127.0.0.1` para evitar exposicion en la red local.

**Riesgo aceptado (D5):** se mantienen `guest/guest` en RabbitMQ y Kafka UI sin autenticacion ni modo de solo lectura. El acceso en AWS queda restringido por `allowed_admin_cidr` (`/32`) a la IP del presentador. Kafka UI no aplica la proteccion de prefijos del microservicio `ms-rutaexpress-mensajeria-kafka`; durante la demostracion solo se crea, modifica y elimina el topico `demo.presentacion`, nunca los topicos de negocio (`shipments.events`, `audit.timeline` ni sus `.DLT`).

---

## 3. Recorrido en Kafka UI

1. **Brokers:** abrir la seccion **Brokers** y confirmar que aparecen 3 brokers activos.
2. **Topics:** abrir **Topics** y mostrar `shipments.events`, `audit.timeline`, `shipments.events.DLT` y `audit.timeline.DLT`, verificando 3 particiones, factor de replicacion 3 e ISR (*in-sync replicas*) al dia (0 particiones sin replicar).
3. **Crear, modificar y eliminar topico temporal:**
   - Seleccionar **Add a Topic**, nombrar `demo.presentacion`, configurar **3 particiones** y **factor de replicacion 3**, y crear.
   - Entrar a `demo.presentacion`, pestana **Settings**, editar `retention.ms` (por ejemplo `3600000`) y guardar.
   - Confirmar el cambio y luego eliminar `demo.presentacion` mediante **Remove Topic**. No modificar ni eliminar ningun topico de negocio.
4. **Consumers:** abrir **Consumers** y mostrar los grupos `auditoria-group` y `reportes-group`.

---

## 4. Demostracion de retraso (*lag*) en Kafka

En AWS, los comandos `docker stop` y `docker start` se ejecutan por SSH en `ec2-apps` anteponiendo `sudo`.

1. Detener el consumidor de auditoria:
   ```powershell
   docker stop ms-rutaexpress-auditoria
   ```
2. Crear un envio desde la aplicacion web.
3. En Kafka UI > **Consumers** > `auditoria-group`, observar que el *lag* aumenta (mensajes pendientes en `shipments.events`).
4. Iniciar nuevamente el servicio:
   ```powershell
   docker start ms-rutaexpress-auditoria
   ```
5. Recargar la vista en Kafka UI y verificar que el *lag* vuelve a `0`.

---

## 5. Recorrido en RabbitMQ Management

1. **Overview:** confirmar que los 3 nodos (`rabbit@rabbitmq1`, `rabbit@rabbitmq2`, `rabbit@rabbitmq3`) figuran en ejecucion.
2. **Queues and Streams:** verificar las 12 colas de tipo `quorum` con 3 miembros cada una:
   - `q.cmd.email`, `q.cmd.email.retry`, `q.cmd.email.dlq`
   - `q.cmd.warehouse`, `q.cmd.warehouse.retry`, `q.cmd.warehouse.dlq`
   - `q.cmd.label`, `q.cmd.label.retry`, `q.cmd.label.dlq`
   - `q.evt.ticket.generado`, `q.evt.ticket.generado.dlq`
   - `q.cmd.dead.registro` (cola de registro de mensajes no entregados)
3. **Exchanges:** verificar que existen `cmd.direct`, `cmd.topic` y `cmd.dead.dlx` con sus enlaces activos.

---

## 6. Demostracion de mensaje encolado en RabbitMQ

En AWS, los comandos `docker stop` y `docker start` se ejecutan por SSH en `ec2-apps` anteponiendo `sudo`.

1. Detener el consumidor de notificaciones:
   ```powershell
   docker stop ms-rutaexpress-notificaciones
   ```
2. Aceptar en sucursal un envio en estado `CREADO` (pasa a `ACEPTADO`). Crear un envio solo publica en Kafka; la aceptacion en sucursal publica los comandos de correo y ticket en RabbitMQ.
3. En RabbitMQ Management > **Queues and Streams**, verificar que aumenta el contador **Ready** en `q.cmd.email` y `q.cmd.warehouse`.
4. Iniciar nuevamente el servicio:
   ```powershell
   docker start ms-rutaexpress-notificaciones
   ```
5. Confirmar que el contador **Ready** vuelve a `0`, que `q.cmd.email.dlq` no aumento y que el correo llego (Gmail o Mailpit segun la configuracion). Si `q.cmd.email.dlq` aumento, revisar `docker logs ms-rutaexpress-notificaciones`; en local, comprobar que Avast no intercepte el correo saliente.

---

## 7. Demostracion de DLQ (Dead Letter Queue)

1. En RabbitMQ Management, abrir **Exchanges** y seleccionar `cmd.direct`.
2. Desplegar **Publish message**.
3. Ingresar:
   - **Routing key:** `email.send`
   - **Payload:** `prueba-dlq`
4. Pulsar **Publish message**.
5. Ir a **Queues and Streams** y verificar que `q.cmd.email.dlq` recibe el mensaje (el texto no es JSON valido, falla la conversion antes del consumidor y RabbitMQ lo deriva a la DLQ).

---

## 8. Si algo falla (logs por SSH en AWS)

Obtener los comandos exactos desde `infra/aws-ec2`:
```powershell
terraform output comandos_ssh
```

En cada instancia, revisar estado y registros de los contenedores:
```bash
sudo docker ps -a
sudo docker logs --tail 100 rutaexpress-kafka-ui
sudo docker logs --tail 100 rutaexpress-rabbitmq1
sudo docker logs --tail 100 ms-rutaexpress-notificaciones
```
