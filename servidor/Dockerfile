# Imagen del servidor de sincronización de On Budget (linux/amd64 y linux/arm64).
# sqlite3 3.x trae su propia SQLite con "build hooks", por eso se compila con "dart build cli"
# (dart compile exe no admite hooks) y se copia la carpeta bundle entera (binario + lib/libsqlite3.so).

# La compilación corre en la arquitectura de quien construye y compila de forma cruzada para la de destino:
# así la imagen arm64 no necesita emular Dart (mucho más rápido en GitHub Actions).
FROM --platform=$BUILDPLATFORM dart:stable AS compilacion
ARG TARGETARCH=amd64
WORKDIR /app
COPY pubspec.yaml pubspec.lock ./
RUN dart pub get
COPY . .
RUN dart pub get --offline \
    && arquitectura=$( [ "$TARGETARCH" = "arm64" ] && echo arm64 || echo x64 ) \
    && dart build cli -t bin/onbudget_servidor.dart --target-os linux --target-arch "$arquitectura" -o /app/salida

FROM debian:bookworm-slim
# ca-certificates: por si en el futuro hay llamadas salientes; tini: señales y procesos; curl: healthcheck
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates tini curl \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 1000 --home /datos onbudget \
    && mkdir -p /datos && chown onbudget /datos

# El binario busca la SQLite en ../lib respecto a sí mismo: se mantiene la estructura del bundle
COPY --from=compilacion /app/salida/bundle /opt/onbudget
RUN ln -s /opt/onbudget/bin/onbudget_servidor /usr/local/bin/onbudget-servidor

ENV CARPETA_DATOS=/datos \
    PUERTO=8080 \
    DIRECCION=0.0.0.0
VOLUME /datos
EXPOSE 8080
USER onbudget

HEALTHCHECK --interval=60s --timeout=5s \
  CMD curl -fsk "$( [ -n "$TLS_CERTIFICADO" ] && echo https || echo http )://127.0.0.1:${PUERTO}/salud" || exit 1

ENTRYPOINT ["/usr/bin/tini", "--", "onbudget-servidor"]
CMD ["servir"]
