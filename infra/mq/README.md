# Infraestructura RabbitMQ - RutaExpress (Issue #17 e Issue #100)

Cluster de mensajeria RabbitMQ de tres nodos con Quorum Queues para el enrutamiento y procesamiento asincrono de comandos de RutaExpress (correo, ticket de bodega y generacion de etiquetas).

---

## 1. Topologia del Cluster y Puertos

El cluster opera con tres nodos configurados de forma declarativa mediante `classic_config` en `rabbitmq.conf` y replica sus colas mediante el algoritmo de consenso Raft.

| Servicio | Contenedor | Hostname / Nodo | Puerto AMQP | Puerto Management UI / API | Volumen de Datos |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `rabbitmq1` | `rutaexpress-rabbitmq1` | `rabbit@rabbitmq1` | `5672` | `15672` | `rutaexpress_rabbitmq1_data` |
| `rabbitmq2` | `rutaexpress-rabbitmq2` | `rabbit@rabbitmq2` | `5673` | `15673` | `rutaexpress_rabbitmq2_data` |
| `rabbitmq3` | `rutaexpress-rabbitmq3` | `rabbit@rabbitmq3` | `5674` | `15674` | `rutaexpress_rabbitmq3_data` |

- **Imagen:** `rabbitmq:3.13.7-management-alpine` fijada en local y en AWS.
- **Red interna:** `rutaexpress-net` (bridge).
- **Cookie de Erlang:** compartida mediante la variable `RABBITMQ_ERLANG_COOKIE`, inyectada desde un archivo `.env` no versionado en local y generada de forma automatica en el host en AWS (`openssl rand -hex 32`).
- **Gestion de particiones:** `cluster_partition_handling = pause_minority` (el lado minoritario se pausa para evitar split-brain).
- **Limite de memoria:** `vm_memory_high_watermark.absolute = 512MiB` por nodo y `mem_limit: 768m` en cada contenedor.

### Por que tres nodos y no dos (Consenso y Mayoria de Quorum)
Las Quorum Queues requieren mayoria estricta para operar y elegir lider: $(N/2)+1$.
- Con 2 nodos, la mayoria es $(2/2)+1 = 2$. No tolera ningun fallo (0 fallos tolerados): la perdida de cualquiera de los dos nodos deja a las 9 colas sin mayoria y sin servicio.
- Con 3 nodos, la mayoria es $(3/2)+1 = 2$. Tolera la caida de 1 nodo: si cae un nodo (incluso el lider), los otros 2 eligen nuevo lider y continuan operando sin perdida de mensajes ni indisponibilidad.

### Limitacion de Despliegue en Host Unico
Tanto en el entorno local (Docker Desktop) como en AWS (`ec2-mq`), los tres nodos se ejecutan sobre un solo host. Esta arquitectura tolera caidas de procesos, contenedores y bloqueos internos de Erlang con conmutacion automatica, pero no ofrece tolerancia a desastres ante la caida fisica o destruccion de la maquina virtual anfitriona.

---

## 2. Topologia Declarativa y Estrategia de Colas Quorum (Tabla D4)

La topologia se define en `infra/mq/definitions.json` y se inicializa en el arranque del primer nodo. El reconciliador continuo de miembros (`continuous_membership_reconciliation`) expande automaticamente el tamano de replica a 3 nodos (`target_group_size = 3`).

| Familia | Tipo de Cola | Desborde (`x-overflow`) | Estrategia Dead-Letter | Argumentos Totales | Justificacion Tecnica |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Principales (3)** (`q.cmd.email`, `q.cmd.warehouse`, `q.cmd.label`) | quorum | `drop-head` | a lo sumo una vez (*at-most-once*) | 5: `x-dead-letter-exchange`, `x-dead-letter-routing-key`, `x-message-ttl`, `x-max-length`, `x-queue-type` | Mantiene la semantica de no rechazar publicaciones entrantes ante colas llenas. Los mensajes descartados por limite van a DLQ. |
| **DLQ (3)** (`*.dlq`) | quorum | `drop-head` | sin DLX | 3: `x-message-ttl`, `x-max-length`, `x-queue-type` | Retiene mensajes con fallo definitivo durante 7 dias (604800000 ms) o hasta 50000 mensajes. |
| **Espera `.retry` (3)** (`*.retry`) | quorum | `reject-publish` | **al menos una vez** (*at-least-once*) | 6: `x-dead-letter-exchange`, `x-dead-letter-routing-key`, `x-dead-letter-strategy`, `x-message-ttl`, `x-overflow`, `x-queue-type` | Todos los mensajes salen por dead-letter hacia `cmd.direct` al expirar el TTL (10 s). La estrategia al menos una vez exige `reject-publish` y garantiza que ningun reintento se pierda durante una conmutacion de lider. |

