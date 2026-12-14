# ==============================================================================
# Variables de Configuracion - Despliegue Multi-Instancia AWS (Issue #26)
# ==============================================================================

variable "aws_region" {
  description = "Region de AWS para el despliegue distribuido"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefijo para nombramiento de recursos"
  type        = string
  default     = "rutaexpress"
}

variable "environment" {
  description = "Ambiente de despliegue"
  type        = string
  default     = "sprint2"
}

variable "vpc_cidr" {
  description = "Rango CIDR para la VPC dedicada de RutaExpress"
  type        = string
  default     = "10.10.0.0/16"
}

variable "public_subnet_cidr" {
  description = "CIDR de la subred publica para ec2-apps"
  type        = string
  default     = "10.10.1.0/24"
}

variable "private_subnet_cidr" {
  description = "CIDR de la subred para brokers ec2-mq y ec2-kafka"
  type        = string
  default     = "10.10.2.0/24"
}

variable "instance_type_apps" {
  description = "Tipo de instancia EC2 para frontend, BFF y microservicios"
  type        = string
  default     = "t3.large"
}

variable "instance_type_mq" {
  description = "Tipo de instancia EC2 para el cluster RabbitMQ de tres nodos (D9: 4 GiB requeridos para tres nodos con mem_limit de 768m mas SO)"
  type        = string
  default     = "t3.medium"
}

variable "instance_type_kafka" {
  description = "Tipo de instancia EC2 para el cluster Zookeeper (3 nodos), Kafka (3 brokers) y Kafka UI (8 GiB requeridos: 3x256 MB ZK + 3x512 MB Kafka = 2.3 GB heap, mas Kafka UI ~400 MB y memoria nativa JVM; riesgo de OOM en 4 GiB)"
  type        = string
  default     = "t3.large"
}

variable "ssh_key_name" {
  description = "Nombre del Key Pair de AWS para administracion por SSH"
  type        = string
  default     = "rutaexpress-key"
}

variable "allowed_admin_cidr" {
  description = "CIDR autorizado para SSH y consolas (IP publica del administrador con /32)"
  type        = string

  validation {
    condition     = can(cidrhost(var.allowed_admin_cidr, 0)) && !endswith(var.allowed_admin_cidr, "/0")
    error_message = "allowed_admin_cidr debe ser un CIDR valido y no puede abrir a todo Internet (/0)."
  }
}

# ==============================================================================
# Credenciales de Oracle ATP (Issue #94)
# Sin valor por defecto: se entregan en terraform.tfvars (excluido de Git) o con
# variables de entorno TF_VAR_<nombre>. Ver terraform.tfvars.example.
# El conjunto de caracteres es restringido porque bootstrap-apps.sh escribe el
# .env con un heredoc sin comillas: bash alteraria $, acento grave, \ o comillas.
# Los espacios se excluyen porque un # precedido de espacio inicia un comentario
# en el .env que lee Docker Compose.
# ==============================================================================

variable "oracle_envios_password" {
  description = "Contrasena de USER_ENVIOS en Oracle ATP (tambien usada por ORACLE_DB_PASSWORD)"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_.#-]{12,30}$", var.oracle_envios_password))
    error_message = "oracle_envios_password debe tener entre 12 y 30 caracteres y usar solo letras, digitos, guion bajo, guion, punto o numeral."
  }
}

variable "oracle_catalogo_password" {
  description = "Contrasena de USER_CATALOGO en Oracle ATP"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_.#-]{12,30}$", var.oracle_catalogo_password))
    error_message = "oracle_catalogo_password debe tener entre 12 y 30 caracteres y usar solo letras, digitos, guion bajo, guion, punto o numeral."
  }
}

variable "oracle_auditoria_password" {
  description = "Contrasena de USER_AUDITORIA en Oracle ATP"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_.#-]{12,30}$", var.oracle_auditoria_password))
    error_message = "oracle_auditoria_password debe tener entre 12 y 30 caracteres y usar solo letras, digitos, guion bajo, guion, punto o numeral."
  }
}

variable "oracle_reportes_password" {
  description = "Contrasena de USER_REPORTES en Oracle ATP"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9_.#-]{12,30}$", var.oracle_reportes_password))
    error_message = "oracle_reportes_password debe tener entre 12 y 30 caracteres y usar solo letras, digitos, guion bajo, guion, punto o numeral."
  }
}

