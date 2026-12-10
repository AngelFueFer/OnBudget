import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha256;
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart' show SqliteException;

import 'almacen.dart';
import 'configuracion.dart';
import 'ip_cliente.dart';
import 'limitador.dart';
import 'panel/panel.dart';
import 'seguridad.dart';

// Errores de la API: siempre {"error": "<código>"} para que la app los traduzca a sus 4 idiomas
class ErrorApi implements Exception {
  final int estado;
  final String codigo;
  const ErrorApi(this.estado, this.codigo);
}

const _json = {'content-type': 'application/json; charset=utf-8'};
const _contextoDispositivo = 'onbudget.dispositivo';
const _longitudSalAcceso = 16;
const _minBytesHuella = 32;
const _maxBytesClave = 4096;
const _secretoKdfFalso = 'kdf_falso';

Response _respuesta(Object cuerpo, {int estado = 200}) => Response(estado, body: jsonEncode(cuerpo), headers: _json);

// API HTTP del servidor (v2: usuarios y bóvedas compartidas con permisos).
// Solo ve bloques cifrados: no puede leer importes, conceptos ni nombres de bóveda.
// Lo que sí hace cumplir es quién puede leer y quién puede escribir en cada bóveda.
class ApiServidor {
  final Almacen almacen;
  final Configuracion config;
  final LimitadorIntentos _limitador;
  // Segundo límite por nombre de usuario: frena a quien prueba contraseñas de una cuenta desde muchas IPs.
  // Más holgado que el de IP para que un extraño no bloquee fácilmente al dueño de la cuenta.
  final LimitadorIntentos _limitadorUsuarios;
  final List<RedIp> _proxies;
  // Cabecera con la IP real del cliente cuando hay un proxy delante (Nginx, Caddy, Tailscale)
  final String cabeceraIp;
  // Panel web /admin. Sin ADMIN_TOKEN solo informa de que está desactivado.
  final PanelAdmin panel;

  ApiServidor(this.almacen, this.config, {this.cabeceraIp = 'x-real-ip', DateTime Function()? ahora})
    : _limitador = LimitadorIntentos(
        maximo: config.intentosSesionPermitidos,
        ventana: config.ventanaIntentosSesion,
        ahora: ahora,
      ),
      _limitadorUsuarios = LimitadorIntentos(
        maximo: config.intentosSesionPermitidos * 3,
        ventana: config.ventanaIntentosSesion,
        ahora: ahora,
      ),
      _proxies = leerRedes(config.proxiesConfianza),
      panel = PanelAdmin(almacen, config, cabeceraIp: cabeceraIp, ahora: ahora);

  Handler get handler {
    final publico = Router()
      ..get('/salud', _salud)
      ..post('/v2/usuarios', _registrar)
      ..get('/v2/usuarios/<nombre>/kdf', _kdf)
      ..post('/v2/sesion', _abrirSesion);

    final privado = Router()
      ..delete('/v2/sesion', _cerrarSesion)
      ..get('/v2/yo', _yo)
      ..delete('/v2/yo', _borrarCuenta)
      ..get('/v2/usuarios/<nombre>/clave-publica', _clavePublica)
      ..get('/v2/dispositivos', _listarDispositivos)
      ..delete('/v2/dispositivos/<id>', _revocarDispositivo)
      ..get('/v2/bovedas', _listarBovedas)
      ..post('/v2/bovedas', _crearBoveda)
      ..delete('/v2/bovedas/<boveda>', _borrarBoveda)
      ..get('/v2/bovedas/<boveda>/miembros', _listarMiembros)
      ..put('/v2/bovedas/<boveda>/miembros/<nombre>', _guardarMiembro)
      ..delete('/v2/bovedas/<boveda>/miembros/<nombre>', _quitarMiembro)
      ..post('/v2/bovedas/<boveda>/cambios', _subirCambios)
      ..get('/v2/bovedas/<boveda>/cambios', _bajarCambios)
      ..get('/v2/bovedas/<boveda>/instantanea', _bajarInstantanea)
      ..put('/v2/bovedas/<boveda>/instantanea', _subirInstantanea)
      ..put('/v2/bovedas/<boveda>/clave', _rotarClave)
      ..get('/v2/bovedas/<boveda>/periodos', _listarPeriodos);

    final conSesion = const Pipeline().addMiddleware(_exigirSesion()).addHandler(privado.call);
    final api = Cascade(statusCodes: [404, 405]).add(publico.call).add(conSesion).handler;
    final panelHandler = panel.handler;

    return const Pipeline().addMiddleware(_cabecerasSeguridad()).addMiddleware(_gestionarErrores()).addHandler((r) {
      // El panel web vive bajo /admin; el resto es la API de la app
      final ruta = r.url.path;
      if (ruta == 'admin' || ruta.startsWith('admin/')) return panelHandler(r);
      return api(r);
    });
  }