### Respaldo de Crecimiento de Replicas
Si la reconciliacion continua no actuara de inmediato, las replicas pueden incrementarse manualmente con:
```bash
docker exec rutaexpress-rabbitmq1 rabbitmq-queues grow rabbit@rabbitmq2 all
docker exec rutaexpress-rabbitmq1 rabbitmq-queues grow rabbit@rabbitmq3 all
```

### Colas Dinamicas del Administrador (#97)
Las colas creadas dinamicamente a traves de la API de administracion (`ms-rutaexpress-mensajeria`) se declaran como clasicas (`new Queue(...)`) y residen en el nodo al que se conecta el cliente en ese momento.

---

## 3. Matriz de Enlaces (Bindings)

Son 15 enlaces declarados. Por cada caso de uso (email, warehouse, label):

| Exchange | Tipo | Cola Destino | Clave de Enrutamiento |
| :--- | :--- | :--- | :--- |
| `cmd.direct` | direct | cola principal | `email.send` / `warehouse.ticket` / `label.gen` |
| `cmd.topic` | topic | cola principal | `email.*` / `warehouse.#` / `label.*` |
| `cmd.dead.dlx` | direct | DLQ | `<caso>.dead` |
| `cmd.dead.dlx` | direct | DLQ | clave original (`email.send`, `warehouse.ticket`, `label.gen`) |
| `cmd.dead.dlx` | direct | DLQ | nombre de la propia DLQ |

Las colas `.retry` no tienen bindings explicitos hacia exchanges: reciben mensajes por publicacion directa a su nombre y, tras expirar el TTL, su dead-letter los reenvia a `cmd.direct` con la clave original.

---

## 4. Guia de Ejecucion y Migracion

### 4.1 Configuracion Inicial (Local)
1. Copiar el archivo de variables de entorno de ejemplo:
   ```powershell
   Copy-Item infra/mq/.env.example infra/mq/.env
   ```
2. Asignar un valor aleatorio a `RABBITMQ_ERLANG_COOKIE` en `infra/mq/.env` (por ejemplo con `openssl rand -hex 32`).

### 4.2 Levantar el Cluster
```bash
docker compose -f infra/mq/compose.yml up -d
```

### 4.3 Suite de Verificacion Autonoma
```powershell
# Verificacion estandar de topologia y 3 nodos
powershell -ExecutionPolicy Bypass -File infra/mq/verificar_mq.ps1

# Verificacion completa con prueba de caida de rabbitmq1 y conmutacion de lider
powershell -ExecutionPolicy Bypass -File infra/mq/verificar_mq.ps1 -PruebaCaida
```

### 4.4 Detener el Cluster
```bash
docker compose -f infra/mq/compose.yml down
```

### 4.5 Reinicio Limpio con Eliminacion de Volumenes
```bash
docker compose -f infra/mq/compose.yml down -v
```

### 4.6 Migracion desde el nodo unico anterior (Issue #17 -> Issue #100)
- En local, al ejecutar `docker compose down` e iniciar el nuevo compose de 3 nodos, el volumen antiguo `rutaexpress_rabbitmq_data` queda huerfano y fuera de uso.
- Para eliminar el volumen antiguo, ejecutar unicamente previa aprobacion:
  ```bash
  docker volume rm rutaexpress_rabbitmq_data
  ```
- En AWS, la migracion se ejecuta desde cero mediante Terraform (ver seccion 5.3: Procedimiento A).

### 4.7 Orden de Despliegue Obligatorio
1. Levantar el broker RabbitMQ (`infra/mq/compose.yml` en local o `bootstrap-mq.sh` en AWS) y verificar que las 9 colas existan como Quorum Queues con 3 miembros.
2. Desplegar `ms-rutaexpress-notificaciones` (declara los beans quorum compatibles; si el broker tuviera colas clasicas rechazaria con `PRECONDITION_FAILED` 406).
3. Desplegar `ms-rutaexpress-envios` y `ms-rutaexpress-mensajeria`.

---

## 5. Fuente de verdad y recreacion de colas (Issue #99, Issue #106 e Issue #100)

### 5.1 Fuente de verdad
La fuente autoritativa de la topologia son los beans de `ms-rutaexpress-notificaciones` (`TopologiaRabbitMQConfig`) y las propiedades `rutaexpress.mensajeria.*`. `definitions.json` y `infra/aws-ec2/scripts/bootstrap-mq.sh` preaprovisionan la misma topologia para que el cluster tenga las colas antes del primer arranque de los servicios. `infra/aws-ec2/verificar_despliegue_aws.ps1` compara ambos archivos y reporta cualquier diferencia. `ms-rutaexpress-envios` declara solo el exchange `cmd.direct`, en el que publica.