# ==============================================================================
# JWT Authorizer del API Gateway con Microsoft Entra ID (Issue #101)
# El emisor y la audiencia deben coincidir con los que valida el BFF (issue #95).
# Tokens de la API en formato v1.0: iss = https://sts.windows.net/<tenant>/
# ==============================================================================

variable "azure_ad_tenant_id" {
  description = "ID del tenant de Microsoft Entra ID que emite los tokens (GUID). Sin valor por defecto: se entrega en terraform.tfvars o TF_VAR_azure_ad_tenant_id"
  type        = string

  validation {
    condition     = can(regex("^(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.azure_ad_tenant_id))
    error_message = "azure_ad_tenant_id debe ser un GUID (formato xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx)."
  }
}

variable "api_audiencias_jwt" {
  description = "Audiencias (claim aud) aceptadas por el JWT Authorizer. Tokens v1.0 de la API de RutaExpress usan el App ID URI"
  type        = list(string)
  default     = ["api://a55c035c-76ef-4ddf-ab9a-545d90386f03"]

  validation {
    condition     = length(var.api_audiencias_jwt) > 0 && alltrue([for a in var.api_audiencias_jwt : can(regex("^[A-Za-z0-9:/._-]+$", a))])
    error_message = "api_audiencias_jwt debe contener al menos una audiencia, solo con letras, digitos y los caracteres : / . _ - (el valor se escribe en un .env sin comillas y separado por comas)."
  }
}


# Issue #120: throttling del API Gateway. Es un limite global del stage
# (cubeta de tokens compartida por todos los clientes), no por IP.
# El limite de las rutas publicas debe ser menor o igual al del stage.
variable "gateway_throttling_rafaga" {
  description = "Rafaga maxima de peticiones del stage del API Gateway"
  type        = number
  default     = 100
  validation {
    condition     = var.gateway_throttling_rafaga >= 1
    error_message = "gateway_throttling_rafaga debe ser al menos 1 (0 bloquea todo el trafico)."
  }
}

variable "gateway_throttling_tasa" {
  description = "Peticiones por segundo sostenidas del stage del API Gateway"
  type        = number
  default     = 50
  validation {
    condition     = var.gateway_throttling_tasa >= 1
    error_message = "gateway_throttling_tasa debe ser al menos 1 (0 bloquea todo el trafico)."
  }
}

variable "gateway_throttling_publico_rafaga" {
  description = "Rafaga maxima de GET /api/publico/{proxy+} (rutas sin token, incluye el cotizador)"
  type        = number
  default     = 20
  validation {
    condition     = var.gateway_throttling_publico_rafaga >= 1
    error_message = "gateway_throttling_publico_rafaga debe ser al menos 1."
  }
}

variable "gateway_throttling_publico_tasa" {
  description = "Peticiones por segundo sostenidas de GET /api/publico/{proxy+}"
  type        = number
  default     = 10
  validation {
    condition     = var.gateway_throttling_publico_tasa >= 1
    error_message = "gateway_throttling_publico_tasa debe ser al menos 1."
  }
}

# ==============================================================================
# Correo saliente con Gmail (Issue #133). Opcional: con ambas vacias, ec2-apps usa Mailpit.
# La contrasena de aplicacion NO pasa por Terraform: es un parametro SecureString de SSM
# creado a mano (ver README, seccion de correo) que la instancia lee al arrancar.
# ==============================================================================

variable "correo_smtp_usuario" {
  description = "Cuenta de Gmail del proyecto; tambien es el remitente. Vacia: Mailpit"
  type        = string
  default     = ""

  validation {
    condition     = var.correo_smtp_usuario == "" || can(regex("^[a-z0-9._+-]+@gmail\\.com$", var.correo_smtp_usuario))
    error_message = "correo_smtp_usuario debe ser una direccion @gmail.com en minusculas o quedar vacia."
  }
}

variable "correo_smtp_parametro_ssm" {
  description = "Nombre del parametro SecureString de SSM con la contrasena de aplicacion. Vacio: Mailpit"
  type        = string
  default     = ""

  validation {
    condition     = var.correo_smtp_parametro_ssm == "" || can(regex("^(/[A-Za-z0-9_.-]+){1,5}$", var.correo_smtp_parametro_ssm))
    error_message = "correo_smtp_parametro_ssm debe ser una ruta como /rutaexpress/correo/smtp-password o quedar vacio."
  }
}

variable "perfil_instancia_apps" {
  description = "Perfil de instancia IAM de ec2-apps en modo Gmail. En AWS Academy solo existe LabInstanceProfile"
  type        = string
  default     = "LabInstanceProfile"
}