  // --- Middleware ---

  Middleware _gestionarErrores() =>
      (inner) => (request) async {
        try {
          return await inner(request);
        } on ErrorApi catch (e) {
          return _respuesta({'error': e.codigo}, estado: e.estado);
        } on FormatException {
          return _respuesta({'error': 'peticion_invalida'}, estado: 400);
        }
      };

  Middleware _cabecerasSeguridad() =>
      (inner) => (request) async {
        final r = await inner(request);
        return r.change(
          headers: {
            if (!r.headers.containsKey('cache-control')) 'cache-control': 'no-store',
            'x-content-type-options': 'nosniff',
            'referrer-policy': 'no-referrer',
          },
        );
      };

  Middleware _exigirSesion() =>
      (inner) => (request) async {
        final cabecera = request.headers['authorization'] ?? '';
        if (!cabecera.startsWith('Bearer ')) {
          // Rutas que no existen ni en pública ni en privada siguen siendo 404
          if (!request.url.path.startsWith('v2/')) return Response.notFound(null);
          throw const ErrorApi(401, 'sin_sesion');
        }
        final dispositivo = almacen.dispositivoPorToken(
          cabecera.substring(7).trim(),
          caducidad: config.caducidadSesion,
        );
        if (dispositivo == null) throw const ErrorApi(401, 'sesion_invalida');
        return inner(request.change(context: {_contextoDispositivo: dispositivo}));
      };

  Dispositivo _dispositivo(Request r) => r.context[_contextoDispositivo] as Dispositivo;

  // Comprueba que quien llama es miembro de la bóveda con permiso suficiente.
  // A quien no es miembro se le dice que no existe, para no revelar qué bóvedas hay.
  Miembro _exigirMiembro(Request r, String boveda, {bool escribir = false, bool propietario = false}) {
    final m = almacen.miembro(boveda, _dispositivo(r).usuario);
    if (m == null) throw const ErrorApi(404, 'boveda_no_existe');
    if (propietario && !m.rol.esPropietario) throw const ErrorApi(403, 'solo_propietario');
    if (escribir && !m.rol.puedeEscribir) throw const ErrorApi(403, 'solo_lectura');
    return m;
  }

  String _ip(Request r) => ipCliente(r, cabecera: cabeceraIp, proxies: _proxies);

  // Lee el cuerpo JSON sin pasar del tamaño máximo (no se confía en content-length)
  Future<Map<String, Object?>> _leerJson(Request r) async {
    final bytes = BytesBuilder(copy: false);
    await for (final trozo in r.read()) {
      bytes.add(trozo);
      if (bytes.length > config.maxBytesCuerpo) throw const ErrorApi(413, 'demasiado_grande');
    }
    final valor = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (valor is! Map) throw const ErrorApi(400, 'peticion_invalida');
    return valor.cast<String, Object?>();
  }

  static String _texto(Map<String, Object?> m, String clave, {int max = 200}) {
    final v = m[clave];
    if (v is! String || v.trim().isEmpty || v.length > max) throw ErrorApi(400, 'falta_$clave');
    return v.trim();
  }

