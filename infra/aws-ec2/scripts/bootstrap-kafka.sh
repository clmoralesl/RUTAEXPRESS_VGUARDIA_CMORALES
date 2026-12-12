#!/usr/bin/env bash
# ==============================================================================
# Bootstrap Automatizado: Cluster Kafka (3 ZK + 3 Brokers) en ec2-kafka (Issue #104)
# ==============================================================================

set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
AWS_REGION="${AWS_REGION}"

echo "=== [1/5] Actualizando sistema e instalando Docker (region $AWS_REGION) ==="
apt-get update -y
apt-get install -y ca-certificates curl gnupg lsb-release

install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg

echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
  $(lsb_release -cs) stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null

apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
systemctl enable docker
systemctl start docker
usermod -aG docker ubuntu || true

echo "=== [2/5] Obteniendo IP privada local desde AWS Instance Metadata (IMDSv2) ==="
IMDS_TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600" || true)
if [ -n "$IMDS_TOKEN" ]; then
    PRIVATE_IP=$(curl -s -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" http://169.254.169.254/latest/meta-data/local-ipv4)
else
    PRIVATE_IP=$(hostname -I | awk '{print $1}')
fi

echo "IP Privada de Kafka: $PRIVATE_IP"

echo "=== [3/5] Creando directorio y compose.yml de Kafka (3 Zookeeper + 3 brokers) ==="
mkdir -p /opt/rutaexpress/kafka
cd /opt/rutaexpress/kafka

cat << EOF > compose.yml
x-zookeeper-comun: &zookeeper-comun
  image: confluentinc/cp-zookeeper:7.6.1
  restart: unless-stopped

x-kafka-comun: &kafka-comun
  image: confluentinc/cp-kafka:7.6.1
  restart: unless-stopped

services:
  rutaexpress-zookeeper1:
    <<: *zookeeper-comun
    container_name: rutaexpress-zookeeper1
    hostname: rutaexpress-zookeeper1
    ports:
      - "2181:2181"
    environment:
      ZOOKEEPER_SERVER_ID: 1
      ZOOKEEPER_CLIENT_PORT: 2181
      ZOOKEEPER_TICK_TIME: 2000
      ZOOKEEPER_INIT_LIMIT: 5
      ZOOKEEPER_SYNC_LIMIT: 2
      ZOOKEEPER_SERVERS: rutaexpress-zookeeper1:2888:3888;rutaexpress-zookeeper2:2888:3888;rutaexpress-zookeeper3:2888:3888
      KAFKA_HEAP_OPTS: -Xms256m -Xmx256m
    volumes:
      - zookeeper1_data:/var/lib/zookeeper/data
      - zookeeper1_log:/var/lib/zookeeper/log

  rutaexpress-zookeeper2:
    <<: *zookeeper-comun
    container_name: rutaexpress-zookeeper2
    hostname: rutaexpress-zookeeper2
    ports:
      - "2182:2181"
    environment:
      ZOOKEEPER_SERVER_ID: 2
      ZOOKEEPER_CLIENT_PORT: 2181
      ZOOKEEPER_TICK_TIME: 2000
      ZOOKEEPER_INIT_LIMIT: 5
      ZOOKEEPER_SYNC_LIMIT: 2
      ZOOKEEPER_SERVERS: rutaexpress-zookeeper1:2888:3888;rutaexpress-zookeeper2:2888:3888;rutaexpress-zookeeper3:2888:3888
      KAFKA_HEAP_OPTS: -Xms256m -Xmx256m
    volumes:
      - zookeeper2_data:/var/lib/zookeeper/data
      - zookeeper2_log:/var/lib/zookeeper/log

  rutaexpress-zookeeper3:
    <<: *zookeeper-comun
    container_name: rutaexpress-zookeeper3
    hostname: rutaexpress-zookeeper3
    ports:
      - "2183:2181"
    environment:
      ZOOKEEPER_SERVER_ID: 3
      ZOOKEEPER_CLIENT_PORT: 2181
      ZOOKEEPER_TICK_TIME: 2000
      ZOOKEEPER_INIT_LIMIT: 5
      ZOOKEEPER_SYNC_LIMIT: 2
      ZOOKEEPER_SERVERS: rutaexpress-zookeeper1:2888:3888;rutaexpress-zookeeper2:2888:3888;rutaexpress-zookeeper3:2888:3888
      KAFKA_HEAP_OPTS: -Xms256m -Xmx256m
    volumes:
      - zookeeper3_data:/var/lib/zookeeper/data
      - zookeeper3_log:/var/lib/zookeeper/log

  rutaexpress-kafka1:
    <<: *kafka-comun
    container_name: rutaexpress-kafka1
    hostname: rutaexpress-kafka1
    depends_on:
      - rutaexpress-zookeeper1
      - rutaexpress-zookeeper2
      - rutaexpress-zookeeper3
    ports:
      - "9092:9092"
    environment:
      KAFKA_BROKER_ID: 1
      KAFKA_ZOOKEEPER_CONNECT: rutaexpress-zookeeper1:2181,rutaexpress-zookeeper2:2181,rutaexpress-zookeeper3:2181
      KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: PLAINTEXT:PLAINTEXT,PLAINTEXT_INTERNAL:PLAINTEXT
      KAFKA_LISTENERS: PLAINTEXT://0.0.0.0:9092,PLAINTEXT_INTERNAL://0.0.0.0:29092
      KAFKA_ADVERTISED_LISTENERS: PLAINTEXT://$PRIVATE_IP:9092,PLAINTEXT_INTERNAL://rutaexpress-kafka1:29092
      KAFKA_INTER_BROKER_LISTENER_NAME: PLAINTEXT_INTERNAL
      KAFKA_DEFAULT_REPLICATION_FACTOR: 3
      KAFKA_MIN_INSYNC_REPLICAS: 2
      KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR: 3
      KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR: 3
      KAFKA_TRANSACTION_STATE_LOG_MIN_ISR: 2
      KAFKA_UNCLEAN_LEADER_ELECTION_ENABLE: "false"
      KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS: 0
      KAFKA_AUTO_CREATE_TOPICS_ENABLE: "false"
      KAFKA_LOG_RETENTION_HOURS: 168
      KAFKA_HEAP_OPTS: -Xms512m -Xmx512m
    volumes:
      - kafka1_data:/var/lib/kafka/data

  rutaexpress-kafka2:
    <<: *kafka-comun
    container_name: rutaexpress-kafka2
    hostname: rutaexpress-kafka2
    depends_on:
      - rutaexpress-zookeeper1
      - rutaexpress-zookeeper2
      - rutaexpress-zookeeper3
    ports:
      - "9093:9093"
    environment:
      KAFKA_BROKER_ID: 2
      KAFKA_ZOOKEEPER_CONNECT: rutaexpress-zookeeper1:2181,rutaexpress-zookeeper2:2181,rutaexpress-zookeeper3:2181
      KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: PLAINTEXT:PLAINTEXT,PLAINTEXT_INTERNAL:PLAINTEXT
      KAFKA_LISTENERS: PLAINTEXT://0.0.0.0:9093,PLAINTEXT_INTERNAL://0.0.0.0:29092
      KAFKA_ADVERTISED_LISTENERS: PLAINTEXT://$PRIVATE_IP:9093,PLAINTEXT_INTERNAL://rutaexpress-kafka2:29092
      KAFKA_INTER_BROKER_LISTENER_NAME: PLAINTEXT_INTERNAL
      KAFKA_DEFAULT_REPLICATION_FACTOR: 3
      KAFKA_MIN_INSYNC_REPLICAS: 2
      KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR: 3
      KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR: 3
      KAFKA_TRANSACTION_STATE_LOG_MIN_ISR: 2
      KAFKA_UNCLEAN_LEADER_ELECTION_ENABLE: "false"
      KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS: 0
      KAFKA_AUTO_CREATE_TOPICS_ENABLE: "false"
      KAFKA_LOG_RETENTION_HOURS: 168
      KAFKA_HEAP_OPTS: -Xms512m -Xmx512m
    volumes:
      - kafka2_data:/var/lib/kafka/data

  rutaexpress-kafka3:
    <<: *kafka-comun
    container_name: rutaexpress-kafka3
    hostname: rutaexpress-kafka3
    depends_on:
      - rutaexpress-zookeeper1
      - rutaexpress-zookeeper2
      - rutaexpress-zookeeper3
    ports:
      - "9094:9094"
    environment:
      KAFKA_BROKER_ID: 3
      KAFKA_ZOOKEEPER_CONNECT: rutaexpress-zookeeper1:2181,rutaexpress-zookeeper2:2181,rutaexpress-zookeeper3:2181
      KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: PLAINTEXT:PLAINTEXT,PLAINTEXT_INTERNAL:PLAINTEXT
      KAFKA_LISTENERS: PLAINTEXT://0.0.0.0:9094,PLAINTEXT_INTERNAL://0.0.0.0:29092
      KAFKA_ADVERTISED_LISTENERS: PLAINTEXT://$PRIVATE_IP:9094,PLAINTEXT_INTERNAL://rutaexpress-kafka3:29092
      KAFKA_INTER_BROKER_LISTENER_NAME: PLAINTEXT_INTERNAL
      KAFKA_DEFAULT_REPLICATION_FACTOR: 3
      KAFKA_MIN_INSYNC_REPLICAS: 2
      KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR: 3
      KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR: 3
      KAFKA_TRANSACTION_STATE_LOG_MIN_ISR: 2
      KAFKA_UNCLEAN_LEADER_ELECTION_ENABLE: "false"
      KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS: 0
      KAFKA_AUTO_CREATE_TOPICS_ENABLE: "false"
      KAFKA_LOG_RETENTION_HOURS: 168
      KAFKA_HEAP_OPTS: -Xms512m -Xmx512m
    volumes:
      - kafka3_data:/var/lib/kafka/data

  rutaexpress-kafka-ui:
    image: provectuslabs/kafka-ui:v0.7.2
    container_name: rutaexpress-kafka-ui
    hostname: rutaexpress-kafka-ui
    restart: unless-stopped
    depends_on:
      - rutaexpress-kafka1
      - rutaexpress-kafka2
      - rutaexpress-kafka3
    ports:
      - "8085:8080"
    environment:
      KAFKA_CLUSTERS_0_NAME: rutaexpress-aws-cluster
      KAFKA_CLUSTERS_0_BOOTSTRAPSERVERS: rutaexpress-kafka1:29092,rutaexpress-kafka2:29092,rutaexpress-kafka3:29092
      KAFKA_CLUSTERS_0_ZOOKEEPER: rutaexpress-zookeeper1:2181,rutaexpress-zookeeper2:2181,rutaexpress-zookeeper3:2181

volumes:
  zookeeper1_data:
  zookeeper1_log:
  zookeeper2_data:
  zookeeper2_log:
  zookeeper3_data:
  zookeeper3_log:
  kafka1_data:
  kafka2_data:
  kafka3_data:
EOF

echo "=== [4/5] Levantando servicios Kafka, Zookeeper y Kafka UI ==="
docker compose up -d

echo "=== [5/5] Esperando los 3 brokers e inicializando topicos con RF 3 y min.insync.replicas=2 ==="
BOOTSTRAP_INTERNO="rutaexpress-kafka1:29092,rutaexpress-kafka2:29092,rutaexpress-kafka3:29092"
BROKERS=0
for INTENTO in $(seq 1 60); do
    BROKERS=$(docker exec rutaexpress-kafka1 kafka-broker-api-versions --bootstrap-server "$BOOTSTRAP_INTERNO" 2>/dev/null | grep -c '(id:' || true)
    if [ "$BROKERS" -ge 3 ]; then
        echo "Cluster listo con $BROKERS brokers registrados."
        break
    fi
    echo "Esperando 3 brokers ($BROKERS/3)... intento $INTENTO/60"
    sleep 3
done

if [ "$BROKERS" -lt 3 ]; then
    echo "ERROR: No se alcanzaron los 3 brokers de Kafka tras 60 intentos ($BROKERS/3)." >&2
    exit 1
fi

docker exec rutaexpress-kafka1 kafka-topics --bootstrap-server "$BOOTSTRAP_INTERNO" \
    --create --if-not-exists --topic shipments.events --partitions 3 --replication-factor 3 \
    --config min.insync.replicas=2 --config retention.ms=604800000

docker exec rutaexpress-kafka1 kafka-topics --bootstrap-server "$BOOTSTRAP_INTERNO" \
    --create --if-not-exists --topic audit.timeline --partitions 3 --replication-factor 3 \
    --config min.insync.replicas=2 --config cleanup.policy=compact,delete --config retention.ms=2592000000

docker exec rutaexpress-kafka1 kafka-topics --bootstrap-server "$BOOTSTRAP_INTERNO" \
    --create --if-not-exists --topic shipments.events.DLT --partitions 3 --replication-factor 3 \
    --config min.insync.replicas=2 --config retention.ms=1209600000

docker exec rutaexpress-kafka1 kafka-topics --bootstrap-server "$BOOTSTRAP_INTERNO" \
    --create --if-not-exists --topic audit.timeline.DLT --partitions 3 --replication-factor 3 \
    --config min.insync.replicas=2 --config retention.ms=1209600000

docker exec rutaexpress-kafka1 kafka-topics --bootstrap-server "$BOOTSTRAP_INTERNO" \
    --list || true

echo "=== Bootstrap Kafka completado exitosamente ==="
