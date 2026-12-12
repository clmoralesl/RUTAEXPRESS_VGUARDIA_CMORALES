# Arquitectura de Despliegue Multi-Instancia en AWS (RutaExpress)

## Descripcion General
Este modulo (`infra/aws-ec2`) implementa la infraestructura como codigo (Terraform) y los scripts de aprovisionamiento automatizado (User Data) para trasladar la arquitectura desacoplada de RutaExpress desde el entorno local hacia maquinas virtuales Amazon EC2 segmentadas por rol y responsabilidad tecnica.

---

## Diagrama de Arquitectura y Flujo de Comunicacion

```
                           [ Internet / Clientes Web ]
                                        │
                                        ▼ (HTTPS :443)
┌─────────────────────────────────────────────────────────────────────────────┐
│                            VPC (10.10.0.0/16)                               │
│                                                                             │
│  ┌───────────────────────────────────────────────────────────────────────┐  │
│  │                    Subred Publica (10.10.1.0/24)                      │  │
│  │                                                                       │  │
│  │   ┌───────────────────────────────────────────────────────────────┐   │  │
│  │   │                     Instancia ec2-apps                        │   │  │
│  │   │                    (IP Publica + Privada)                     │   │  │
│  │   │                                                               │   │  │
│  │   │  • Nginx Reverse Proxy (HTTPS :443 / Contexto Seguro MSAL)    │   │  │
│  │   │  • Backend For Frontend - ms-rutaexpress-bff (:8080)          │   │  │
│  │   │  • Frontend Web Angular - rutaexpress-frontend                │   │  │
│  │   │  • Microservicios de Dominio (Envios, Catalogo, etc.)         │   │  │
│  │   └──────────────────────┬──────────────────────┬─────────────────┘   │  │
│  └──────────────────────────┼──────────────────────┼─────────────────────┘  │
│                             │                      │                        │
│                             │ AMQP (:5672)         │ Kafka (:9092)          │
│                             │ (Solo sg_ec2_apps)   │ (Solo sg_ec2_apps)     │
│                             ▼                      ▼                        │
│  ┌───────────────────────────────────────────────────────────────────────┐  │
│  │                    Subred Brokers (10.10.2.0/24)                      │  │
│  │                                                                       │  │
│  │   ┌─────────────────────────────┐   ┌─────────────────────────────┐   │  │
│  │   │      Instancia ec2-mq       │   │    Instancia ec2-kafka      │   │  │
│  │   │                             │   │                             │   │  │
│  │   │ • RabbitMQ 3.13.7 (3 nodos)     │   │ • Apache Kafka (:9092)      │   │  │
│  │   │ • Topologia 9 Quorum Queues │   │ • Zookeeper (:2181)         │   │  │
│  │   │ • Management (:15672-15674)    │   │ • Kafka UI (:8085)          │   │  │
│  │   └─────────────────────────────┘   └─────────────────────────────┘   │  │
│  └───────────────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## Matriz de Security Groups y Segmentacion Estricta

| Security Group | Puerto / Protocolo | Origen Autorizado | Proposito |
| :--- | :--- | :--- | :--- |
| **`sg_ec2_apps`** | `443/TCP` (HTTPS) | `0.0.0.0/0` (Internet) | Trafico seguro cifrado hacia Nginx Reverse Proxy y MSAL |
| | `8080/TCP` (HTTP) | `0.0.0.0/0` (Internet) | Integracion HTTP_PROXY del API Gateway hacia ms-rutaexpress-bff. Riesgo aceptado R-B (issue #120), ver 'Riesgos aceptados' |
| | `80/TCP` (HTTP) | `0.0.0.0/0` (Internet) | Redireccion permanente HTTP 301 a HTTPS |
| | `22/TCP` (SSH) | `var.allowed_admin_cidr` | Gestion y administracion tecnica remota |
| **`sg_ec2_mq`** | `5672-5674/TCP` (AMQP) | **`sg_ec2_apps` (Exclusivo)** | Aislamiento estricto: solo el backend produce/consume colas |
| | `15672-15674/TCP` (HTTP) | `sg_ec2_apps` y `var.allowed_admin_cidr` | Panel de monitoreo RabbitMQ Management UI y API de administracion |
| | `22/TCP` (SSH) | `var.allowed_admin_cidr` | Administracion remota |
| **`sg_ec2_kafka`** | `9092/TCP` (Kafka) | **`sg_ec2_apps` (Exclusivo)** | Aislamiento estricto: solo el backend produce/consume eventos |
| | `8085/TCP` (HTTP) | `var.allowed_admin_cidr` | Panel de inspeccion Kafka UI |
| | `22/TCP` (SSH) | `var.allowed_admin_cidr` | Administracion remota |

---

## Estructura del Modulo

- `main.tf`: Declaracion de la VPC, subredes, tablas de enrutamiento, reglas de aislamiento de Security Groups y las 3 instancias EC2 (`ec2_apps`, `ec2_mq`, `ec2_kafka`).
- `variables.tf`: Parametrizacion de region AWS, tipos de instancia (`t3.large` para apps y kafka, `t3.medium` para mq), rangos CIDR y claves SSH.
- `outputs.tf`: Exportacion automatica de IPs publicas y privadas, comandos SSH formateados y URLs directas a los paneles.
- `scripts/bootstrap-mq.sh`: Script de inicializacion para `ec2-mq` que instala Docker, aprovisiona el cluster RabbitMQ 3.13.7 de tres nodos y declara la topologia de 9 Quorum Queues, 3 exchanges y Dead Letter Queues.
- `scripts/bootstrap-kafka.sh`: Script para `ec2-kafka` que aprovisiona Zookeeper, Kafka y Kafka UI, configurando `KAFKA_ADVERTISED_LISTENERS` con la IP privada para enrutamiento interno.
- `scripts/bootstrap-apps.sh`: Script para `ec2-apps` que inyecta las IPs privadas de `ec2-mq` y `ec2-kafka` en el archivo `.env`, genera certificados SSL y levanta la suite de microservicios tras Nginx HTTPS.
- `verificar_despliegue_aws.ps1`: Suite automatizada de comprobacion de reglas de aislamiento de red y sintaxis HCL.

---

### Topologia y Limitaciones del Cluster RabbitMQ en AWS (Issue #100)
- **Cluster de tres nodos en host unico (`ec2-mq`):** Los contenedores `rutaexpress-rabbitmq1` (puertos 5672 y 15672), `rutaexpress-rabbitmq2` (5673 y 15673) y `rutaexpress-rabbitmq3` (5674 y 15674) se ejecutan sobre la misma instancia `ec2-mq`.
- **Tipo de instancia y memoria:** Se utiliza una instancia `t3.medium` (4 GiB de memoria) para dar soporte holgado a tres nodos configurados con `vm_memory_high_watermark.absolute = 512MiB` y limite de contenedor `mem_limit: 768m` mas la ejecucion del sistema operativo.
- **Limitacion de alta disponibilidad:** El cluster de tres nodos en una sola instancia tolera la caida de un nodo o contenedor con conmutacion automatica y conservacion de mensajes en Quorum Queues, pero no protege ante la caida total de la instancia EC2 anfitriona.

---

## Procedimiento de Despliegue en AWS

1. **Configurar Credenciales de AWS**:
   ```powershell
   $env:AWS_ACCESS_KEY_ID="tu-access-key"
   $env:AWS_SECRET_ACCESS_KEY="tu-secret-key"
   $env:AWS_SESSION_TOKEN="tu-session-token" # Si se utiliza AWS Academy / Learner Lab
   ```

2. **Validar la Configuracion de Infraestructura**:
   ```powershell
   powershell -ExecutionPolicy Bypass -File infra/aws-ec2/verificar_despliegue_aws.ps1
   ```

3. **Ejecutar Despliegue o Redespliegue con Terraform**:
   ```powershell
   cd infra/aws-ec2
   terraform init
   terraform plan "-replace=aws_instance.ec2_mq" "-replace=aws_instance.ec2_kafka" "-replace=aws_instance.ec2_apps" -out=tfplan
   terraform apply tfplan
   ```

   Revisar que el plan no destruya la VPC ni el API Gateway antes de aplicar. El redespliegue con `-replace` reemplaza las tres instancias juntas porque `ec2_apps` recibe las IP privadas de los brokers en su `user_data`. Destruye los datos en los brokers y requiere autorizacion expresa, credenciales vigentes y antivirus que no intercepte TLS desactivado si aplica.

   > Nota (issue #99 y #141): `user_data` solo se ejecuta en el primer arranque de la instancia. Modificar `bootstrap-mq.sh` o `bootstrap-kafka.sh` no reconfigura instancias existentes. Para aplicar una topologia nueva de RabbitMQ sin reemplazar instancias, ver `infra/mq/README.md`, seccion 5. Para el recorrido de las consolas en la presentacion, ver `infra/README.md`.

4. **Comprobar Conectividad Cloud**:
   - Abrir en el navegador: `https://<ec2_apps_public_ip>/salud-proxy`
   - Monitorear RabbitMQ (nodos 1, 2 y 3): `http://<ec2_mq_public_ip>:15672/`, `:15673/` y `:15674/`
   - Monitorear Kafka: `http://<ec2_kafka_public_ip>:8085/`
   - Procedimiento de demostracion y verificacion de consolas: ver [infra/README.md](../README.md).