  static Uint8List _binario(Map<String, Object?> m, String clave, {int max = _maxBytesClave}) {
    final v = m[clave];
    if (v is! String) throw ErrorApi(400, 'falta_$clave');
    final Uint8List datos;
    try {
      datos = base64.decode(v);
    } on FormatException {
      throw ErrorApi(400, 'falta_$clave');
    }
    if (datos.isEmpty || datos.length > max) throw ErrorApi(400, 'falta_$clave');
    return datos;
  }

  static ({String id, String nombre}) _datosDispositivo(Map<String, Object?> m) {
    final d = m['dispositivo'];
    if (d is! Map) throw const ErrorApi(400, 'falta_dispositivo');
    final mapa = d.cast<String, Object?>();
    return (id: _texto(mapa, 'id', max: 64), nombre: _texto(mapa, 'nombre', max: 80));
  }

  bool _huellaCorrecta(Usuario u, List<int> huella) => igualesSeguro(hashConSal(u.salAcceso, huella), u.hashAcceso);

  Map<String, Object?> _datosSesion(Usuario u, String token) => {
    'token': token,
    'usuario': u.nombre,
    'kdf': u.kdf,
    'clavePublica': base64.encode(u.clavePublica),
    'clavePrivadaCifrada': base64.encode(u.clavePrivadaCifrada),
  };

  // --- Rutas públicas ---

  Response _salud(Request r) =>
      _respuesta({'estado': 'ok', 'version': Configuracion.versionServidor, 'api': Configuracion.versionApi});

  // Registro: exige un código de invitación de un solo uso creado por el administrador
  Future<Response> _registrar(Request r) async {
    final cuerpo = await _leerJson(r);
    final invitacion = _texto(cuerpo, 'invitacion', max: 40);
    final nombre = Almacen.normalizarNombre(_texto(cuerpo, 'nombre', max: 32));
    if (!Almacen.nombreValido(nombre)) throw const ErrorApi(400, 'nombre_invalido');
    final kdf = cuerpo['kdf'];
    if (kdf is! Map || kdf.isEmpty) throw const ErrorApi(400, 'falta_kdf');
    final huella = _binario(cuerpo, 'huellaAcceso');
    if (huella.length < _minBytesHuella) throw const ErrorApi(400, 'falta_huellaAcceso');
    final publica = _binario(cuerpo, 'clavePublica');
    final privada = _binario(cuerpo, 'clavePrivadaCifrada');
    final disp = _datosDispositivo(cuerpo);

    final ip = _ip(r);
    if (_limitador.bloqueado(ip)) throw const ErrorApi(429, 'demasiados_intentos');
    final sal = bytesAleatorios(_longitudSalAcceso);
    final Usuario? u;
    try {
      u = almacen.registrarUsuario(
        invitacion: invitacion,
        nombre: nombre,
        kdf: kdf.cast<String, Object?>(),
        salAcceso: sal,
        hashAcceso: hashConSal(sal, huella),
        clavePublica: publica,
        clavePrivadaCifrada: privada,
      );
    } on SqliteException {
      // Nombre repetido: la invitación no se gasta (la transacción se deshace).
      // Solo llega aquí quien tiene una invitación válida, así que no revela usuarios a extraños.
      throw const ErrorApi(409, 'nombre_en_uso');
    }
    if (u == null) {
      _limitador.registrarFallo(ip);
      throw const ErrorApi(403, 'invitacion_invalida');
    }
    final token = almacen.abrirSesion(u.id, disp.id, disp.nombre);
    return _respuesta(_datosSesion(u, token), estado: 201);
  }

