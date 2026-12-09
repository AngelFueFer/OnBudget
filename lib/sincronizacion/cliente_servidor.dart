import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/constants/app_strings.dart';

// Error de la API del servidor propio. [codigo] es el que devuelve el servidor ({"error": "..."})
// o uno propio de la app para fallos de red; la interfaz lo traduce.
class ErrorServidor implements Exception {
  static const String sinConexion = 'sin_conexion';
  static const String respuestaInvalida = 'respuesta_invalida';
  // Códigos del servidor que la app trata de forma especial
  static const String credencialesIncorrectas = 'credenciales_incorrectas';
  static const String sesionInvalida = 'sesion_invalida';
  static const String sinSesion = 'sin_sesion';
  static const String instantaneaNecesaria = 'instantanea_necesaria';
  static const String sinInstantanea = 'sin_instantanea';
  static const String claveRotada = 'clave_rotada';
  static const String cambiosNuevos = 'cambios_nuevos';
  static const String bovedaNoExiste = 'boveda_no_existe';
  static const String invitacionInvalida = 'invitacion_invalida';
  static const String nombreEnUso = 'nombre_en_uso';
  static const String nombreInvalido = 'nombre_invalido';
  static const String demasiadosIntentos = 'demasiados_intentos';
  static const String usuarioNoExiste = 'usuario_no_existe';
  static const String soloPropietario = 'solo_propietario';
  static const String ultimoPropietario = 'ultimo_propietario';

  final int estado;
  final String codigo;
  // Con instantanea_necesaria: los meses cuya instantánea hay que bajar antes
  final List<String> periodos;
  const ErrorServidor(this.estado, this.codigo, [this.periodos = const []]);

  bool get sesionCaducada => codigo == sesionInvalida || codigo == sinSesion;

  @override
  String toString() => 'ErrorServidor($estado, $codigo)';
}

// Bóveda tal como la devuelve el servidor (todo lo legible va cifrado)
class BovedaRemota {
  final String id;
  final List<int> nombreCifrado;
  final String rol;
  final List<int> claveBovedaCifrada;
  final int generacionClave;

  const BovedaRemota(this.id, this.nombreCifrado, this.rol, this.claveBovedaCifrada, this.generacionClave);
}

// Llamadas HTTP a la API v2 del servidor propio. No sabe nada de cifrado: recibe y devuelve bytes.
// El cliente HTTP es sustituible para los tests.
class ClienteServidor {
  final String url;
  final http.Client _http;
  String? token;

  ClienteServidor(this.url, {http.Client? cliente, this.token}) : _http = cliente ?? http.Client();

  void cerrar() => _http.close();

  Future<Map<String, Object?>> _pedir(String metodo, String ruta, {Object? cuerpo, bool conSesion = true}) async {
    final peticion = http.Request(metodo, Uri.parse('$url$ruta'));
    peticion.headers['accept'] = 'application/json';
    if (cuerpo != null) {
      peticion.headers['content-type'] = 'application/json';
      peticion.body = jsonEncode(cuerpo);
    }
    if (conSesion && token != null) peticion.headers['authorization'] = 'Bearer $token';
    final http.Response r;
    try {
      r = await http.Response.fromStream(
        await _http.send(peticion).timeout(const Duration(seconds: AppNumbers.segundosEsperaServidor)),
      );
    } on SocketException {
      throw const ErrorServidor(0, ErrorServidor.sinConexion);
    } on TimeoutException {
      throw const ErrorServidor(0, ErrorServidor.sinConexion);
    } on http.ClientException {
      throw const ErrorServidor(0, ErrorServidor.sinConexion);
    } on HandshakeException {
      throw const ErrorServidor(0, ErrorServidor.sinConexion);
    }
    if (r.statusCode == 204) return const {};
    Object? json;
    try {
      json = jsonDecode(utf8.decode(r.bodyBytes));
    } on FormatException {
      throw ErrorServidor(r.statusCode, ErrorServidor.respuestaInvalida);
    }
    if (json is! Map) throw ErrorServidor(r.statusCode, ErrorServidor.respuestaInvalida);
    final mapa = json.cast<String, Object?>();
    if (r.statusCode >= 400) {
      final codigo = mapa['error'];
      final periodos = mapa['periodos'];
      throw ErrorServidor(
        r.statusCode,
        codigo is String ? codigo : ErrorServidor.respuestaInvalida,
        periodos is List ? periodos.whereType<String>().toList() : const [],
      );
    }
    return mapa;
  }

