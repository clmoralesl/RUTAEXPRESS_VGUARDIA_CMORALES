# Infraestructura Apache Kafka y Zookeeper (Cluster 3x3) - RutaExpress (Issue #104)

Este directorio contiene la definicion contenerizada de la plataforma de streaming de eventos distribuida de **RutaExpress**, compuesta por un ensamble **Zookeeper de 3 nodos**, un cluster **Apache Kafka de 3 brokers**, el inicializador de topicos `kafka-init` y la consola web **Kafka UI**.

---

## 1. Arquitectura, Topologia y Puertos

| Servicio | Contenedor | Puerto Host | Puerto Contenedor | Protocolo | Proposito |
|---|---|---|---|---|---|
| `zookeeper1` | `rutaexpress-zookeeper1` | `2181` | `2181` | TCP | Nodo 1 del ensamble Zookeeper (quorum de 2 sobre 3) |
| `zookeeper2` | `rutaexpress-zookeeper2` | `2182` | `2181` | TCP | Nodo 2 del ensamble Zookeeper (diagnostico) |
| `zookeeper3` | `rutaexpress-zookeeper3` | `2183` | `2181` | TCP | Nodo 3 del ensamble Zookeeper (diagnostico) |
| `kafka1` | `rutaexpress-kafka1` | `9092` | `9092` (Host) / `29092` (Docker) | Kafka PLAINTEXT | Broker 1 del cluster |
| `kafka2` | `rutaexpress-kafka2` | `9093` | `9093` (Host) / `29092` (Docker) | Kafka PLAINTEXT | Broker 2 del cluster |
| `kafka3` | `rutaexpress-kafka3` | `9094` | `9094` (Host) / `29092` (Docker) | Kafka PLAINTEXT | Broker 3 del cluster |
| `kafka-ui` | `rutaexpress-kafka-ui` | `8085` | `8080` | HTTP | Consola de administracion y monitoreo de brokers, topicos e ISR |

* **URL Kafka UI:** `http://127.0.0.1:8085`
* **Nombre del cluster en UI:** `rutaexpress-cluster`
* **Bootstrap interno (Docker):** `kafka1:29092,kafka2:29092,kafka3:29092`
* **Bootstrap externo (Host):** `localhost:9092,localhost:9093,localhost:9094`
* **Politicas del cluster:** `default.replication.factor=3`, `min.insync.replicas=2`, `unclean.leader.election.enable=false`, `auto.create.topics.enable=false`. Con `acks=all` en productores, el cluster tolera la caida de 1 broker sin perdida de datos ni indisponibilidad y rechaza escrituras si caen 2 brokers.

---

## 2. Topologia de Topicos Requeridos

Los topicos son creados exclusivamente por `kafka-init` una vez que los 3 brokers estan registrados:

| Topico | Particiones | Factor Replicacion | `min.insync.replicas` | Clave (`Key`) | Limpieza | Retencion | Proposito |
|---|---|---|---|---|---|---|---|
| **`shipments.events`** | `3` | `3` | `2` | `envioId.toString()` | `delete` | 7 dias (`604800000 ms`) | Eventos de ciclo de vida (`CREADO`, `ACEPTADO`, `EN_BODEGA`, `EN_RUTA`, `ENTREGADO`, `CANCELADO`). |
| **`audit.timeline`** | `3` | `3` | `2` | `envioId.toString()` | `compact,delete` | 30 dias (`2592000000 ms`) | Historial inmutable para trazabilidad y linea de tiempo de auditoria. |
| **`shipments.events.DLT`** | `3` | `3` | `2` | `envioId.toString()` | `delete` | 14 dias (`1209600000 ms`) | Dead Letter Topic para errores de consumo en eventos de envios. |
| **`audit.timeline.DLT`** | `3` | `3` | `2` | `envioId.toString()` | `delete` | 14 dias (`1209600000 ms`) | Dead Letter Topic para errores en el pipeline de auditoria. |

### Estrategia de Particionamiento
* Todos los eventos se publican con `key = envioId.toString()`, asegurando que los eventos de un mismo envio caigan en la misma particion y mantengan su orden secuencial.

---

## 3. Orden de Arranque y Red Docker

`infra/kafka/compose.yml` utiliza la red externa `rutaexpress-net`, creada por `infra/mq/compose.yml`. `infra/apps/compose.yml` tambien se conecta a `rutaexpress-net` para los microservicios que consumen o producen en Kafka y RabbitMQ, sin requerir comandos `docker network connect` manuales.

Orden obligatorio para levantar el stack local:

```powershell
docker compose -f infra/mq/compose.yml up -d
docker compose -f infra/kafka/compose.yml up -d
docker compose -f infra/apps/compose.yml up -d
```

---

## 4. Guia de Ejecucion Rapida y Limpieza

### Verificar el Cluster (Modo Basico y Tolerancia a Fallos)
```powershell
powershell -ExecutionPolicy Bypass -File infra/kafka/verificar_kafka.ps1
powershell -ExecutionPolicy Bypass -File infra/kafka/verificar_kafka.ps1 -PruebaFallo
```

### Detener los Servicios
```powershell
docker compose -f infra/kafka/compose.yml down
```

### Limpieza de Volumenes Antiguos (Migracion desde Broker Unico)
Si existian volumenes del esquema anterior de un solo nodo, eliminarlos tras detener el stack:
```powershell
docker compose -f infra/kafka/compose.yml down
docker volume rm rutaexpress_zookeeper_data rutaexpress_zookeeper_log rutaexpress_kafka_data
```

### Reinicio Limpio del Cluster de 3 Nodos
```powershell
docker compose -f infra/kafka/compose.yml down -v
```
