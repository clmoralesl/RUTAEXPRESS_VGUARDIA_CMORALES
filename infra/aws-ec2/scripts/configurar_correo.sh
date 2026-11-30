#!/usr/bin/env bash
# Issue #133: activa el modo Gmail en los .env de ec2-apps con la contrasena de aplicacion
# guardada en SSM Parameter Store (SecureString). Sin parametro, o si la lectura falla,
# el correo queda en Mailpit. Nunca imprime la contrasena.
# Tras cambiar el parametro: sudo bash <repo>/infra/aws-ec2/scripts/configurar_correo.sh
# y recrear ms-rutaexpress-notificaciones.
set -euo pipefail

BASE="${RUTAEXPRESS_BASE:-/opt/rutaexpress}"
ENVS=("$BASE/.env" "$BASE/RUTAEXPRESS_VGUARDIA_CMORALES/.env")
INICIO='# >>> correo-issue-133'
FIN='# <<< correo-issue-133'

# shellcheck source=/dev/null
. "$BASE/correo.conf"

for archivo in "${ENVS[@]}"; do
  sed -i "/^$INICIO\$/,/^$FIN\$/d" "$archivo"
  chmod 600 "$archivo"
done

if [ -z "${CORREO_SMTP_PARAMETRO_SSM:-}" ]; then
  echo "Correo: modo Mailpit (sin parametro SSM)"
  exit 0
fi

if ! valor=$(aws ssm get-parameter --region "$AWS_REGION" --name "$CORREO_SMTP_PARAMETRO_SSM" \
    --with-decryption --query Parameter.Value --output text 2>/dev/null); then
  echo "ERROR: no se pudo leer el parametro SSM $CORREO_SMTP_PARAMETRO_SSM; el correo queda en Mailpit" >&2
  exit 0
fi
valor="${valor// /}"
if [[ ! "$valor" =~ ^[a-z]{16}$ ]]; then
  echo "ERROR: el parametro SSM no tiene el formato de una contrasena de aplicacion de Google (16 letras); el correo queda en Mailpit" >&2
  exit 0
fi

for archivo in "${ENVS[@]}"; do
  {
    printf '%s\n' "$INICIO"
    printf 'SPRING_MAIL_HOST=smtp.gmail.com\nSPRING_MAIL_PORT=587\n'
    printf 'SPRING_MAIL_USERNAME=%s\n' "$CORREO_SMTP_USUARIO"
    printf 'SPRING_MAIL_PASSWORD=%s\n' "$valor"
    printf 'RUTAEXPRESS_CORREO_SMTP_AUTH=true\nRUTAEXPRESS_CORREO_SMTP_STARTTLS=true\n'
    printf 'RUTAEXPRESS_CORREO_REMITENTE=%s\n' "$CORREO_SMTP_USUARIO"
    printf '%s\n' "$FIN"
  } >> "$archivo"
done
echo "Correo: modo Gmail configurado en ${#ENVS[@]} archivos .env (la contrasena no se muestra)"
