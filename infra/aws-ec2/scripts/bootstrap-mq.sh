#!/usr/bin/env bash
# ==============================================================================
# Bootstrap Automatizado: Servidor RabbitMQ en ec2-mq (Issue #26 e Issue #100)
# ==============================================================================

set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

echo "=== [1/4] Actualizando sistema e instalando Docker y herramientas ==="
apt-get update -y
apt-get install -y ca-certificates curl gnupg lsb-release openssl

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

echo "=== [2/4] Creando directorio y archivos de configuracion RabbitMQ ==="
mkdir -p /opt/rutaexpress/mq
cd /opt/rutaexpress/mq

# Generacion de configuracion rabbitmq.conf
cat << 'EOF' > rabbitmq.conf
default_user = guest
default_pass = guest
default_vhost = /
loopback_users.guest = false
loopback_users = none

cluster_formation.peer_discovery_backend = classic_config
cluster_formation.classic_config.nodes.1 = rabbit@rabbitmq1
cluster_formation.classic_config.nodes.2 = rabbit@rabbitmq2
cluster_formation.classic_config.nodes.3 = rabbit@rabbitmq3
cluster_partition_handling = pause_minority

quorum_queue.continuous_membership_reconciliation.enabled = true
quorum_queue.continuous_membership_reconciliation.target_group_size = 3

definitions.import_backend = local_filesystem
definitions.local.path = /etc/rabbitmq/definitions.json
definitions.skip_if_unchanged = true

vm_memory_high_watermark.absolute = 512MiB
disk_free_limit.relative = 1.0
EOF

