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

## App 1.0.2 (sin publicar)

- Bienvenida: paso nuevo «Tus bancos y ahorro» (opcional), entre Finanzas y Gastos fijos. Se añaden las cuentas con su saldo de hoy y se pueden conectar con el banco desde ahí. Sin cuentas, se puede escribir cuánto hay ahorrado y se apunta como «Ahorro inicial».

## App 1.0.1 (sin publicar)

- Seguridad: la clave privada de la conexión bancaria se guarda en el almacén seguro del sistema (Keystore en Android), con migración automática al abrir la app.
- Las copias de seguridad de Android ya no incluyen secretos ni la bandeja de notificaciones del banco.
- Sincronización opcional con tu propio servidor, cifrada de extremo a extremo (el móvil guarda el mes en curso; los meses anteriores se piden con conexión).
- Notificaciones del banco: el dinero que entra (Bizum o transferencia recibida, devoluciones) se propone como ingreso; el saldo que traen ya no se apunta como gasto; las operaciones de bolsa se ignoran. Se leen también Unicaja, Abanca, Kutxabank, MyInvestor y Ruralvía.
- Conexión con el banco: ya no se pierden movimientos distintos que el banco marca con la misma referencia (varios Bizum del día), y un apunte de Ahorro del mismo importe no tapa un movimiento real.
- Ahorro: con saldo del banco, se muestra lo que hay en el banco menos lo que queda del mes en curso; al cerrar el mes el remanente pasa a ahorro. Con una sola cuenta se hace solo; con varias, la app pregunta para qué es cada una (gastos, ahorro o ambas) y el mes se descuenta una vez de la de «ambas».
- Movimientos ordenados por fecha, separados por meses y con el día de cada uno.
- Tutorial del primer inicio sobre las tres pantallas (se puede saltar en el último paso de la configuración y volver a ver desde Configuración) y tutorial de la conexión con el banco.

## App 1.0.0

- Primera versión publicada en la prueba cerrada de Google Play.