  // Parámetros para que la app derive la clave antes de iniciar sesión (como el "prelogin" de Bitwarden).
  // Para un nombre que no existe se devuelven parámetros falsos pero estables, para no revelar quién tiene cuenta.
  Response _kdf(Request r, String nombre) {
    final u = almacen.usuarioPorNombre(Uri.decodeComponent(nombre));
    if (u != null) return _respuesta({'kdf': u.kdf});
    // HMAC con un secreto aleatorio del propio servidor: desde fuera no se puede calcular la sal falsa
    // y compararla con la de verdad para saber si un nombre tiene cuenta.
    final sal = Hmac(
      sha256,
      almacen.secreto(_secretoKdfFalso),
    ).convert(utf8.encode(Almacen.normalizarNombre(Uri.decodeComponent(nombre)))).bytes.sublist(0, 16);
    return _respuesta({
      'kdf': {
        'algoritmo': 'argon2id',
        'memoriaKiB': 65536,
        'iteraciones': 3,
        'paralelismo': 1,
        'sal': base64.encode(sal),
      },
    });
  }

  Future<Response> _abrirSesion(Request r) async {
    final cuerpo = await _leerJson(r);
    final nombre = _texto(cuerpo, 'nombre', max: 32);
    final huella = _binario(cuerpo, 'huellaAcceso');
    final disp = _datosDispositivo(cuerpo);

    final ip = _ip(r);
    final cuenta = Almacen.normalizarNombre(nombre);
    if (_limitador.bloqueado(ip) || _limitadorUsuarios.bloqueado(cuenta)) {
      throw const ErrorApi(429, 'demasiados_intentos');
    }
    final u = almacen.usuarioPorNombre(nombre);
    // Mismo error si el usuario no existe, está desactivado o la contraseña es incorrecta: no se revela cuál falla
    if (u == null || u.desactivado || !_huellaCorrecta(u, huella)) {
      _limitador.registrarFallo(ip);
      _limitadorUsuarios.registrarFallo(cuenta);
      throw const ErrorApi(401, 'credenciales_incorrectas');
    }
    _limitador.limpiar(ip);
    _limitadorUsuarios.limpiar(cuenta);
    return _respuesta(_datosSesion(u, almacen.abrirSesion(u.id, disp.id, disp.nombre)));
  }

  // --- Cuenta y dispositivos ---

  Response _cerrarSesion(Request r) {
    final d = _dispositivo(r);
    almacen.revocarDispositivo(d.usuario, d.id);
    return Response(204);
  }

  Response _yo(Request r) {
    final d = _dispositivo(r);
    final u = almacen.usuario(d.usuario)!;
    return _respuesta({'usuario': u.nombre, 'dispositivo': d.id, 'creado': u.creado.toIso8601String()});
  }

  // Borrar la cuenta desde la app (exigido por Apple). Pide de nuevo la contraseña.
  // También borra las bóvedas de las que era el único propietario.
  Future<Response> _borrarCuenta(Request r) async {
    final u = almacen.usuario(_dispositivo(r).usuario)!;
    if (!_huellaCorrecta(u, _binario(await _leerJson(r), 'huellaAcceso'))) {
      throw const ErrorApi(401, 'credenciales_incorrectas');
    }
    almacen.borrarUsuario(u.id);
    return Response(204);
  }

  // Clave pública de otro usuario, para compartirle la clave de una bóveda
  Response _clavePublica(Request r, String nombre) {
    final u = almacen.usuarioPorNombre(Uri.decodeComponent(nombre));
    if (u == null || u.desactivado) throw const ErrorApi(404, 'usuario_no_existe');
    return _respuesta({'usuario': u.nombre, 'clavePublica': base64.encode(u.clavePublica)});
  }

  Response _listarDispositivos(Request r) {
    final d = _dispositivo(r);
    return _respuesta({
      'actual': d.id,
      'dispositivos': almacen.dispositivos(d.usuario).map((x) => x.toJson()).toList(),
    });
  }

  Response _revocarDispositivo(Request r, String id) {
    if (!almacen.revocarDispositivo(_dispositivo(r).usuario, Uri.decodeComponent(id))) {
      throw const ErrorApi(404, 'dispositivo_no_existe');
    }
    return Response(204);
  }

  // --- Bóvedas y miembros ---