# Topologia identica a infra/mq/definitions.json (issue #99)
cat << 'EOF' > definitions.json
{
  "rabbit_version": "3.13.7",
  "rabbitmq_version": "3.13.7",
  "vhosts": [
    {
      "name": "/"
    }
  ],
  "users": [
    {
      "name": "guest",
      "password_hash": "D80vQEL4j5cHfxJ8Ip7qZOa3nG39VkOIJYed90/jw9Kf2DUB",
      "hashing_algorithm": "rabbit_password_hashing_sha256",
      "tags": [
        "administrator"
      ],
      "limits": {}
    },
    {
      "name": "rutaexpress",
      "password_hash": "1qBGMECQtF/TsyJmb9ndOLyt6171fQSTrQTDM500qlRD/T/F",
      "hashing_algorithm": "rabbit_password_hashing_sha256",
      "tags": [
        "administrator"
      ],
      "limits": {}
    }
  ],
  "permissions": [
    {
      "user": "guest",
      "vhost": "/",
      "configure": ".*",
      "write": ".*",
      "read": ".*"
    },
    {
      "user": "rutaexpress",
      "vhost": "/",
      "configure": ".*",
      "write": ".*",
      "read": ".*"
    }
  ],
  "exchanges": [
    {
      "name": "cmd.direct",
      "vhost": "/",
      "type": "direct",
      "durable": true,
      "auto_delete": false,
      "internal": false,
      "arguments": {}
    },
    {
      "name": "cmd.topic",
      "vhost": "/",
      "type": "topic",
      "durable": true,
      "auto_delete": false,
      "internal": false,
      "arguments": {}
    },
    {
      "name": "cmd.dead.dlx",
      "vhost": "/",
      "type": "direct",
      "durable": true,
      "auto_delete": false,
      "internal": false,
      "arguments": {}
    }
  ],
  "queues": [
    {
      "name": "q.cmd.email",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-dead-letter-exchange": "cmd.dead.dlx",
        "x-dead-letter-routing-key": "email.dead",
        "x-max-length": 10000,
        "x-message-ttl": 86400000,
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.cmd.email.dlq",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-max-length": 50000,
        "x-message-ttl": 604800000,
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.cmd.email.retry",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-dead-letter-exchange": "cmd.direct",
        "x-dead-letter-routing-key": "email.send",
        "x-dead-letter-strategy": "at-least-once",
        "x-message-ttl": 10000,
        "x-overflow": "reject-publish",
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.cmd.warehouse",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-dead-letter-exchange": "cmd.dead.dlx",
        "x-dead-letter-routing-key": "warehouse.dead",
        "x-max-length": 10000,
        "x-message-ttl": 86400000,
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.cmd.warehouse.dlq",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-max-length": 50000,
        "x-message-ttl": 604800000,
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.cmd.warehouse.retry",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-dead-letter-exchange": "cmd.direct",
        "x-dead-letter-routing-key": "warehouse.ticket",
        "x-dead-letter-strategy": "at-least-once",
        "x-message-ttl": 10000,
        "x-overflow": "reject-publish",
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.cmd.label",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-dead-letter-exchange": "cmd.dead.dlx",
        "x-dead-letter-routing-key": "label.dead",
        "x-max-length": 10000,
        "x-message-ttl": 86400000,
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.cmd.label.dlq",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-max-length": 50000,
        "x-message-ttl": 604800000,
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.cmd.label.retry",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-dead-letter-exchange": "cmd.direct",
        "x-dead-letter-routing-key": "label.gen",
        "x-dead-letter-strategy": "at-least-once",
        "x-message-ttl": 10000,
        "x-overflow": "reject-publish",
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.evt.ticket.generado",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-dead-letter-exchange": "cmd.dead.dlx",
        "x-dead-letter-routing-key": "ticket.generado.dead",
        "x-max-length": 10000,
        "x-message-ttl": 86400000,
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.evt.ticket.generado.dlq",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-max-length": 50000,
        "x-message-ttl": 604800000,
        "x-queue-type": "quorum"
      }
    },
    {
      "name": "q.cmd.dead.registro",
      "vhost": "/",
      "type": "quorum",
      "durable": true,
      "auto_delete": false,
      "arguments": {
        "x-max-length": 50000,
        "x-message-ttl": 604800000,
        "x-queue-type": "quorum"
      }
    }
  ],
  "bindings": [
    {
      "source": "cmd.direct",
      "vhost": "/",
      "destination": "q.cmd.email",
      "destination_type": "queue",
      "routing_key": "email.send",
      "arguments": {}
    },
    {
      "source": "cmd.topic",
      "vhost": "/",
      "destination": "q.cmd.email",
      "destination_type": "queue",
      "routing_key": "email.*",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.email.dlq",
      "destination_type": "queue",
      "routing_key": "email.dead",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.email.dlq",
      "destination_type": "queue",
      "routing_key": "email.send",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.email.dlq",
      "destination_type": "queue",
      "routing_key": "q.cmd.email.dlq",
      "arguments": {}
    },
    {
      "source": "cmd.direct",
      "vhost": "/",
      "destination": "q.cmd.warehouse",
      "destination_type": "queue",
      "routing_key": "warehouse.ticket",
      "arguments": {}
    },
    {
      "source": "cmd.topic",
      "vhost": "/",
      "destination": "q.cmd.warehouse",
      "destination_type": "queue",
      "routing_key": "warehouse.#",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.warehouse.dlq",
      "destination_type": "queue",
      "routing_key": "warehouse.dead",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.warehouse.dlq",
      "destination_type": "queue",
      "routing_key": "warehouse.ticket",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.warehouse.dlq",
      "destination_type": "queue",
      "routing_key": "q.cmd.warehouse.dlq",
      "arguments": {}
    },
    {
      "source": "cmd.direct",
      "vhost": "/",
      "destination": "q.cmd.label",
      "destination_type": "queue",
      "routing_key": "label.gen",
      "arguments": {}
    },
    {
      "source": "cmd.topic",
      "vhost": "/",
      "destination": "q.cmd.label",
      "destination_type": "queue",
      "routing_key": "label.*",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.label.dlq",
      "destination_type": "queue",
      "routing_key": "label.dead",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.label.dlq",
      "destination_type": "queue",
      "routing_key": "label.gen",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.label.dlq",
      "destination_type": "queue",
      "routing_key": "q.cmd.label.dlq",
      "arguments": {}
    },
    {
      "source": "cmd.direct",
      "vhost": "/",
      "destination": "q.evt.ticket.generado",
      "destination_type": "queue",
      "routing_key": "ticket.generado",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.evt.ticket.generado.dlq",
      "destination_type": "queue",
      "routing_key": "ticket.generado.dead",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.dead.registro",
      "destination_type": "queue",
      "routing_key": "email.dead",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.dead.registro",
      "destination_type": "queue",
      "routing_key": "warehouse.dead",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.dead.registro",
      "destination_type": "queue",
      "routing_key": "label.dead",
      "arguments": {}
    },
    {
      "source": "cmd.dead.dlx",
      "vhost": "/",
      "destination": "q.cmd.dead.registro",
      "destination_type": "queue",
      "routing_key": "ticket.generado.dead",
      "arguments": {}
    }
  ]
}
EOF

