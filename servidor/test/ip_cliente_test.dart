import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:onbudget_servidor/onbudget_servidor.dart';
import 'package:test/test.dart';

void main() {
  group('Redes de confianza', () {
    test('reconoce direcciones dentro y fuera de una red IPv4', () {
      final red = RedIp.leer('172.16.0.0/12')!;
      expect(red.contiene(InternetAddress('172.17.0.1')), isTrue);
      expect(red.contiene(InternetAddress('172.31.255.255')), isTrue);
      expect(red.contiene(InternetAddress('172.32.0.1')), isFalse);
      expect(red.contiene(InternetAddress('192.168.1.10')), isFalse);
    });

    test('acepta IPv4 vista como IPv6 y redes IPv6', () {
      expect(RedIp.leer('127.0.0.0/8')!.contiene(InternetAddress('::ffff:127.0.0.1')), isTrue);
      expect(RedIp.leer('::1/128')!.contiene(InternetAddress('::1')), isTrue);
      expect(RedIp.leer('::1/128')!.contiene(InternetAddress('::2')), isFalse);
    });

    test('una dirección sin prefijo es una sola IP y los textos raros se descartan', () {
      expect(RedIp.leer('10.0.0.5')!.contiene(InternetAddress('10.0.0.5')), isTrue);
      expect(RedIp.leer('10.0.0.5')!.contiene(InternetAddress('10.0.0.6')), isFalse);
      expect(RedIp.leer('no-es-ip'), isNull);
      expect(RedIp.leer('10.0.0.0/40'), isNull);
      expect(leerRedes(['10.0.0.0/8', 'basura']).length, 1);
    });

    test('PROXIES_CONFIANZA: por defecto, lista propia o "ninguno"', () {
      expect(Configuracion.desdeEntorno({}).proxiesConfianza, Configuracion.proxiesPorDefecto);
      expect(Configuracion.desdeEntorno({'PROXIES_CONFIANZA': '10.0.0.2, 10.1.0.0/16'}).proxiesConfianza, [
        '10.0.0.2',
        '10.1.0.0/16',
      ]);
      expect(Configuracion.desdeEntorno({'PROXIES_CONFIANZA': 'ninguno'}).proxiesConfianza, isEmpty);
    });
  });

  test('el limitador no recuerda más claves que su tope', () {
    final limitador = LimitadorIntentos(maximo: 3, ventana: const Duration(minutes: 15), maxClaves: 100);
    for (var i = 0; i < 1000; i++) {
      limitador.registrarFallo('198.51.100.$i');
    }
    expect(limitador.clavesRecordadas, lessThanOrEqualTo(100));
  });

  group('Intentos de contraseña con IP falsa', () {
    late Almacen almacen;
    late HttpServer servidor;
    late Uri base;
    final huella = base64.encode(List.filled(32, 7));
    final huellaMala = base64.encode(List.filled(32, 8));

    Future<void> arrancar(List<String> proxies) async {
      almacen = Almacen.enMemoria();
      final config = Configuracion(
        direccion: '127.0.0.1',
        puerto: 0,
        intentosSesionPermitidos: 3,
        proxiesConfianza: proxies,
      );
      servidor = await servir(config, almacen, salida: StringBuffer());
      base = Uri.parse('http://127.0.0.1:${servidor.port}');
      final r = await http.post(
        base.resolve('/v2/usuarios'),
        body: jsonEncode({
          'invitacion': almacen.crearInvitacion(),
          'nombre': 'ana',
          'kdf': {'algoritmo': 'argon2id', 'sal': 'c2Fs'},
          'huellaAcceso': huella,
          'clavePublica': base64.encode([1]),
          'clavePrivadaCifrada': base64.encode([2]),
          'dispositivo': {'id': 'm', 'nombre': 'm'},
        }),
      );
      expect(r.statusCode, 201, reason: r.body);
    }

    tearDown(() async {
      await servidor.close(force: true);
      almacen.cerrar();
    });

    Future<int> intento(String h, String ip) async => (await http.post(
      base.resolve('/v2/sesion'),
      headers: {'x-real-ip': ip},
      body: jsonEncode({
        'nombre': 'ana',
        'huellaAcceso': h,
        'dispositivo': {'id': 'x', 'nombre': 'x'},
      }),
    )).statusCode;

    test('sin proxy de confianza, cambiar X-Real-IP en cada intento no evita el bloqueo', () async {
      await arrancar(const []);
      for (var i = 0; i < 3; i++) {
        expect(await intento(huellaMala, '203.0.113.$i'), 401);
      }
      expect(await intento(huella, '203.0.113.99'), 429);
    });

    test('desde un proxy de confianza, muchas IPs contra la misma cuenta acaban bloqueadas', () async {
      await arrancar(Configuracion.proxiesPorDefecto);
      // 3 por IP x 3 = 9 fallos permitidos por cuenta
      for (var i = 0; i < 9; i++) {
        expect(await intento(huellaMala, '203.0.113.$i'), 401);
      }
      expect(await intento(huella, '198.51.100.1'), 429);
    });

    test('desde un proxy de confianza, la IP de la cabecera sí se respeta', () async {
      await arrancar(Configuracion.proxiesPorDefecto);
      for (var i = 0; i < 3; i++) {
        expect(await intento(huellaMala, '203.0.113.1'), 401);
      }
      expect(await intento(huella, '203.0.113.1'), 429);
      expect(await intento(huella, '203.0.113.2'), 200, reason: 'Otra IP con la contraseña buena entra');
    });
  });
}