  static T _campo<T>(Map<String, Object?> m, String clave) {
    final v = m[clave];
    if (v is! T) throw const ErrorServidor(200, ErrorServidor.respuestaInvalida);
    return v;
  }

  static List<int> _bytes(Map<String, Object?> m, String clave) {
    try {
      return base64.decode(_campo<String>(m, clave));
    } on FormatException {
      throw const ErrorServidor(200, ErrorServidor.respuestaInvalida);
    }
  }

  // --- Cuenta ---

  Future<int> versionApi() async => _campo<int>(await _pedir('GET', '/salud', conSesion: false), 'api');

  Future<Map<String, Object?>> parametrosKdf(String usuario) async => _campo<Map>(
    await _pedir('GET', '/v2/usuarios/${Uri.encodeComponent(usuario)}/kdf', conSesion: false),
    'kdf',
  ).cast<String, Object?>();

  // Devuelve la sesión: token, clave pública y privada cifrada del usuario
  Future<({String token, List<int> clavePublica, List<int> clavePrivadaCifrada})> _sesion(
    Map<String, Object?> r,
  ) async {
    token = _campo<String>(r, 'token');
    return (
      token: token!,
      clavePublica: _bytes(r, 'clavePublica'),
      clavePrivadaCifrada: _bytes(r, 'clavePrivadaCifrada'),
    );
  }

  Future<({String token, List<int> clavePublica, List<int> clavePrivadaCifrada})> registrar({
    required String invitacion,
    required String usuario,
    required Map<String, Object?> kdf,
    required List<int> huellaAcceso,
    required List<int> clavePublica,
    required List<int> clavePrivadaCifrada,
    required String idDispositivo,
    required String nombreDispositivo,
  }) async => _sesion(
    await _pedir(
      'POST',
      '/v2/usuarios',
      conSesion: false,
      cuerpo: {
        'invitacion': invitacion,
        'nombre': usuario,
        'kdf': kdf,
        'huellaAcceso': base64.encode(huellaAcceso),
        'clavePublica': base64.encode(clavePublica),
        'clavePrivadaCifrada': base64.encode(clavePrivadaCifrada),
        'dispositivo': {'id': idDispositivo, 'nombre': nombreDispositivo},
      },
    ),
  );

  Future<({String token, List<int> clavePublica, List<int> clavePrivadaCifrada})> iniciarSesion({
    required String usuario,
    required List<int> huellaAcceso,
    required String idDispositivo,
    required String nombreDispositivo,
  }) async => _sesion(
    await _pedir(
      'POST',
      '/v2/sesion',
      conSesion: false,
      cuerpo: {
        'nombre': usuario,
        'huellaAcceso': base64.encode(huellaAcceso),
        'dispositivo': {'id': idDispositivo, 'nombre': nombreDispositivo},
      },
    ),
  );

  Future<void> cerrarSesion() async {
    await _pedir('DELETE', '/v2/sesion');
    token = null;
  }

  Future<List<int>> clavePublicaDe(String usuario) async =>
      _bytes(await _pedir('GET', '/v2/usuarios/${Uri.encodeComponent(usuario)}/clave-publica'), 'clavePublica');

  // --- Bóvedas y miembros ---

  Future<List<BovedaRemota>> bovedas() async {
    final lista = _campo<List>(await _pedir('GET', '/v2/bovedas'), 'bovedas');
    return [
      for (final b in lista.whereType<Map>())
        BovedaRemota(
          _campo<String>(b.cast(), 'id'),
          _bytes(b.cast(), 'nombreCifrado'),
          _campo<String>(b.cast(), 'rol'),
          _bytes(b.cast(), 'claveBovedaCifrada'),
          (b['generacionClave'] as int?) ?? 1,
        ),
    ];
  }

  Future<String> crearBoveda(List<int> nombreCifrado, List<int> claveBovedaCifrada) async => _campo<String>(
    await _pedir(
      'POST',
      '/v2/bovedas',
      cuerpo: {'nombreCifrado': base64.encode(nombreCifrado), 'claveBovedaCifrada': base64.encode(claveBovedaCifrada)},
    ),
    'id',
  );

