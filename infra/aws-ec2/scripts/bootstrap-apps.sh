#!/usr/bin/env bash
# ==============================================================================
# Bootstrap Automatizado: Stack Completo en ec2-apps (Issue #26)
# ==============================================================================

set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

RABBITMQ_HOST="${RABBITMQ_PRIVATE_IP}"
KAFKA_SERVERS="${KAFKA_PRIVATE_IP}:9092,${KAFKA_PRIVATE_IP}:9093,${KAFKA_PRIVATE_IP}:9094"

echo "=== [1/6] Actualizando sistema e instalando Docker, Git y OpenSSL ==="
apt-get update -y
apt-get install -y ca-certificates curl gnupg lsb-release openssl git unzip awscli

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

echo "=== [2/6] Preparando espacio de trabajo y clonando repositorios ==="
mkdir -p /opt/rutaexpress
cd /opt/rutaexpress

API_GATEWAY_URL="${API_GATEWAY_URL}"

# Clonar repositorios de microservicios y frontend
git clone https://github.com/clmoralesl/RUTAEXPRESS_VGUARDIA_CMORALES.git || (cd RUTAEXPRESS_VGUARDIA_CMORALES && git pull)
git clone https://github.com/clmoralesl/rutaexpress-frontend.git || (cd rutaexpress-frontend && git pull)
git clone https://github.com/clmoralesl/ms-rutaexpress-bff.git || (cd ms-rutaexpress-bff && git pull)
git clone https://github.com/clmoralesl/ms-rutaexpress-envios.git || (cd ms-rutaexpress-envios && git pull)
git clone https://github.com/clmoralesl/ms-rutaexpress-catalogo.git || (cd ms-rutaexpress-catalogo && git pull)
git clone https://github.com/clmoralesl/ms-rutaexpress-notificaciones.git || (cd ms-rutaexpress-notificaciones && git pull)
git clone https://github.com/clmoralesl/ms-rutaexpress-auditoria.git || (cd ms-rutaexpress-auditoria && git pull)
git clone https://github.com/clmoralesl/ms-rutaexpress-reportes.git || (cd ms-rutaexpress-reportes && git pull)
git clone https://github.com/clmoralesl/ms-rutaexpress-mensajeria.git || (cd ms-rutaexpress-mensajeria && git pull)
git clone https://github.com/clmoralesl/ms-rutaexpress-mensajeria-kafka.git || (cd ms-rutaexpress-mensajeria-kafka && git pull)

# Issue #125: la URL del Gateway se entrega al frontend en tiempo de ejecucion.
# frontend.env esta fuera de Git (*.env), por lo que sobrevive a actualizar.sh.
if [ -z "$API_GATEWAY_URL" ]; then
  echo "ERROR: API_GATEWAY_URL vacia; el frontend no podria llamar al Gateway" >&2
  exit 1
fi
printf 'RUTAEXPRESS_API_URL=%s\n' "$API_GATEWAY_URL" > /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/frontend.env

echo "=== [2.1] Preparando directorio para Oracle Cloud Wallet ==="
mkdir -p /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/infra/oracle/wallet
echo "Directorio de wallet preparado. La inyeccion de certificados se realiza post-arranque."