# Compose file para RabbitMQ
cat << 'EOF' > compose.yml
services:
  rabbitmq1:
    image: rabbitmq:3.13.7-management-alpine
    container_name: rutaexpress-rabbitmq1
    hostname: rabbitmq1
    restart: unless-stopped
    mem_limit: 768m
    ports:
      - "5672:5672"
      - "15672:15672"
    env_file: .env
    volumes:
      - rabbitmq1_data:/var/lib/rabbitmq
      - ./rabbitmq.conf:/etc/rabbitmq/rabbitmq.conf:ro
      - ./definitions.json:/etc/rabbitmq/definitions.json:ro
    healthcheck:
      test: ["CMD", "rabbitmq-diagnostics", "-q", "ping"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 30s
    networks:
      - rutaexpress-net

  rabbitmq2:
    image: rabbitmq:3.13.7-management-alpine
    container_name: rutaexpress-rabbitmq2
    hostname: rabbitmq2
    restart: unless-stopped
    mem_limit: 768m
    depends_on:
      rabbitmq1:
        condition: service_healthy
    ports:
      - "5673:5672"
      - "15673:15672"
    env_file: .env
    volumes:
      - rabbitmq2_data:/var/lib/rabbitmq
      - ./rabbitmq.conf:/etc/rabbitmq/rabbitmq.conf:ro
      - ./definitions.json:/etc/rabbitmq/definitions.json:ro
    healthcheck:
      test: ["CMD", "rabbitmq-diagnostics", "-q", "ping"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 30s
    networks:
      - rutaexpress-net

  rabbitmq3:
    image: rabbitmq:3.13.7-management-alpine
    container_name: rutaexpress-rabbitmq3
    hostname: rabbitmq3
    restart: unless-stopped
    mem_limit: 768m
    depends_on:
      rabbitmq1:
        condition: service_healthy
    ports:
      - "5674:5672"
      - "15674:15672"
    env_file: .env
    volumes:
      - rabbitmq3_data:/var/lib/rabbitmq
      - ./rabbitmq.conf:/etc/rabbitmq/rabbitmq.conf:ro
      - ./definitions.json:/etc/rabbitmq/definitions.json:ro
    healthcheck:
      test: ["CMD", "rabbitmq-diagnostics", "-q", "ping"]
      interval: 10s
      timeout: 5s
      retries: 10
      start_period: 30s
    networks:
      - rutaexpress-net

volumes:
  rabbitmq1_data:
    driver: local
  rabbitmq2_data:
    driver: local
  rabbitmq3_data:
    driver: local

networks:
  rutaexpress-net:
    driver: bridge
EOF

echo "=== [3/4] Generando cookie de Erlang y levantando cluster RabbitMQ ==="
umask 077
printf 'RABBITMQ_ERLANG_COOKIE=%s\n' "$(openssl rand -hex 32)" > /opt/rutaexpress/mq/.env

docker compose up -d

echo "=== [4/4] Verificando salud del cluster y asegurando credenciales ==="
FORMADO=0
for i in $(seq 1 90); do
  RUNNING=$(docker exec rutaexpress-rabbitmq1 rabbitmqctl cluster_status --formatter json 2>/dev/null | grep -o '"running_nodes":\[[^]]*\]' || true)
  if echo "$RUNNING" | grep -q "rabbit@rabbitmq1" && echo "$RUNNING" | grep -q "rabbit@rabbitmq2" && echo "$RUNNING" | grep -q "rabbit@rabbitmq3"; then
    echo "Cluster de tres nodos sincronizado exitosamente tras $i intentos."
    FORMADO=1
    break
  fi
  sleep 2
done

if [ "$FORMADO" -ne 1 ]; then
  echo "ERROR: el cluster RabbitMQ no alcanzo 3 nodos en ejecucion en 180 s" >&2
  docker exec rutaexpress-rabbitmq1 rabbitmqctl cluster_status || true
  exit 1
fi
docker exec rutaexpress-rabbitmq1 rabbitmqctl change_password guest guest || true
docker ps
curl -s -u guest:guest http://localhost:15672/api/overview | grep -o '"rabbitmq_version":"[^"]*"' || true
echo "=== Bootstrap RabbitMQ completado exitosamente ==="