  Response _listarBovedas(Request r) => _respuesta({
    'bovedas': almacen
        .bovedasDe(_dispositivo(r).usuario)
        .map(
          (x) => {
            'id': x.boveda.id,
            'nombreCifrado': base64.encode(x.boveda.nombreCifrado),
            'rol': x.miembro.rol.name,
            'claveBovedaCifrada': base64.encode(x.miembro.claveBovedaCifrada),
            'generacionClave': x.boveda.generacionClave,
            'creada': x.boveda.creada.toIso8601String(),
          },
        )
        .toList(),
  });

  Future<Response> _crearBoveda(Request r) async {
    final cuerpo = await _leerJson(r);
    final b = almacen.crearBoveda(
      _dispositivo(r).usuario,
      _binario(cuerpo, 'nombreCifrado'),
      _binario(cuerpo, 'claveBovedaCifrada'),
    );
    return _respuesta({'id': b.id, 'rol': Rol.propietario.name, 'generacionClave': b.generacionClave}, estado: 201);
  }

  // Pide de nuevo la contraseña del propietario
  Future<Response> _borrarBoveda(Request r, String boveda) async {
    _exigirMiembro(r, boveda, propietario: true);
    final u = almacen.usuario(_dispositivo(r).usuario)!;
    if (!_huellaCorrecta(u, _binario(await _leerJson(r), 'huellaAcceso'))) {
      throw const ErrorApi(401, 'credenciales_incorrectas');
    }
    almacen.borrarBoveda(boveda);
    return Response(204);
  }

  Response _listarMiembros(Request r, String boveda) {
    _exigirMiembro(r, boveda);
    return _respuesta({'miembros': almacen.miembros(boveda).map((m) => m.toJson()).toList()});
  }

  // Añade un miembro o le cambia el rol (solo propietarios). Al añadirlo hay que enviar la clave
  // de la bóveda cifrada con la clave pública de ese usuario.
  Future<Response> _guardarMiembro(Request r, String boveda, String nombre) async {
    _exigirMiembro(r, boveda, propietario: true);
    final cuerpo = await _leerJson(r);
    final rol = Rol.leer(cuerpo['rol']);
    if (rol == null) throw const ErrorApi(400, 'rol_invalido');
    final u = almacen.usuarioPorNombre(Uri.decodeComponent(nombre));
    if (u == null || u.desactivado) throw const ErrorApi(404, 'usuario_no_existe');
    final clave = cuerpo.containsKey('claveBovedaCifrada') ? _binario(cuerpo, 'claveBovedaCifrada') : null;
    if (clave == null && almacen.miembro(boveda, u.id) == null) throw const ErrorApi(400, 'falta_claveBovedaCifrada');
    if (!almacen.guardarMiembro(boveda, u.id, rol, clave)) throw const ErrorApi(409, 'ultimo_propietario');
    return Response(204);
  }

  // Un propietario puede quitar a cualquiera; cualquier miembro puede salirse
  Response _quitarMiembro(Request r, String boveda, String nombre) {
    final yo = _exigirMiembro(r, boveda);
    final u = almacen.usuarioPorNombre(Uri.decodeComponent(nombre));
    if (u == null || almacen.miembro(boveda, u.id) == null) throw const ErrorApi(404, 'usuario_no_existe');
    if (u.id != yo.usuario && !yo.rol.esPropietario) throw const ErrorApi(403, 'solo_propietario');
    if (!almacen.quitarMiembro(boveda, u.id)) throw const ErrorApi(409, 'ultimo_propietario');
    return Response(204);
  }

  // --- Cambios e instantáneas ---

  // Si la app dice con qué generación de clave cifró y ya no es la actual, se rechaza:
  // tiene que bajar la clave nueva y volver a cifrar antes de subir.
  void _comprobarGeneracion(String boveda, Map<String, Object?> cuerpo) {
    final g = cuerpo['generacionClave'];
    if (g == null) return;
    if (g is! int) throw const ErrorApi(400, 'falta_generacionClave');
    if (g != almacen.boveda(boveda)!.generacionClave) throw const ErrorApi(409, 'clave_rotada');
  }

