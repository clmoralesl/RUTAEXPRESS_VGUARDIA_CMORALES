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