5. **Inyectar el Oracle Wallet**:
   ```powershell
   powershell -ExecutionPolicy Bypass -File infra/aws-ec2/inyectar_wallet.ps1 -KeyPath <ruta-a-labsuser.pem>
   ```
   El script copia el wallet a `ec2-apps`, recrea envios, catalogo, auditoria y BFF, y verifica que los cuatro contenedores queden en ejecucion con su nombre normal. Termina con codigo 0 si todo queda bien y con un codigo distinto de 0 (y un mensaje en rojo) si falla `scp`, `ssh` o algun contenedor no queda en ejecucion.

---

## API Gateway y JWT Authorizer (issue #101)

El API Gateway (HTTP API) valida el token de Microsoft Entra ID antes de reenviar la peticion al BFF.

- **Rutas protegidas por defecto:** `GET|POST|PUT|PATCH|DELETE /{proxy+}` exigen token (autorizador JWT). Una ruta nueva del BFF nace protegida: si no se declara como publica, responde 401 (denegacion por defecto).
- **Rutas publicas:** `GET|POST /api/publico/{proxy+}` no tienen autorizador y usan una segunda integracion (`/api/publico/{proxy}`), porque en esa ruta `{proxy}` captura solo lo que sigue al prefijo.
- **Emisor y audiencia:** tokens v1.0, emisor `https://sts.windows.net/<tenant>/` (con barra final, tenant en minusculas) y audiencia `api://a55c035c-76ef-4ddf-ab9a-545d90386f03`. Se parametrizan con `azure_ad_tenant_id` (obligatoria, sin valor por defecto) y `api_audiencias_jwt`. Deben coincidir exactamente con los que configure el BFF (issue #95).
- **Autenticacion y autorizacion:** el Gateway valida firma, emisor, audiencia y vigencia (401 si falla). Los roles los valida el BFF (403 si el rol no alcanza). El Gateway reenvia `Authorization` y el BFF vuelve a validar el token.
- **Preflight `OPTIONS`:** la responde el CORS nativo del Gateway sin token (204). Esta prohibido agregar rutas `OPTIONS`, `ANY` o `$default`, porque exigirian token a la preflight y el navegador bloquearia todas las llamadas.
- **CORS con cabeceras explicitas:** `allow_headers = ["authorization", "content-type"]`. Segun el estandar Fetch, el comodin no cubre `Authorization`, por lo que debe nombrarse. Si el frontend agrega una cabecera propia nueva, hay que agregarla en `api_gateway.tf`.
- **Registro de acceso:** el stage escribe en el grupo de CloudWatch `/aws/apigateway/<project_name>-api-gateway` (retencion de 14 dias) el estado, `integrationStatus` y el error del autorizador. No registra cabeceras ni tokens. Un rechazo del Gateway muestra `integrationStatus = "-"`. Si `terraform apply` falla por permisos de CloudWatch en AWS Academy, retirar `access_log_settings` y el grupo de registros, y distinguir el origen del 401 por el cuerpo: el Gateway responde `{"message":"Unauthorized"}` y el BFF responde cuerpo vacio con `WWW-Authenticate: Bearer`.

### Throttling y Retry-After (issue #120)

El stage `$default` implementa throttling global configurable (`gateway_throttling_rafaga = 100`, `gateway_throttling_tasa = 50`), protegiendo la capacidad general de la EC2 ante rafagas compartidas por todos los clientes. La ruta publica `GET /api/publico/{proxy+}` aplica un limite mas estricto (`gateway_throttling_publico_rafaga = 20`, `gateway_throttling_publico_tasa = 10`) para mitigar abusos sobre el cotizador y rutas sin autorizador. Si el throttling del Gateway se activa, responde HTTP 429 con cuerpo `{"message":"Too Many Requests"}`, a diferencia del 429 emitido por el limitador por IP del BFF que responde `{"codigo":"LIMITE_TASA_EXCEDIDO",...}` con cabecera `Retry-After`. Ademas, `expose_headers = ["retry-after"]` en CORS permite a los navegadores leer dicha cabecera ante respuestas 429 en llamadas de origen cruzado.

### Limitaciones declaradas

- **Acceso directo al BFF:** el BFF tambien es alcanzable por `http://<ip>:8080` y `https://<ip>/api/` sin pasar por el Gateway. Desde el issue #95 el BFF valida firma, vigencia, emisor y audiencia (las mismas variables de Terraform que el Gateway) tambien en el acceso directo; lo que permanece es la exposicion de red. Ver subseccion 'Riesgos aceptados' (R-B).
- **Token sin renovacion en el frontend:** `catalogo`, `auditoria` y `reportes` adjuntan el token guardado en `sessionStorage['access_token']`, obtenido una sola vez al volver del login. Tras su expiracion (60 a 90 minutos) reciben 401, ahora emitido por el Gateway. Es una limitacion preexistente que requiere un issue aparte en el frontend.
- **Orden de despliegue del BFF (issue #95):** `bootstrap-apps.sh` solo corre en el primer arranque de `ec2-apps` y `actualizar.sh` no regenera el `.env`. Antes de actualizar el BFF, agregar `AZURE_TENANT_ID` (GUID del tenant) y `AZURE_API_AUDIENCIAS` (las mismas audiencias de `api_audiencias_jwt`, separadas por comas) al `.env` existente, o recrear la instancia con `terraform apply -replace=aws_instance.ec2_apps`. Si se actualiza el BFF antes, no arranca (fallo cerrado esperado) y el servicio queda caido. El BFF ya no usa `JWK_SET_URI`.
- **Desfase de reloj:** cerca de `exp`, el Gateway puede rechazar un token que el BFF aun aceptaria (tolerancia de 60 s en Spring).

### Riesgos aceptados

- **R-B (Acceso directo al BFF y cifrado del tramo Gateway-EC2):** Quien conozca la IP publica puede invocar al BFF directamente a traves de dos puertas: `http://<ip>:8080` (HTTP plano) y `https://<ip>/api/` (Nginx TLS).
  - *Elementos de contencion:* ms-rutaexpress-bff valida de manera autonoma firma, emisor, audiencia y vigencia del JWT (#95). Por la puerta de Nginx, el proxy inyecta `$remote_addr` al final de `X-Forwarded-For` de forma confiable (`forward-headers-strategy: native`), garantizando que el limite de tasa por IP del cotizador opere por visitante real y no pueda falsearse.
  - *Elementos no contenidos:* El token viaja sin cifrar entre el API Gateway y el puerto 8080 de la EC2 a traves de la red publica de AWS, y el throttling del Gateway no protege las invocaciones directas a la EC2.
  - *Solucion para produccion:* Implementar VPC Link hacia un Network Load Balancer (NLB) interno en subred privada, cerrando la regla del puerto 8080 en el Security Group unicamente al rango CIDR de la VPC.

### Guia de demostracion con curl (PowerShell)

No usar `--insecure` contra el Gateway: tiene certificado valido de AWS. El token nunca se pega en la consola ni en archivos.

```powershell
$gw = terraform -chdir=infra/aws-ec2 output -raw api_gateway_url

# 1. Sin token: 401 del Gateway, cuerpo {"message":"Unauthorized"}
curl.exe -s -i "$gw/api/bff/envios"

# 2. Token alterado: 401 del Gateway
#    Copiar el token desde el navegador (DevTools > Application > Session Storage > access_token)
#    al portapapeles.
$env:RUTAEXPRESS_TOKEN = (Get-Clipboard)
$alterado = $env:RUTAEXPRESS_TOKEN.Substring(0, $env:RUTAEXPRESS_TOKEN.Length - 1) + 'A'
curl.exe -s -i -H "Authorization: Bearer $alterado" "$gw/api/bff/envios"

# 3. Token valido: 200 desde el BFF (solo se muestra el codigo)
curl.exe -s -o NUL -w "%{http_code}`n" -H "Authorization: Bearer $env:RUTAEXPRESS_TOKEN" "$gw/api/bff/envios"

# 4. Rutas publicas sin token: 200
curl.exe -s -o NUL -w "%{http_code}`n" "$gw/api/publico/salud"

# 5. Preflight sin token: 204
curl.exe -s -o NUL -w "%{http_code}`n" -X OPTIONS -H "Origin: https://<ec2_apps_public_ip>" -H "Access-Control-Request-Method: GET" -H "Access-Control-Request-Headers: authorization" "$gw/api/bff/envios"

# Evidencia de que el 401 no llego al BFF (integrationStatus "-")
$logGroup = (terraform -chdir=infra/aws-ec2 output -json jwt_authorizer | ConvertFrom-Json).log_group
aws logs tail $logGroup --since 10m

Remove-Item Env:RUTAEXPRESS_TOKEN
```

Pasos manuales adicionales (los claims se revisan con `colaboracion/herramientas/extraer_claims_jwt.ps1`, sin mostrar nunca el token completo):

- **B3, token vencido:** usar un token guardado de mas de una hora (en variable de entorno); esperado 401 del Gateway.
- **B4, otro tenant:** token de una cuenta de otro tenant (`iss` distinto); esperado 401 del Gateway. Requiere una cuenta de otro tenant; si no existe, queda no verificado.
- **B5, otra audiencia:** token de Microsoft Graph (`aud = 00000003-...`); esperado 401 del Gateway.
- **B6, sin prefijo `Bearer`:** el Gateway acepta el token sin el prefijo, pero el BFF no reconoce el esquema y responde 401 (`integrationStatus` numerico en el registro).

---

## Frontend a traves del API Gateway (issue #125)

### Flujo de Configuracion en Tiempo de Ejecucion
En entornos productivos (AWS), la URL del API Gateway HTTP API v2 cambia con cada despliegue o recreacion de infraestructura mediante Terraform. Para evitar recompilaciones de la imagen de frontend y prevenir la perdida de configuracion tras actualizaciones con `actualizar.sh`:

1. **Aprovisionamiento y desacoplamiento:** En el primer arranque de la instancia `ec2-apps`, `bootstrap-apps.sh` recibe la variable de entorno `API_GATEWAY_URL` y la almacena en `/opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/frontend.env` con el formato `RUTAEXPRESS_API_URL=<api_endpoint>`.
2. **Supervivencia a despliegues (C13):** `frontend.env` reside en la raiz del monorepo y coincide con el patron `*.env` de `.gitignore`. Por consiguiente, `git reset --hard origin/main` en `/opt/rutaexpress/actualizar.sh` no altera ni elimina este archivo.
3. **Inyeccion de Compose:** `infra/apps/compose.yml` carga este archivo mediante `env_file` con `required: false`. En entornos locales donde `frontend.env` no existe, la variable `RUTAEXPRESS_API_URL` queda sin definir y el sistema opera en modo mismo origen (Same-Origin).
4. **Validacion de entrada y generacion de config.js:** Al arrancar el contenedor Nginx de `rutaexpress-frontend`, el script `/docker-entrypoint.d/40-rutaexpress-config.sh` aplica una lista blanca estricta sobre `RUTAEXPRESS_API_URL`. Si el valor es invalido o contiene saltos de linea, el contenedor detiene su ejecucion (fallo cerrado). Si es valido, genera `/usr/share/nginx/html/config.js` exponiendo `window.__RUTAEXPRESS_CONFIG__ = Object.freeze({ apiUrl: "<url>" });`.
5. **Carga en el navegador:** Un tag `<script src="config.js">` sincrono en `<head>` garantiza que la URL este disponible en `window.__RUTAEXPRESS_CONFIG__` antes de que Angular inicie la aplicacion. La funcion utilitaria `obtenerApiUrl()` centraliza la resolucion para todos los servicios Angular y para la configuracion de `MsalInterceptor`.
6. **Cache-Control estricto (C12):** Nginx aplica `location = /config.js` con cabecera `Cache-Control: no-store` para evitar que el navegador o proxies intermedios almacenen una URL obsoleta del Gateway.

### Registro de URI de Redireccion en Microsoft Entra ID (D12)
La URI de redireccion configurada en MSAL (`window.location.origin + '/'`) depende de la IP publica dinamica de `ec2-apps`.
- Tras cada `terraform apply` que asigne una nueva IP publica a `ec2-apps`, se debe registrar inmediatamente `https://<nueva-ip-ec2-apps>/` en el portal de Microsoft Entra ID (Azure Portal > App Registrations > RutaExpress > Authentication > Single-page application).
- Como regla de higiene y seguridad, eliminar del registro de Entra ID cualquier IP antigua u obsoleta (por ejemplo, `https://44.204.155.46/`).

### Persistencia de location /api/ y mitigacion de CORS (D7)
- Se mantiene la directiva `location /api/` en ambos Nginx (proxy de borde y contenedor frontend) para asegurar compatibilidad con el entorno de desarrollo local (el cual no utiliza API Gateway).
- En AWS, el acceso directo al BFF en el puerto 8080 sigue expuesto como riesgo aceptado R-B (#120), validando tokens de forma autonoma.
- Dado que el frontend desplegado invoca los endpoints directamente a traves del API Gateway, las llamadas al proxy de borde se limitan a recursos del mismo origen. Esto desacopla el frontend del CORS reflejado del borde, permitiendo que el issue #121 retire dicho mecanismo de forma limpia.

### Comprobacion Automatizada
El script `infra/aws-ec2/verificar_frontend_gateway.ps1` permite validar tanto la construccion local como el despliegue en la nube:

1. **Verificacion local (Docker y script de configuracion):**
   ```powershell
   powershell -ExecutionPolicy Bypass -File infra/aws-ec2/verificar_frontend_gateway.ps1 -Local
   ```
2. **Verificacion remota (Borde y API Gateway):**
   ```powershell
   powershell -ExecutionPolicy Bypass -File infra/aws-ec2/verificar_frontend_gateway.ps1 -Borde "https://<ip-ec2-apps>" -Gateway "https://<id>.execute-api.us-east-1.amazonaws.com"
   ```

### Comprobacion de Supervivencia a Actualizaciones (C13)
Para verificar en AWS que una actualizacion de codigo no elimina la configuracion del Gateway:
1. Conectarse por SSH a `ec2-apps` y ejecutar:
   ```bash
   sudo /opt/rutaexpress/actualizar.sh
   ```
2. Confirmar que el archivo `/opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/frontend.env` continua existiendo con el valor intacto.
3. Ejecutar la comprobacion 1 desde PowerShell:
   ```powershell
   curl.exe -sk -i "https://<ip-ec2-apps>/config.js"
   ```
   Verificar que responde HTTP 200 con `Cache-Control: no-store` y la URL valida del API Gateway.

---

## Recuperacion tras una inyeccion interrumpida

Si una recreacion de contenedores se corta a mitad (por ejemplo, porque se perdio la sesion SSH), los servicios pueden quedar detenidos o con nombres temporales del tipo `<id>_ms-rutaexpress-envios`.

1. Diagnosticar desde `ec2-apps`:
   ```bash
   sudo docker ps -a --format '{{.Names}} {{.Status}}'
   ```
2. Recrear los cuatro servicios con las imagenes ya construidas (sin compilar de nuevo):
   ```bash
   cd /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES
   sudo docker compose -f infra/apps/compose.yml up -d --no-build --force-recreate ms-rutaexpress-envios ms-rutaexpress-catalogo ms-rutaexpress-auditoria ms-rutaexpress-bff
   ```
3. Repetir el paso 1 y confirmar que los cuatro aparecen como `Up` con su nombre normal.

---

## Correo con Gmail (Issue #133)

El despliegue en AWS EC2 permite configurar el envio real de correos mediante Gmail SMTP sin exponer contrasenas en el estado de Terraform ni en archivos versionados.

### 1. Creacion del parametro seguro en AWS SSM Parameter Store
1. En la consola de administracion de AWS, navegar a **Systems Manager** > **Parameter Store** y hacer clic en **Create parameter**.
2. Configurar los campos:
   - **Name:** `/rutaexpress/correo/smtp-password` (o ruta jerarquica equivalente).
   - **Tier:** `Standard`.
   - **Type:** `SecureString`.
   - **KMS Key Source:** `My current account` (clave administrada por defecto `aws/ssm`).
   - **Value:** La contrasena de aplicacion de 16 letras generada en la cuenta de Google, ingresada **sin espacios ni comillas**.
3. Guardar el parametro. **No utilizar** `aws ssm put-parameter --value` en la terminal o scripts de linea de comandos para evitar registrar la credencial en el historial del shell.

### 2. Configuracion de Terraform y Despliegue
1. En `infra/aws-ec2/terraform.tfvars`, descomentar y definir:
   ```hcl
   correo_smtp_usuario       = "cuenta-proyecto@gmail.com"
   correo_smtp_parametro_ssm = "/rutaexpress/correo/smtp-password"
   ```
2. Ejecutar el despliegue con `terraform apply`. La instancia `ec2-apps` asociara el perfil de instancia IAM (`LabInstanceProfile` en AWS Academy) e IMDSv2 con limite de un salto (`http_put_response_hop_limit = 1`).
   
   Nota sobre el sistema operativo: La AMI configurada es Ubuntu 22.04 LTS (`main.tf`), cuyos repositorios oficiales incluyen el paquete `awscli` (AWS CLI v1). Si se actualiza a Ubuntu 24.04 LTS en el futuro, `awscli` ya no forma parte de los repositorios estandar de apt y requerira instalacion alternativa.

### 3. Comprobacion de lectura sin revelar el secreto
Para verificar que el parametro existe y es accesible sin exponer su contenido sensible:
```bash
aws ssm get-parameter --name "/rutaexpress/correo/smtp-password" --query Parameter.Name
```

### 4. Rotacion de la contrasena de aplicacion
Si se regenera o cambia la contrasena en Google:
1. Actualizar el valor del parametro en AWS SSM Parameter Store.
2. Conectarse por SSH a `ec2-apps` y ejecutar el script de configuracion con permisos de superusuario:
   ```bash
   sudo bash /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/infra/aws-ec2/scripts/configurar_correo.sh
   ```
3. Recrear el contenedor de notificaciones:
   ```bash
   cd /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES
   sudo docker compose -f infra/apps/compose.yml up -d --force-recreate ms-rutaexpress-notificaciones
   ```

### 5. Riesgo residual declarado
En modo Gmail, la instancia `ec2-apps` se ejecuta asociada al rol `LabRole` (mediante `LabInstanceProfile`), el cual posee permisos administrativos amplios en entornos AWS Academy / Learner Lab.
- Los contenedores dentro de la red Docker no alcanzan las credenciales de la instancia gracias a la configuracion de IMDSv2 con un solo salto de red (`http_put_response_hop_limit = 1`).
- Sin embargo, cualquier operador con acceso SSH y privilegios `sudo` dentro de la maquina host puede inspeccionar los archivos `.env` en disco.
- El restablecimiento (reset) de la sesion del laboratorio AWS Academy borra los parametros de SSM, lo que provocara que el script retorne a modo Mailpit en el siguiente aprovisionamiento.

### 6. Retorno al modo Mailpit en AWS
Para deshabilitar Gmail y volver al simulador local Mailpit:
- **Desde Terraform:** Vaciar las variables `correo_smtp_usuario = ""` y `correo_smtp_parametro_ssm = ""` en `terraform.tfvars` y aplicar con `terraform apply`.
- **Desde la instancia en caliente:** Vaciar la variable `CORREO_SMTP_PARAMETRO_SSM=""` en `/opt/rutaexpress/correo.conf`, ejecutar `sudo bash /opt/rutaexpress/RUTAEXPRESS_VGUARDIA_CMORALES/infra/aws-ec2/scripts/configurar_correo.sh` y recrear el contenedor `ms-rutaexpress-notificaciones`.