### 5.2 Por que cambiar un argumento obliga a recrear la cola
`PRECONDITION_FAILED` (406) es el error con el que RabbitMQ rechaza declarar un recurso que ya existe con atributos o argumentos incompatibles. La declaracion solo es idempotente si los argumentos son exactamente identicos.
- Si cambia un argumento (TTL, largo maximo, DLX, o estrategia dead-letter), la cola existente debe eliminarse y crearse de nuevo antes de desplegar la version del servicio que declara el valor nuevo.
- **Incompatibilidad estructural de tipo:** RabbitMQ no permite cambiar el tipo de cola (`classic` a `quorum`) en caliente. Si existe una cola clasica y se intenta redeclarar como quorum, RabbitMQ arroja `PRECONDITION_FAILED`. Por tal razon, migrar a cluster de colas quorum exige recrear las colas o desplegar en volumenes nuevos.
- Las colas de espera `q.cmd.*.retry` fijan su TTL mediante la propiedad `rutaexpress.mensajeria.reintentos.espera-ms`. Modificar este valor altera el atributo `x-message-ttl` y por tanto exige recrear las tres colas de espera antes del despliegue del servicio.

### 5.3 Procedimiento A: desplegar desde cero (laboratorio academico)
Lo ejecuta el usuario a mano; ningun script del repositorio lo invoca. Los mensajes pendientes se pierden.
- `terraform destroy` y luego `terraform apply`, o
- `terraform apply -replace=aws_instance.ec2_mq -replace=aws_instance.ec2_apps`.

Con `-replace` sobre `ec2_mq` la IP privada cambia. Como `ec2_apps` la recibe al crearse y su `user_data` no se vuelve a ejecutar, tambien debe reemplazarse `ec2_apps`.

### 5.4 Procedimiento B: en caliente, sin reemplazar instancias
1. Detener `ms-rutaexpress-notificaciones` en `ec2_apps`.
2. Verificar en la consola `15672` de `rutaexpress-rabbitmq1` que las colas esten vacias, o aceptar la perdida de sus mensajes.
3. Por SSH a `ec2_mq`, reemplazar `/opt/rutaexpress/mq/definitions.json` por la version quorum alineada. Este paso es obligatorio: si al reiniciar queda el JSON antiguo, la importacion vuelve a crear colas clasicas o sin TTL y el conflicto reaparece.
4. Eliminar las colas necesarias (en la consola web o ejecutando `docker exec rutaexpress-rabbitmq1 rabbitmqctl delete_queue <nombre>`). Recordar que el tipo de cola no cambia en caliente: las colas clasicas deben eliminarse por completo para permitir su recreacion como quorum.
5. Ejecutar `docker compose restart` en `/opt/rutaexpress/mq`.
6. Levantar la nueva version de notificaciones.

En local no hace falta recrear nada: `definitions.json` ya contiene los argumentos objetivo de quorum queues.

### 5.5 Limites de la DLQ
Una DLQ llena (50000 mensajes) o con mensajes de mas de 7 dias (604800000 ms) descarta mensajes en silencio (`drop-head`). Conviene monitorear las DLQ antes de que alcancen esos limites.

### 5.6 Consideraciones operacionales de reintentos (Issue #106)
- **Riesgo B22 (Mensajes duplicados tras fallo de ACK del original):** La arquitectura garantiza entrega *at-least-once* (al menos una vez). Primero se confirma la publicacion de la copia en la cola de espera y luego se ejecuta el `basicAck` del mensaje original. Si ocurre una caida de red o del consumidor entre la confirmacion de la copia y el ACK del original, el mensaje original volvera a entregarse y coexistira con la copia. Este riesgo es aceptado; la deduplicacion idempotente basada en `eventoId` se aborda en el issue #92.
- **Riesgo B23 (Reordenamiento de mensajes):** Al fallar temporalmente el procesamiento, la copia del mensaje pasa por la cola de espera antes de ser reinyectada a la cola principal. Los mensajes subsiguientes que no fallen pueden procesarse antes del mensaje reintentado. El sistema acepta este comportamiento para operaciones que no requieren garantia estricta de orden FIFO.

---

## 6. Microservicio Administrador y Recursos Protegidos (Issue #97)

Para evitar colisiones entre la topologia del sistema y los recursos declarados dinamicamente por administradores mediante la API REST, se define una convencion estricta de prefijos protegidos implementada en `ms-rutaexpress-mensajeria`.

