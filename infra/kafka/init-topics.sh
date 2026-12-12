#!/bin/sh
# =====================================================================
# Script de Inicializacion de Topicos Kafka - RutaExpress (Issue #104)
# =====================================================================

set -e

BOOTSTRAP_SERVER=${BOOTSTRAP_SERVER:-"kafka1:29092,kafka2:29092,kafka3:29092"}

echo "[INFO] Esperando a que los 3 brokers de Kafka ($BOOTSTRAP_SERVER) esten listos..."
while true; do
  BROKERS=$(kafka-broker-api-versions --bootstrap-server "$BOOTSTRAP_SERVER" 2>/dev/null | grep -c '(id:' || true)
  if [ "$BROKERS" -ge 3 ]; then
    break
  fi
  echo "[INFO] Brokers registrados actualmente: $BROKERS/3. Reintentando en 3 segundos..."
  sleep 3
done

echo "[OK] Cluster Kafka con 3 brokers disponible. Procediendo a crear topicos requeridos..."

# 1. shipments.events: Topico troncal de eventos de ciclo de vida (3 particiones, RF 3, min.insync.replicas=2, 7 dias de retencion)
echo "[INFO] Creando topico 'shipments.events'..."
kafka-topics --bootstrap-server "$BOOTSTRAP_SERVER" \
  --create --if-not-exists \
  --topic shipments.events \
  --partitions 3 \
  --replication-factor 3 \
  --config min.insync.replicas=2 \
  --config retention.ms=604800000

# 2. audit.timeline: Topico especializado de auditoria inmutable (3 particiones, RF 3, min.insync.replicas=2, compact,delete, 30 dias)
echo "[INFO] Creando topico 'audit.timeline'..."
kafka-topics --bootstrap-server "$BOOTSTRAP_SERVER" \
  --create --if-not-exists \
  --topic audit.timeline \
  --partitions 3 \
  --replication-factor 3 \
  --config min.insync.replicas=2 \
  --config cleanup.policy=compact,delete \
  --config retention.ms=2592000000

# 3. shipments.events.DLT: Dead Letter Topic para eventos de envios (3 particiones, RF 3, min.insync.replicas=2, 14 dias)
echo "[INFO] Creando topico 'shipments.events.DLT'..."
kafka-topics --bootstrap-server "$BOOTSTRAP_SERVER" \
  --create --if-not-exists \
  --topic shipments.events.DLT \
  --partitions 3 \
  --replication-factor 3 \
  --config min.insync.replicas=2 \
  --config retention.ms=1209600000

# 4. audit.timeline.DLT: Dead Letter Topic para eventos de auditoria (3 particiones, RF 3, min.insync.replicas=2, 14 dias)
echo "[INFO] Creando topico 'audit.timeline.DLT'..."
kafka-topics --bootstrap-server "$BOOTSTRAP_SERVER" \
  --create --if-not-exists \
  --topic audit.timeline.DLT \
  --partitions 3 \
  --replication-factor 3 \
  --config min.insync.replicas=2 \
  --config retention.ms=1209600000

echo "[OK] Topicos creados exitosamente en Kafka:"
kafka-topics --bootstrap-server "$BOOTSTRAP_SERVER" --list