echo "=== [3/6] Escribiendo variables de entorno unificadas (.env) ==="
TOKEN_IMDS=$(curl -sS -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
IP_PUBLICA=$(curl -sS -H "X-aws-ec2-metadata-token: $TOKEN_IMDS" http://169.254.169.254/latest/meta-data/public-ipv4)
RUTAEXPRESS_SECRETO_INTERNO="$${RUTAEXPRESS_SECRETO_INTERNO:-$(openssl rand -hex 32)}"

cat << EOF > /opt/rutaexpress/.env
RUTAEXPRESS_URL_PUBLICA=https://$IP_PUBLICA
SPRING_PROFILES_ACTIVE=prod
SPRING_RABBITMQ_ADDRESSES=$RABBITMQ_HOST:5672,$RABBITMQ_HOST:5673,$RABBITMQ_HOST:5674
SPRING_RABBITMQ_USERNAME=guest
SPRING_RABBITMQ_PASSWORD=guest
SPRING_KAFKA_BOOTSTRAP_SERVERS=$KAFKA_SERVERS
AZURE_TENANT_ID=${AZURE_AD_TENANT_ID}
AZURE_API_AUDIENCIAS=${API_AUDIENCIAS_JWT}
RUTAEXPRESS_CATALOGO_URL=http://ms-rutaexpress-catalogo:8082
RUTAEXPRESS_AUDITORIA_URL=http://ms-rutaexpress-auditoria:8084
RUTAEXPRESS_REPORTES_URL=http://ms-rutaexpress-reportes:8086
RUTAEXPRESS_ENVIOS_URL=http://ms-rutaexpress-envios:8081
RUTAEXPRESS_NOTIFICACIONES_URL=http://ms-rutaexpress-notificaciones:8083
RUTAEXPRESS_MENSAJERIA_URL=http://ms-rutaexpress-mensajeria:8087
RUTAEXPRESS_MENSAJERIA_KAFKA_URL=http://ms-rutaexpress-mensajeria-kafka:8089
RUTAEXPRESS_MENSAJERIA_ADMINURL=http://$RABBITMQ_HOST:15672,http://$RABBITMQ_HOST:15673,http://$RABBITMQ_HOST:15674
CATALOGO_SERVICE_URL=http://ms-rutaexpress-catalogo:8082

# Oracle Cloud Database Configuration
ORACLE_DB_URL=jdbc:oracle:thin:@rutaexpressdb_high?TNS_ADMIN=/opt/oracle/wallet
ORACLE_WALLET_LOCATION=/opt/oracle/wallet

# Esquema 1: Envios
ORACLE_ENVIOS_USERNAME=USER_ENVIOS
ORACLE_ENVIOS_PASSWORD=${ORACLE_ENVIOS_PASSWORD}

# Esquema 2: Catalogo
ORACLE_CATALOGO_USERNAME=USER_CATALOGO
ORACLE_CATALOGO_PASSWORD=${ORACLE_CATALOGO_PASSWORD}

# Esquema 3: Auditoria
ORACLE_AUDITORIA_USERNAME=USER_AUDITORIA
ORACLE_AUDITORIA_PASSWORD=${ORACLE_AUDITORIA_PASSWORD}

# Esquema 4: Reportes
ORACLE_REPORTES_USERNAME=USER_REPORTES
ORACLE_REPORTES_PASSWORD=${ORACLE_REPORTES_PASSWORD}

# Alias Generico
ORACLE_DB_USERNAME=USER_ENVIOS
ORACLE_DB_PASSWORD=${ORACLE_ENVIOS_PASSWORD}

# Secreto Compartido entre Microservicios Internos (BFF y ms-rutaexpress-envios)
RUTAEXPRESS_SECRETO_INTERNO=$RUTAEXPRESS_SECRETO_INTERNO
EOF
cp /opt/rutaexpress/.env /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/.env

# Enlazar microservicios dentro de RUTAEXPRESS_VGUARDIA_CMORALES para rutas relativas de compose.yml
for repo in rutaexpress-frontend ms-rutaexpress-bff ms-rutaexpress-envios ms-rutaexpress-catalogo ms-rutaexpress-notificaciones ms-rutaexpress-auditoria ms-rutaexpress-reportes ms-rutaexpress-mensajeria ms-rutaexpress-mensajeria-kafka; do
  [ -e "/opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/$repo" ] || ln -s "/opt/rutaexpress/$repo" "/opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/$repo"
done

echo "=== [3b/6] Correo saliente: Mailpit o Gmail (Issue #133) ==="
cat << EOF > /opt/rutaexpress/correo.conf
CORREO_SMTP_USUARIO=${CORREO_SMTP_USUARIO}
CORREO_SMTP_PARAMETRO_SSM=${CORREO_SMTP_PARAMETRO_SSM}
AWS_REGION=${AWS_REGION}
EOF
bash /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/infra/aws-ec2/scripts/configurar_correo.sh \
  || echo "ERROR: configurar_correo.sh fallo; el correo queda en Mailpit" >&2

echo "=== [4/6] Generando certificados SSL para Nginx en la nube ==="
mkdir -p /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/infra/nginx/certs
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
    -keyout /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/infra/nginx/certs/localhost.key \
    -out /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/infra/nginx/certs/localhost.crt \
    -subj "/C=CL/ST=Region Metropolitana/L=Santiago/O=RutaExpress SaaS/OU=Cloud/CN=localhost" \
    -addext "subjectAltName=DNS:localhost,IP:127.0.0.1"

echo "=== [5/6] Construyendo y levantando la suite de microservicios con Docker Compose ==="
cd /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES

# El compose declara rutaexpress-net como externa (#104). En local la crea el compose
# de RabbitMQ; en ec2-apps no hay brokers, asi que se crea aqui.
docker network inspect rutaexpress-net >/dev/null 2>&1 || docker network create rutaexpress-net

# Levantar todos los microservicios, frontend y Nginx HTTPS
docker compose -f infra/apps/compose.yml up -d --build

echo "=== [6/6] Verificando contenedores activos en ec2-apps ==="
sleep 15
docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"

# Generar script de actualizacion en caliente para cambios de GitHub
cat << 'EOF' > /opt/rutaexpress/actualizar.sh
#!/usr/bin/env bash
set -euo pipefail
echo "=== Sincronizando repositorios desde GitHub ==="
cd /opt/rutaexpress
for repo in RUTAEXPRESS_VGUARDIA_CMORALES rutaexpress-frontend ms-rutaexpress-bff ms-rutaexpress-envios ms-rutaexpress-catalogo ms-rutaexpress-notificaciones ms-rutaexpress-auditoria ms-rutaexpress-reportes ms-rutaexpress-mensajeria ms-rutaexpress-mensajeria-kafka; do
  if [ -d "$repo" ]; then
    echo "Actualizando $repo (origin/main)..."
    git -C "$repo" fetch origin main
    git -C "$repo" reset --hard origin/main
  fi
done
cd /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES
echo "Reconstruyendo y desplegando contenedores actualizados..."
docker compose -f infra/apps/compose.yml up -d --build
echo "=== Actualizacion completada exitosamente ==="
docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
EOF
chmod +x /opt/rutaexpress/actualizar.sh

echo "=== Bootstrap ec2-apps completado exitosamente ==="
