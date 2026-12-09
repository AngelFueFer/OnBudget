import 'dart:io';

import 'package:shelf/shelf.dart';

// Red en notación CIDR (10.0.0.0/8, ::1/128) para decidir de qué proxies se acepta la cabecera de IP
class RedIp {
  final List<int> bytes;
  final int prefijo;

  const RedIp._(this.bytes, this.prefijo);

  // null si el texto no es una red válida
  static RedIp? leer(String texto) {
    final partes = texto.trim().split('/');
    if (partes.isEmpty || partes.length > 2) return null;
    final direccion = InternetAddress.tryParse(partes[0]);
    if (direccion == null) return null;
    final bits = direccion.rawAddress.length * 8;
    final prefijo = partes.length == 2 ? int.tryParse(partes[1]) : bits;
    if (prefijo == null || prefijo < 0 || prefijo > bits) return null;
    return RedIp._(direccion.rawAddress, prefijo);
  }

  bool contiene(InternetAddress direccion) {
    var otra = direccion.rawAddress;
    // IPv4 vista como IPv6 (::ffff:a.b.c.d), habitual en sockets de doble pila
    if (bytes.length == 4 && otra.length == 16 && _esIpv4Mapeada(otra)) otra = otra.sublist(12);
    if (otra.length != bytes.length) return false;
    var restantes = prefijo;
    for (var i = 0; i < bytes.length && restantes > 0; i++) {
      final bitsAqui = restantes >= 8 ? 8 : restantes;
      final mascara = (0xFF << (8 - bitsAqui)) & 0xFF;
      if ((bytes[i] & mascara) != (otra[i] & mascara)) return false;
      restantes -= bitsAqui;
    }
    return true;
  }

  static bool _esIpv4Mapeada(List<int> b) {
    for (var i = 0; i < 10; i++) {
      if (b[i] != 0) return false;
    }
    return b[10] == 0xFF && b[11] == 0xFF;
  }
}

// Lista "a,b,c" de PROXIES_CONFIANZA. Las entradas no válidas se descartan (se avisa al arrancar).
List<RedIp> leerRedes(Iterable<String> textos) => [for (final t in textos) ?RedIp.leer(t)];

// IP del cliente para limitar intentos de contraseña.
// La cabecera (X-Real-IP) solo se cree si la conexión viene de un proxy de confianza:
// si no, cualquiera podría inventarse una IP distinta en cada intento y saltarse el límite.
String ipCliente(Request r, {required String cabecera, required List<RedIp> proxies}) {
  final info = r.context['shelf.io.connection_info'];
  final remota = info is HttpConnectionInfo ? info.remoteAddress : null;
  if (remota == null) return 'desconocida';
  final valor = r.headers[cabecera];
  if (valor != null && valor.trim().isNotEmpty && proxies.any((red) => red.contiene(remota))) {
    // La última entrada es la que añade nuestro proxy; las anteriores las puede escribir el cliente
    return valor.split(',').last.trim();
  }
  return remota.address;
}