  Future<List<({String usuario, String rol})>> miembros(String boveda) async {
    final lista = _campo<List>(await _pedir('GET', '/v2/bovedas/$boveda/miembros'), 'miembros');
    return [
      for (final m in lista.whereType<Map>())
        (usuario: _campo<String>(m.cast(), 'usuario'), rol: _campo<String>(m.cast(), 'rol')),
    ];
  }

  Future<void> guardarMiembro(String boveda, String usuario, String rol, {List<int>? claveBovedaCifrada}) => _pedir(
    'PUT',
    '/v2/bovedas/$boveda/miembros/${Uri.encodeComponent(usuario)}',
    cuerpo: {'rol': rol, if (claveBovedaCifrada != null) 'claveBovedaCifrada': base64.encode(claveBovedaCifrada)},
  );

  Future<void> quitarMiembro(String boveda, String usuario) =>
      _pedir('DELETE', '/v2/bovedas/$boveda/miembros/${Uri.encodeComponent(usuario)}');

  Future<int> rotarClave(
    String boveda, {
    required int generacionActual,
    required Map<String, List<int>> claves,
    required int hasta,
    required Map<String, List<int>> instantaneas,
  }) async => _campo<int>(
    await _pedir(
      'PUT',
      '/v2/bovedas/$boveda/clave',
      cuerpo: {
        'generacionActual': generacionActual,
        'hasta': hasta,
        'claves': claves.map((k, v) => MapEntry(k, base64.encode(v))),
        'instantaneas': instantaneas.map((k, v) => MapEntry(k, base64.encode(v))),
      },
    ),
    'generacionClave',
  );

  // --- Cambios e instantáneas (por mes: 'AAAA-MM' o [AppStrings.periodoFijo]) ---

  static String _consulta(Iterable<String> periodos) => periodos.map(Uri.encodeQueryComponent).join(',');

  Future<int> subirCambios(String boveda, List<({String periodo, List<int> datos})> paquetes, int generacion) async =>
      _campo<int>(
        await _pedir(
          'POST',
          '/v2/bovedas/$boveda/cambios',
          cuerpo: {
            'generacionClave': generacion,
            'cambios': [
              for (final p in paquetes) {'periodo': p.periodo, 'datos': base64.encode(p.datos)},
            ],
          },
        ),
        'ultima',
      );

  // Cambios posteriores a [desde]; con [periodos], solo los de esos meses
  Future<({List<({int secuencia, String periodo, List<int> datos})> cambios, int ultima, bool hayMas})> bajarCambios(
    String boveda,
    int desde, {
    Iterable<String>? periodos,
  }) async {
    final filtro = periodos == null ? '' : '&periodos=${_consulta(periodos)}';
    final r = await _pedir('GET', '/v2/bovedas/$boveda/cambios?desde=$desde$filtro');
    return (
      cambios: [
        for (final c in _campo<List>(r, 'cambios').whereType<Map>())
          (
            secuencia: _campo<int>(c.cast(), 'secuencia'),
            periodo: (c['periodo'] as String?) ?? AppStrings.periodoFijo,
            datos: _bytes(c.cast(), 'datos'),
          ),
      ],
      ultima: _campo<int>(r, 'ultima'),
      hayMas: r['hayMas'] == true,
    );
  }

  // Meses que tienen datos en el servidor
  Future<List<String>> periodos(String boveda) async => [
    for (final p in _campo<List>(await _pedir('GET', '/v2/bovedas/$boveda/periodos'), 'periodos').whereType<Map>())
      _campo<String>(p.cast(), 'periodo'),
  ];

  Future<({int hasta, int generacion, List<int> datos})?> bajarInstantanea(String boveda, String periodo) async {
    try {
      final r = await _pedir('GET', '/v2/bovedas/$boveda/instantanea?periodo=${Uri.encodeQueryComponent(periodo)}');
      return (
        hasta: _campo<int>(r, 'hasta'),
        generacion: (r['generacionClave'] as int?) ?? 1,
        datos: _bytes(r, 'datos'),
      );
    } on ErrorServidor catch (e) {
      if (e.codigo == ErrorServidor.sinInstantanea) return null;
      rethrow;
    }
  }

  Future<void> subirInstantanea(String boveda, String periodo, int hasta, List<int> datos, int generacion) => _pedir(
    'PUT',
    '/v2/bovedas/$boveda/instantanea?periodo=${Uri.encodeQueryComponent(periodo)}',
    cuerpo: {'hasta': hasta, 'generacionClave': generacion, 'datos': base64.encode(datos)},
  );
}