  Future<Response> _subirCambios(Request r, String boveda) async {
    _exigirMiembro(r, boveda, escribir: true);
    final d = _dispositivo(r);
    final cuerpo = await _leerJson(r);
    _comprobarGeneracion(boveda, cuerpo);
    final lista = cuerpo['cambios'];
    if (lista is! List || lista.isEmpty) throw const ErrorApi(400, 'falta_cambios');
    if (lista.length > config.maxCambiosPorEnvio) throw const ErrorApi(413, 'demasiados_cambios');
    // Cada cambio es el paquete en base64 (va a «fijos») o {"periodo": "AAAA-MM", "datos": "..."}
    final paquetes = <({String periodo, Uint8List datos})>[];
    for (final c in lista) {
      final String texto;
      var periodo = periodoFijo;
      if (c is String) {
        texto = c;
      } else if (c is Map && c['datos'] is String) {
        texto = c['datos'] as String;
        final p = c['periodo'] ?? periodoFijo;
        if (p is! String || !periodoValido(p)) throw const ErrorApi(400, 'periodo_invalido');
        periodo = p;
      } else {
        throw const ErrorApi(400, 'falta_cambios');
      }
      final datos = base64.decode(texto);
      if (datos.isEmpty || datos.length > config.maxBytesCambio) throw const ErrorApi(413, 'cambio_demasiado_grande');
      paquetes.add((periodo: periodo, datos: datos));
    }
    final secuencias = almacen.guardarCambios(boveda, d.usuario, d.id, paquetes);
    return _respuesta({'secuencias': secuencias, 'ultima': secuencias.last});
  }

  Response _bajarCambios(Request r, String boveda) {
    _exigirMiembro(r, boveda);
    final desde = int.tryParse(r.url.queryParameters['desde'] ?? '0') ?? -1;
    if (desde < 0) throw const ErrorApi(400, 'desde_invalido');
    final pedido = int.tryParse(r.url.queryParameters['limite'] ?? '') ?? config.maxCambiosPorDescarga;
    final limite = pedido.clamp(1, config.maxCambiosPorDescarga);
    final periodos = _periodosPedidos(r);

    // Si lo que falta de alguno de esos meses ya se compactó en su instantánea, la app debe descargarla primero
    final necesarias = [
      for (final p in almacen.periodos(boveda))
        if ((periodos == null || periodos.contains(p.periodo)) && (p.hastaInstantanea ?? 0) > desde) p.periodo,
    ];
    if (necesarias.isNotEmpty) {
      return _respuesta({'error': 'instantanea_necesaria', 'periodos': necesarias}, estado: 409);
    }
    final cambios = almacen.cambiosDesde(boveda, desde, limite + 1, periodos: periodos);
    final hayMas = cambios.length > limite;
    final pagina = hayMas ? cambios.sublist(0, limite) : cambios;
    return _respuesta({
      'cambios': pagina.map((c) => c.toJson()).toList(),
      'ultima': almacen.ultimaSecuencia(boveda),
      'hayMas': hayMas,
    });
  }

  // ?periodos=2026-11,2026-12,fijos (sin el parámetro: todos)
  static List<String>? _periodosPedidos(Request r) {
    final texto = r.url.queryParameters['periodos'];
    if (texto == null) return null;
    final lista = [
      for (final p in texto.split(','))
        if (p.trim().isNotEmpty) p.trim(),
    ];
    if (lista.isEmpty || lista.length > 120 || !lista.every(periodoValido)) {
      throw const ErrorApi(400, 'periodo_invalido');
    }
    return lista;
  }

  static String _periodo(Request r) {
    final p = r.url.queryParameters['periodo'] ?? periodoFijo;
    if (!periodoValido(p)) throw const ErrorApi(400, 'periodo_invalido');
    return p;
  }

  Response _listarPeriodos(Request r, String boveda) {
    _exigirMiembro(r, boveda);
    return _respuesta({
      'ultima': almacen.ultimaSecuencia(boveda),
      'periodos': [
        for (final p in almacen.periodos(boveda))
          {'periodo': p.periodo, 'cambios': p.cambios, 'instantanea': p.hastaInstantanea},
      ],
    });
  }

