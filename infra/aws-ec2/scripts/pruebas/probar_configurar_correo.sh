#!/usr/bin/env bash
# Prueba local de configurar_correo.sh con un aws simulado (Issue #133).
# Uso desde la raiz: bash infra/aws-ec2/scripts/pruebas/probar_configurar_correo.sh
set -euo pipefail
DIR=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/base/RUTAEXPRESS_VGUARDIA_CMORALES"
cat > "$TMP/bin/aws" << 'EOF'
#!/usr/bin/env bash
[ "${AWS_SIMULADO_FALLA:-0}" = "1" ] && exit 255
printf '%s\n' "$AWS_SIMULADO_VALOR"
EOF
chmod +x "$TMP/bin/aws"

CLAVE=abcdefghijklmnop
ENV_BASE="$TMP/base/.env"
ENV_REPO="$TMP/base/RUTAEXPRESS_VGUARDIA_CMORALES/.env"
fallos=0
VALOR=""
FALLA=0

preparar() {
  printf 'ORACLE_DB_USERNAME=USER_ENVIOS\n' > "$ENV_BASE"
  cp "$ENV_BASE" "$ENV_REPO"
  printf 'CORREO_SMTP_USUARIO=cuenta.proyecto@gmail.com\nCORREO_SMTP_PARAMETRO_SSM=%s\nAWS_REGION=us-east-1\n' "$1" \
    > "$TMP/base/correo.conf"
}
ejecutar() {
  env PATH="$TMP/bin:$PATH" RUTAEXPRESS_BASE="$TMP/base" AWS_SIMULADO_VALOR="$VALOR" AWS_SIMULADO_FALLA="$FALLA" \
    bash "$DIR/configurar_correo.sh" > "$TMP/salida.txt" 2>&1
}
afirmar() {
  if eval "$2"; then echo "OK    $1"; else echo "FALLA $1"; fallos=$((fallos + 1)); fi
}

# 1. Sin parametro: Mailpit
preparar ""; VALOR=$CLAVE; FALLA=0; ejecutar
afirmar "sin parametro no agrega SPRING_MAIL" '! grep -q SPRING_MAIL "$ENV_BASE"'

# 2. Parametro valido mostrado con espacios
preparar /rutaexpress/correo/smtp-password; VALOR="abcd efgh ijkl mnop"; ejecutar
afirmar "clave sin espacios en .env base" 'grep -qx "SPRING_MAIL_PASSWORD=$CLAVE" "$ENV_BASE"'
afirmar "modo Gmail en .env del repositorio" 'grep -qx "SPRING_MAIL_HOST=smtp.gmail.com" "$ENV_REPO"'
afirmar "remitente igual a la cuenta" 'grep -qx "RUTAEXPRESS_CORREO_REMITENTE=cuenta.proyecto@gmail.com" "$ENV_BASE"'
afirmar "conserva el contenido previo" 'grep -qx "ORACLE_DB_USERNAME=USER_ENVIOS" "$ENV_BASE"'
afirmar "salida sin la clave" '! grep -q "$CLAVE" "$TMP/salida.txt" && ! grep -q "abcd efgh" "$TMP/salida.txt"'

# 3. Idempotencia
ejecutar
afirmar "un solo bloque tras dos ejecuciones" '[ "$(grep -c "^SPRING_MAIL_HOST=" "$ENV_BASE")" = 1 ]'

# 4. SSM falla: retira el bloque previo y queda Mailpit
FALLA=1; ejecutar
afirmar "falla de SSM deja Mailpit" '! grep -q SPRING_MAIL "$ENV_BASE" && ! grep -q SPRING_MAIL "$ENV_REPO"'
afirmar "falla de SSM informa ERROR" 'grep -q "^ERROR" "$TMP/salida.txt"'

# 5. Formato invalido
FALLA=0; VALOR='Xq9$normal-1'; ejecutar
afirmar "formato invalido deja Mailpit" '! grep -q SPRING_MAIL "$ENV_BASE"'
afirmar "formato invalido no muestra el valor" '! grep -q "Xq9" "$TMP/salida.txt"'

if [ "$fallos" -eq 0 ]; then echo "VERDE"; else echo "ROJO: $fallos fallas"; exit 1; fi
