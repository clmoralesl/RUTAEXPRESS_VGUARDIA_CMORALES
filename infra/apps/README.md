# Despliegue de Aplicaciones RutaExpress

Este directorio contiene la configuracion centralizada de Docker Compose (`compose.yml`) para el despliegue local y en instancias EC2 de la suite de microservicios y servicios de soporte.

## 1. Servidor SMTP de Laboratorio (Mailpit)

Para las pruebas de notificaciones por correo electronico (Issue #92), se incorpora Mailpit como servidor SMTP simulado en contenedor:
- **Imagen:** `axllent/mailpit:v1.21` (version fija).
- **Puerto SMTP (1025):** Escucha en `127.0.0.1:1025` para recepcion de correos desde microservicios locales o contenedores dentro de la red Docker (`rutaexpress-network`).
- **Puerto Web y API (8025):** Escucha en `127.0.0.1:8025`. Proporciona interfaz grafica y API REST para inspeccionar buzones sin realizar envios reales a Internet.
- **Acceso seguro en EC2:** En instancias cloud, el puerto 8025 esta enlazado exclusivamente a la interfaz local (`127.0.0.1`). Para acceder a la interfaz web se debe utilizar un tunel SSH seguro:
  ```bash
  ssh -i <clave.pem> -L 8025:localhost:8025 ubuntu@<ip-ec2-apps>
  ```
  Luego abrir `http://localhost:8025` en el navegador del equipo local.

## 2. Idempotencia y Limitaciones del Sistema de Notificaciones (D10)

El microservicio `ms-rutaexpress-notificaciones` implementa deduplicacion e idempotencia en memoria utilizando una cache Caffeine indexada por `eventoId|direccion`:
- **Capacidad y expiracion:** Por defecto, 10.000 entradas y expiracion a las 24 horas (`expireAfterWrite`).
- **Persistencia:** La cache reside exclusivamente en la memoria del proceso Java. Al reiniciar el contenedor, el registro de envios se reinicializa.
- **Escalabilidad horizontal:** Cada replica del servicio mantiene su propia cache independiente en memoria local.
- **Garantia de entrega:** Modelo de entrega al menos una vez (at-least-once). Si ocurre una falla o caida del proceso entre la entrega efectiva al servidor SMTP (`mailSender.send()`) y el registro en la cache, el mensaje reintentado por RabbitMQ podria generar un envio repetido.

## 3. Modos de correo saliente: Mailpit y Gmail (Issue #133)

El microservicio `ms-rutaexpress-notificaciones` soporta dos modalidades de envio SMTP: Mailpit (servidor simulado local por defecto) y Gmail SMTP (entrega real a buzones externos).

### 3.1 Variables de configuracion por modo

| Variable | Modo Mailpit (por defecto) | Modo Gmail SMTP |
| :--- | :--- | :--- |
| `SPRING_MAIL_HOST` | No definida (usa respaldo `rutaexpress-mailpit`) | `smtp.gmail.com` |
| `SPRING_MAIL_PORT` | No definida (usa respaldo `1025`) | `587` |
| `SPRING_MAIL_USERNAME` | No definida / vacia | Cuenta de Gmail (ej. `cuenta-proyecto@gmail.com`) |
| `SPRING_MAIL_PASSWORD` | No definida / vacia | Contrasena de aplicacion de 16 caracteres sin espacios |
| `RUTAEXPRESS_CORREO_SMTP_AUTH` | No definida / `false` | `true` |
| `RUTAEXPRESS_CORREO_SMTP_STARTTLS` | No definida / `false` | `true` |
| `RUTAEXPRESS_CORREO_REMITENTE` | Opcional (ej. `no-responder@rutaexpress.cl`) | Misma direccion que `SPRING_MAIL_USERNAME` |

### 3.2 Interpolacion de Compose frente a variables de entorno (env_file)

Docker Compose evalua expresiones `${VAR:-defecto}` en el momento de procesar `compose.yml` usando el entorno del shell y el archivo `.env` del directorio donde se ejecuta el comando (en este caso `infra/apps/.env`). Las variables del archivo `.env` raiz cargadas con `env_file: ../../.env` se transmiten directamente al interior del contenedor en tiempo de ejecucion pero no participan en la interpolacion del archivo Compose.

Por esta razon, `compose.yml` no utiliza `${VAR:-defecto}` para el host o puerto SMTP, sino que declara variables de respaldo (`RUTAEXPRESS_CORREO_SMTP_HOST_DEFECTO` y `RUTAEXPRESS_CORREO_SMTP_PUERTO_DEFECTO`), las cuales `application.properties` en Spring Boot consulta si las variables principales `SPRING_MAIL_HOST` y `SPRING_MAIL_PORT` no fueron provistas por el `.env` raiz.

### 3.3 Pasos para activar el modo Gmail

1. Habilitar la verificacion en dos pasos (2FA) en la cuenta de Google dedicada al proyecto.
2. Generar una contrasena de aplicacion de 16 caracteres en la seccion de seguridad de la cuenta de Google.
3. Descomentar y completar en el archivo `.env` raiz las variables del modo Gmail, asegurando que la contrasena se escriba sin espacios ni comillas.
4. Aplicar los cambios recreando el contenedor del microservicio:
   ```bash
   docker compose -f infra/apps/compose.yml up -d --force-recreate ms-rutaexpress-notificaciones
   ```

### 3.4 Validaciones al arrancar (Fail-Fast)

El servicio ejecuta una validacion estricta de configuracion al iniciar (`ValidadorConfiguracionSmtp`). Ante inconsistencias, aborta el arranque con un mensaje claro que identifica unicamente los nombres de variables faltantes o invalidas sin exponer credenciales:
- `SPRING_MAIL_PASSWORD es obligatoria con RUTAEXPRESS_CORREO_SMTP_AUTH=true`: falta definir la contrasena al activar autenticacion.
- `SPRING_MAIL_USERNAME es obligatoria con RUTAEXPRESS_CORREO_SMTP_AUTH=true`: falta definir el usuario.
- `RUTAEXPRESS_CORREO_SMTP_STARTTLS debe ser true con RUTAEXPRESS_CORREO_SMTP_AUTH=true (la contrasena no viaja sin cifrar)`: exigencia obligatoria de cifrado TLS para evitar envio de credenciales en texto plano (regla D4).
- `RUTAEXPRESS_CORREO_REMITENTE debe ser la misma cuenta que SPRING_MAIL_USERNAME con RUTAEXPRESS_CORREO_SMTP_AUTH=true`: Gmail reescribe el encabezado From con la cuenta autenticada; la regla D3 exige que coincidan para prevenir comportamientos inesperados.

### 3.5 Limites y consideraciones operativas

- **Limite de envios:** Cuentas estandar de Gmail imponen un limite maximo aproximado de 500 destinatarios por dia.
- **Entregabilidad y spam:** Al no disponer de registros SPF, DKIM ni DMARC propios sobre el dominio gmail.com con infraestructura dedicada, los correos pueden ser clasificados en carpetas de spam o correo no deseado por los receptores.
- **Monitoreo con Actuator:** El endpoint `/actuator/health` ejecuta un sondeo de conexion SMTP (`MailHealthIndicator`) en cada peticion. No se debe configurar sondeo periodico frecuente contra este endpoint en modo Gmail para evitar bloqueos por tasa de conexiones.

### 3.6 Procedimiento ante exposicion de credenciales

Si la contrasena de aplicacion se ve comprometida o expuesta accidentalmente:
1. Acceder de inmediato al panel de seguridad de la cuenta de Google.
2. Revocar la contrasena de aplicacion afectada.
3. Generar una nueva contrasena de aplicacion y actualizar el archivo `.env` protegido.
4. Recrear el contenedor con `--force-recreate`.

### 3.7 Retorno al modo Mailpit

Para retornar al modo de pruebas local con Mailpit:
1. Comentar o eliminar las variables de correo en el archivo `.env` raiz.
2. Recrear el contenedor del microservicio:
   ```bash
   docker compose -f infra/apps/compose.yml up -d --force-recreate ms-rutaexpress-notificaciones
   ```