### 6.1 Convencion de Prefijos del Sistema
Toda topologia interna de los microservicios de negocio utiliza de forma obligatoria los siguientes prefijos:
- Colas del sistema: prefijo `q.cmd.` (por ejemplo `q.cmd.email`, `q.cmd.warehouse`, `q.cmd.label`, sus DLQ `q.cmd.*.dlq` y sus colas de espera `q.cmd.*.retry`).
- Exchanges del sistema: prefijo `cmd.` (por ejemplo `cmd.direct`, `cmd.topic`, `cmd.dead.dlx`).
- Recursos internos de RabbitMQ: prefijo `amq.` (exchanges predeterminados del broker).
- Exchange predeterminado: vacio (`""`).

### 6.2 Reglas de Proteccion en `ms-rutaexpress-mensajeria`
El microservicio administrador rechaza con codigo HTTP 409 (Conflicto):
1. Creacion de colas o exchanges que comiencen con `q.cmd.`, `cmd.` o `amq.`.
2. Eliminacion de colas o exchanges que comiencen con `q.cmd.`, `cmd.` o `amq.`.
3. Creacion o eliminacion de bindings cuyo exchange o cola destino pertenezca a la topologia protegida.
4. Asignacion de un exchange muerto (`x-dead-letter-exchange`) que sea un exchange protegido del sistema.

### 6.3 Canal de Administracion
La administracion se expone a traves de `ms-rutaexpress-bff` bajo la ruta `/api/bff/mensajeria/**`, restringida exclusivamente al rol `ROLE_ADMIN` y reenviada internamente a `ms-rutaexpress-mensajeria` con autenticacion interna `X-Servicio-Interno`.

---

## 7. Guia de Demostracion de 2 Minutos (Presentacion EP4)

Procedimiento para evidenciar alta disponibilidad y tolerancia a caidas ante comision evaluadora:

1. **Estado inicial del cluster:**
   ```bash
   docker exec rutaexpress-rabbitmq1 rabbitmqctl cluster_status
   ```
   Verificar que la seccion `running_nodes` liste los tres nodos: `rabbit@rabbitmq1`, `rabbit@rabbitmq2` y `rabbit@rabbitmq3`.

2. **Inspeccion de Quorum Queues en el panel web:**
   Abrir en el navegador `http://localhost:15672` (o IP publica de `ec2-mq`).
   Ir a la pestana **Queues**: comprobar que las 12 colas muestran tipo `quorum`, un lider asignado y 3 miembros (`+2 replicas`).

3. **Exchanges del sistema:**
   En la pestana **Exchanges**, mostrar que `cmd.direct`, `cmd.topic` y `cmd.dead.dlx` continuan activos con sus enlaces.

4. **Simulacion de fallo del nodo lider:**
   Detener el contenedor principal:
   ```bash
   docker stop rutaexpress-rabbitmq1
   ```

5. **Conmutacion inmediata y observacion en nodo de respaldo:**
   Abrir el panel del segundo nodo en `http://localhost:15673`.
   Comprobar que:
   - El cluster sigue operativo con mayoria de 2 nodos.
   - Las 12 colas siguen disponibles.
   - Se reeligio automaticamente un nuevo lider (`rabbit@rabbitmq2` o `rabbit@rabbitmq3`).
   - Los mensajes encolados se conservaron intactos.

6. **Publicacion continua desde la aplicacion:**
   Emitir una solicitud de envio desde la aplicacion web (frontend).
   Verificar en los registros de `ms-rutaexpress-notificaciones` que el comando fue consumido y procesado con exito a traves del nodo superviviente sin interrupciones.

7. **Recuperacion y reintegracion del nodo caido:**
   Reiniciar el nodo:
   ```bash
   docker start rutaexpress-rabbitmq1
   ```
   Ejecutar nuevamente `rabbitmqctl cluster_status` y comprobar que `rabbit@rabbitmq1` se reintegro de inmediato al cluster con los 3 nodos sincronizados.

### Cola de registro de mensajes no entregados (`q.cmd.dead.registro`)

La cola `q.cmd.dead.registro` recibe una copia de cada mensaje derivado por el broker hacia `cmd.dead.dlx` con las cuatro claves `*.dead` (`email.dead`, `warehouse.dead`, `label.dead` y `ticket.generado.dead`). Un consumidor en `ms-rutaexpress-notificaciones` la lee para registrar metadatos saneados en el log y actualizar las estadisticas, sin vaciar las DLQ originales (que conservan el mensaje visible en la consola). No tiene `x-dead-letter-exchange` para evitar ciclos si un mensaje vence por TTL, y no enlaza claves de publicacion manual.