  Response _bajarInstantanea(Request r, String boveda) {
    _exigirMiembro(r, boveda);
    final inst = almacen.instantanea(boveda, periodo: _periodo(r));
    if (inst == null) throw const ErrorApi(404, 'sin_instantanea');
    return _respuesta({
      'periodo': inst.periodo,
      'hasta': inst.hasta,
      'generacionClave': almacen.boveda(boveda)!.generacionClave,
      'dispositivo': inst.dispositivo,
      'datos': base64.encode(inst.datos),
      'fecha': inst.fecha.toIso8601String(),
    });
  }

  Future<Response> _subirInstantanea(Request r, String boveda) async {
    _exigirMiembro(r, boveda, escribir: true);
    final cuerpo = await _leerJson(r);
    _comprobarGeneracion(boveda, cuerpo);
    final hasta = cuerpo['hasta'];
    if (hasta is! int || hasta < 0 || hasta > almacen.ultimaSecuencia(boveda)) {
      throw const ErrorApi(400, 'hasta_invalido');
    }
    final periodo = _periodo(r);
    final actual = almacen.instantanea(boveda, periodo: periodo);
    // Nunca se retrocede: una instantánea más antigua que la guardada perdería cambios
    if (actual != null && hasta < actual.hasta) throw const ErrorApi(409, 'instantanea_antigua');
    almacen.guardarInstantanea(
      boveda,
      _dispositivo(r).id,
      hasta,
      _binario(cuerpo, 'datos', max: config.maxBytesCuerpo),
      periodo: periodo,
    );
    return Response(204);
  }

  // Cambia la clave de la bóveda (solo propietarios). La app genera una clave nueva, la cifra para cada miembro
  // que se queda y sube una instantánea completa cifrada con ella. Se usa al quitar a alguien.
  Future<Response> _rotarClave(Request r, String boveda) async {
    _exigirMiembro(r, boveda, propietario: true);
    final cuerpo = await _leerJson(r);
    final generacion = cuerpo['generacionActual'];
    final hasta = cuerpo['hasta'];
    final claves = cuerpo['claves'];
    if (generacion is! int) throw const ErrorApi(400, 'falta_generacionActual');
    if (hasta is! int || hasta < 0) throw const ErrorApi(400, 'hasta_invalido');
    if (claves is! Map || claves.isEmpty) throw const ErrorApi(400, 'falta_claves');
    final porUsuario = <String, Uint8List>{};
    for (final e in claves.entries) {
      final u = almacen.usuarioPorNombre('${e.key}');
      if (u == null) throw const ErrorApi(400, 'claves_incompletas');
      porUsuario[u.id] = _binario({'clave': e.value}, 'clave');
    }
    final error = almacen.rotarClave(
      boveda,
      generacionActual: generacion,
      clavesPorUsuario: porUsuario,
      dispositivo: _dispositivo(r).id,
      hasta: hasta,
      instantaneas: _instantaneasRotacion(cuerpo),
    );
    if (error != null) throw ErrorApi(error == 'cambios_nuevos' || error == 'clave_rotada' ? 409 : 400, error);
    return _respuesta({'generacionClave': almacen.boveda(boveda)!.generacionClave});
  }

  // {"instantaneas": {"fijos": "...", "2026-12": "..."}}; "datos" suelto equivale a solo «fijos»
  Map<String, Uint8List> _instantaneasRotacion(Map<String, Object?> cuerpo) {
    final mapa = cuerpo['instantaneas'];
    if (mapa == null) return {periodoFijo: _binario(cuerpo, 'datos', max: config.maxBytesCuerpo)};
    if (mapa is! Map || mapa.isEmpty) throw const ErrorApi(400, 'falta_instantaneas');
    return {
      for (final e in mapa.entries) '${e.key}': _binario({'datos': e.value}, 'datos', max: config.maxBytesCuerpo),
    };
  }
}
