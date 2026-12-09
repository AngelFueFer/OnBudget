# Cambios

Formato: una entrada por versión de la app (`vX.Y.Z`) y del servidor (`servidor-vX.Y.Z`).

## Servidor 1.0.0 (sin publicar)

- Imagen Docker para amd64 y arm64 (Raspberry Pi, NAS ARM), compilada con SQLite incluida (sqlite3 3.x).
- Las sesiones de un móvil caducan tras 90 días sin conectarse (`CADUCIDAD_SESION_DIAS`).
- Los datos falsos de `/kdf` para nombres que no existen salen de un secreto propio del servidor: ya no se pueden calcular desde fuera para saber quién tiene cuenta.
- Rotación de la clave de una bóveda (`PUT /v2/bovedas/{id}/clave`) con `generacionClave`: al quitar a alguien, deja de poder leer lo nuevo.
- La IP real (`X-Real-IP`) solo se acepta desde proxies de confianza (`PROXIES_CONFIANZA`).
- La imagen solo se publica al crear una etiqueta `servidor-v*` o lanzando el workflow a mano.
- Datos por mes: cada cambio lleva su mes (`AAAA-MM` o `fijos`), se pueden pedir solo unos meses, cada mes tiene su instantánea y `GET /v2/bovedas/{id}/periodos` lista los meses. Así el móvil guarda solo el mes en curso.
- Esquema de base de datos v3 (se actualiza solo al arrancar).

## App 1.0.1 (sin publicar)

- Seguridad: la clave privada de la conexión bancaria se guarda en el almacén seguro del sistema (Keystore en Android), con migración automática al abrir la app.
- Las copias de seguridad de Android ya no incluyen secretos ni la bandeja de notificaciones del banco.

## App 1.0.0

- Primera versión publicada en la prueba cerrada de Google Play.
