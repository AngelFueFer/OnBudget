import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:presupuesto_familiar/base_datos/db_helper.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/constants/app_strings.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';
import 'package:presupuesto_familiar/servicios/almacen_secretos.dart';
import 'package:presupuesto_familiar/sincronizacion/ajustes_compartidos.dart';
import 'package:presupuesto_familiar/sincronizacion/cifrado.dart';
import 'package:presupuesto_familiar/sincronizacion/cliente_servidor.dart';
import 'package:presupuesto_familiar/sincronizacion/fusion.dart';
import 'package:presupuesto_familiar/sincronizacion/periodos.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Roles de una bóveda (valores del servidor, nunca se traducen)
class RolBoveda {
  static const String lectura = 'lectura';
  static const String escritura = 'escritura';
  static const String propietario = 'propietario';
  static const List<String> todos = [lectura, escritura, propietario];
}

// Lo que la interfaz necesita saber de la sincronización
class EstadoSincronizacion {
  final bool conectado;
  final bool enCurso;
  final DateTime? ultimaVez;
  final String? error; // Código de ErrorServidor o de ErrorCifrado

  const EstadoSincronizacion({this.conectado = false, this.enCurso = false, this.ultimaVez, this.error});

  EstadoSincronizacion copiar({
    bool? conectado,
    bool? enCurso,
    DateTime? ultimaVez,
    String? error,
    bool sinError = false,
  }) => EstadoSincronizacion(
    conectado: conectado ?? this.conectado,
    enCurso: enCurso ?? this.enCurso,
    ultimaVez: ultimaVez ?? this.ultimaVez,
    error: sinError ? null : (error ?? this.error),
  );
}

// Sesión en el servidor propio: lo público va en SharedPreferences, los secretos en el almacén seguro
class _Sesion {
  final String url;
  final String usuario;
  final String boveda;
  final String token;
  final SecretKey claveBoveda;
  final List<int> clavePrivada;
  final int generacion;

  const _Sesion(this.url, this.usuario, this.boveda, this.token, this.claveBoveda, this.clavePrivada, this.generacion);
}

// Sincronización con el servidor propio del usuario (estilo Vaultwarden), cifrada de extremo a extremo.
// - Sube los cambios locales en paquetes cifrados, cada uno con su mes.
// - Baja solo lo que el móvil guarda: «fijos» (ahorros, inversiones, ajustes) y el periodo en curso y el anterior.
// - Los meses anteriores se piden al servidor cuando el usuario los abre ([cargarPeriodo]).
// Todas las dependencias son sustituibles para los tests.
class ServicioSincronizacion {
  static final ServicioSincronizacion instancia = ServicioSincronizacion();

  final DBHelper db;
  final AlmacenSecretos secretos;
  final CifradoSincronizacion cifrado;
  final http.Client Function() crearClienteHttp;
  final DateTime Function() ahora;

  final ValueNotifier<EstadoSincronizacion> estado = ValueNotifier(const EstadoSincronizacion());
  // Sube cada vez que llegan datos de otro móvil o se limpian meses: las pantallas recargan al verlo
  final ValueNotifier<int> datosCambiados = ValueNotifier(0);

  Future<void>? _enCurso;
  // Meses viejos que el usuario abrió en esta sesión: se siguen sincronizando y no se limpian hasta cerrar la app
  final Set<String> _mesesAbiertos = {};
  // Al entrar en una bóveda que ya existe, los ajustes de este móvil son los de fábrica:
  // primero se bajan los de la familia para no pisarlos con ellos
  bool _bajarAjustesAntes = false;

  ServicioSincronizacion({
    DBHelper? db,
    AlmacenSecretos? secretos,
    CifradoSincronizacion? cifrado,
    http.Client Function()? crearClienteHttp,
    DateTime Function()? ahora,
  }) : db = db ?? DBHelper(),
       secretos = secretos ?? AlmacenSecretosSeguro(),
       cifrado = cifrado ?? CifradoSincronizacion(),
       crearClienteHttp = crearClienteHttp ?? http.Client.new,
       ahora = ahora ?? DateTime.now;

  // --- Sesión ---

  Future<_Sesion?> _leerSesion() async {
    final prefs = await SharedPreferences.getInstance();
    final url = prefs.getString(DBKeys.urlServidor);
    final usuario = prefs.getString(DBKeys.usuarioServidor);
    final boveda = prefs.getString(DBKeys.bovedaServidor);
    final token = await secretos.leer(DBKeys.tokenServidor);
    final clave = await secretos.leer(DBKeys.claveBovedaServidor);
    final privada = await secretos.leer(DBKeys.clavePrivadaServidor);
    if (url == null || usuario == null || boveda == null || token == null || clave == null || privada == null) {
      return null;
    }
    return _Sesion(
      url,
      usuario,
      boveda,
      token,
      cifrado.claveDesdeBytes(base64.decode(clave)),
      base64.decode(privada),
      prefs.getInt(DBKeys.generacionClaveServidor) ?? 1,
    );
  }

  Future<bool> get conectado async => (await _leerSesion()) != null;

  Future<String?> get usuario async => (await SharedPreferences.getInstance()).getString(DBKeys.usuarioServidor);

  // Al arrancar la app: refleja si hay sesión y la fecha de la última sincronización
  Future<void> cargarEstado() async {
    final prefs = await SharedPreferences.getInstance();
    final ultima = DateTime.tryParse(prefs.getString(DBKeys.ultimaSincronizacion) ?? '');
    estado.value = EstadoSincronizacion(conectado: await conectado, ultimaVez: ultima);
  }

  Future<void> _guardarSesion({
    required String url,
    required String usuario,
    required String boveda,
    required String token,
    required List<int> claveBoveda,
    required List<int> clavePrivada,
    required int generacion,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await secretos.guardar(DBKeys.tokenServidor, token);
    await secretos.guardar(DBKeys.claveBovedaServidor, base64.encode(claveBoveda));
    await secretos.guardar(DBKeys.clavePrivadaServidor, base64.encode(clavePrivada));
    await prefs.setString(DBKeys.urlServidor, url);
    await prefs.setString(DBKeys.usuarioServidor, usuario);
    await prefs.setString(DBKeys.bovedaServidor, boveda);
    await prefs.setInt(DBKeys.generacionClaveServidor, generacion);
    await prefs.setInt(DBKeys.ultimaSecuenciaServidor, 0);
    await prefs.setInt(DBKeys.cambiosDesdeInstantanea, 0);
    await prefs.setString(DBKeys.modoAlmacenamiento, AppStrings.almacenamientoServidor);
  }

  String _nombreDispositivo(String id) => '${Platform.operatingSystem} · ${id.substring(0, 4).toUpperCase()}';

  // El mismo id que usa el reloj híbrido de la base de datos
  Future<String> _idDispositivo() => db.idDispositivo();

  // Cuenta nueva con un código de invitación. Crea también la bóveda y sube lo que ya hay en el móvil.
  Future<void> crearCuenta({
    required String url,
    required String invitacion,
    required String usuario,
    required String contrasena,
  }) async {
    final cliente = ClienteServidor(url, cliente: crearClienteHttp());
    try {
      final kdf = ParametrosKdf.nuevos();
      final claves = await cifrado.derivar(contrasena, kdf);
      final par = await cifrado.nuevoParClaves();
      final publica = await cifrado.clavePublica(par);
      final privada = await cifrado.clavePrivada(par);
      final id = await _idDispositivo();
      final sesion = await cliente.registrar(
        invitacion: invitacion,
        usuario: usuario,
        kdf: kdf.toJson(),
        huellaAcceso: claves.huellaAcceso,
        clavePublica: publica,
        clavePrivadaCifrada: await cifrado.cifrar(privada, claves.claveCifrado),
        idDispositivo: id,
        nombreDispositivo: _nombreDispositivo(id),
      );
      final clave = await _crearBoveda(cliente, publica);
      await _guardarSesion(
        url: url,
        usuario: usuario.trim().toLowerCase(),
        boveda: clave.id,
        token: sesion.token,
        claveBoveda: clave.bytes,
        clavePrivada: privada,
        generacion: 1,
      );
    } finally {
      cliente.cerrar();
    }
    await db.marcarTodoPendiente();
    await sincronizar();
  }

  Future<({String id, List<int> bytes})> _crearBoveda(ClienteServidor cliente, List<int> publica) async {
    final clave = await cifrado.nuevaClave();
    final bytes = await clave.extractBytes();
    final id = await cliente.crearBoveda(
      await cifrado.cifrar(utf8.encode(AppStrings.nombreBovedaPorDefecto), clave),
      await cifrado.sellarPara(bytes, publica),
    );
    return (id: id, bytes: bytes);
  }

  // Entrar con una cuenta que ya existe (otro móvil de la familia, o este mismo tras reinstalar)
  Future<void> iniciarSesion({required String url, required String usuario, required String contrasena}) async {
    final cliente = ClienteServidor(url, cliente: crearClienteHttp());
    try {
      final kdf = ParametrosKdf.leer(await cliente.parametrosKdf(usuario));
      if (kdf == null) throw const ErrorServidor(200, ErrorServidor.respuestaInvalida);
      final claves = await cifrado.derivar(contrasena, kdf);
      final id = await _idDispositivo();
      final sesion = await cliente.iniciarSesion(
        usuario: usuario,
        huellaAcceso: claves.huellaAcceso,
        idDispositivo: id,
        nombreDispositivo: _nombreDispositivo(id),
      );
      final privada = await cifrado.descifrar(sesion.clavePrivadaCifrada, claves.claveCifrado);
      final par = await cifrado.parDesdePrivada(privada);
      // La clave pública que guarda el servidor tiene que ser la nuestra; si no, alguien la ha cambiado
      if (!listEquals(await cifrado.clavePublica(par), sesion.clavePublica)) {
        throw const ExcepcionCifrado(ErrorCifrado.datosDanados);
      }
      final bovedas = await cliente.bovedas();
      final ({String id, List<int> bytes, int generacion}) boveda;
      _bajarAjustesAntes = bovedas.isNotEmpty;
      if (bovedas.isEmpty) {
        final nueva = await _crearBoveda(cliente, sesion.clavePublica);
        boveda = (id: nueva.id, bytes: nueva.bytes, generacion: 1);
      } else {
        // La propia antes que una compartida; si hay varias, la más antigua
        final elegida = bovedas.firstWhere((b) => b.rol == RolBoveda.propietario, orElse: () => bovedas.first);
        boveda = (
          id: elegida.id,
          bytes: await cifrado.abrirSobre(elegida.claveBovedaCifrada, par),
          generacion: elegida.generacionClave,
        );
      }
      await _guardarSesion(
        url: url,
        usuario: usuario.trim().toLowerCase(),
        boveda: boveda.id,
        token: sesion.token,
        claveBoveda: boveda.bytes,
        clavePrivada: privada,
        generacion: boveda.generacion,
      );
    } finally {
      cliente.cerrar();
    }
    await db.marcarTodoPendiente();
    await sincronizar();
  }

  // Cierra la sesión de este móvil. Los datos que ya tiene se quedan y la app vuelve al modo local.
  Future<void> cerrarSesion() async {
    final s = await _leerSesion();
    if (s != null) {
      final cliente = ClienteServidor(s.url, cliente: crearClienteHttp(), token: s.token);
      try {
        await cliente.cerrarSesion();
      } on ErrorServidor {
        // Sin conexión o sesión ya caducada: se olvida igualmente en el móvil
      } finally {
        cliente.cerrar();
      }
    }
    for (final clave in [DBKeys.tokenServidor, DBKeys.claveBovedaServidor, DBKeys.clavePrivadaServidor]) {
      await secretos.borrar(clave);
    }
    final prefs = await SharedPreferences.getInstance();
    for (final clave in [
      DBKeys.usuarioServidor,
      DBKeys.bovedaServidor,
      DBKeys.ultimaSecuenciaServidor,
      DBKeys.generacionClaveServidor,
      DBKeys.cambiosDesdeInstantanea,
    ]) {
      await prefs.remove(clave);
    }
    await prefs.setString(DBKeys.modoAlmacenamiento, AppStrings.almacenamientoLocal);
    _mesesAbiertos.clear();
    estado.value = const EstadoSincronizacion();
  }

  // --- Paquetes: filas en JSON, comprimidas y cifradas ---

  static const String _version = 'v';
  static const String _filas = 'filas';
  static const String _tabla = 't';
  static const String _fila = 'f';

  Future<List<int>> _empaquetar(List<({String tabla, Map<String, Object?> fila})> filas, SecretKey clave) async {
    final json = jsonEncode({
      _version: AppNumbers.versionFormatoCifrado,
      _filas: [
        for (final f in filas) {_tabla: f.tabla, _fila: f.fila},
      ],
    });
    return cifrado.cifrar(gzip.encode(utf8.encode(json)), clave);
  }

  Future<List<({String tabla, Map<String, Object?> fila})>> _desempaquetar(List<int> datos, SecretKey clave) async {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(gzip.decode(await cifrado.descifrar(datos, clave))));
    } on FormatException {
      throw const ExcepcionCifrado(ErrorCifrado.datosDanados);
    }
    if (json is! Map || json[_filas] is! List) throw const ExcepcionCifrado(ErrorCifrado.datosDanados);
    return [
      for (final f in json[_filas] as List)
        if (f is Map && f[_tabla] is String && f[_fila] is Map)
          (tabla: f[_tabla] as String, fila: (f[_fila] as Map).cast<String, Object?>()),
    ];
  }

  // Aplica un paquete remoto. Un paquete ilegible (dañado o de una clave antigua) se salta sin romper el resto.
  Future<int> _aplicar(List<int> datos, SecretKey clave) async {
    try {
      final filas = await _desempaquetar(datos, clave);
      for (final f in filas) {
        await db.aplicarFilaRemota(f.tabla, f.fila);
      }
      return filas.length;
    } on ExcepcionCifrado {
      return 0;
    }
  }

  // --- Sincronizar ---

  // Sincroniza ya. Si hay una sincronización en marcha, espera a esa en vez de lanzar otra.
  Future<void> sincronizar() => _enCurso ??= _sincronizar().whenComplete(() => _enCurso = null);

  Future<void> _sincronizar() async {
    final s = await _leerSesion();
    if (s == null) {
      estado.value = const EstadoSincronizacion();
      return;
    }
    estado.value = estado.value.copiar(conectado: true, enCurso: true, sinError: true);
    final cliente = ClienteServidor(s.url, cliente: crearClienteHttp(), token: s.token);
    try {
      final prefs = await SharedPreferences.getInstance();
      var sesion = s;
      if (!_bajarAjustesAntes) await AjustesCompartidos.guardarCambiosLocales(db, prefs);
      try {
        await _subir(cliente, sesion, prefs);
      } on ErrorServidor catch (e) {
        if (e.codigo != ErrorServidor.claveRotada) rethrow;
        // Otro propietario cambió la clave: se baja la nueva y se reintenta
        sesion = await _refrescarClave(cliente, sesion);
        await _subir(cliente, sesion, prefs);
      }
      var aplicadas = await _bajar(cliente, sesion, prefs);
      if (await AjustesCompartidos.aplicarRemotos(db, prefs)) aplicadas++;
      _bajarAjustesAntes = false;
      final desde = inicioCache(ahora(), prefs.getInt(DBKeys.diaCobro) ?? 1);
      aplicadas += await db.purgarAnterioresA(desde, conservar: _mesesAbiertos);
      await _compactarSiToca(cliente, sesion, prefs, desde);
      final fin = ahora();
      await prefs.setString(DBKeys.ultimaSincronizacion, fin.toIso8601String());
      estado.value = EstadoSincronizacion(conectado: true, ultimaVez: fin);
      if (aplicadas > 0) datosCambiados.value++;
    } on ErrorServidor catch (e) {
      estado.value = estado.value.copiar(enCurso: false, error: e.codigo);
    } on ExcepcionCifrado catch (e) {
      estado.value = estado.value.copiar(enCurso: false, error: e.error.name);
    } finally {
      cliente.cerrar();
    }
  }

  Future<void> _subir(ClienteServidor cliente, _Sesion s, SharedPreferences prefs) async {
    final pendientes = await db.obtenerCambiosPendientes();
    if (pendientes.filas.isEmpty) {
      if (pendientes.hastaId > 0) await db.descartarCambiosHasta(pendientes.hastaId);
      return;
    }
    // Una fila puede ir a dos meses (si se le cambió la fecha de mes)
    final porPeriodo = <String, List<({String tabla, Map<String, Object?> fila})>>{};
    for (final f in pendientes.filas) {
      for (final p in f.periodos) {
        (porPeriodo[p] ??= []).add((tabla: f.tabla, fila: f.fila));
      }
    }
    final paquetes = <({String periodo, List<int> datos})>[];
    for (final e in porPeriodo.entries) {
      for (var i = 0; i < e.value.length; i += AppNumbers.filasPorPaquete) {
        final trozo = e.value.sublist(i, (i + AppNumbers.filasPorPaquete).clamp(0, e.value.length));
        paquetes.add((periodo: e.key, datos: await _empaquetar(trozo, s.claveBoveda)));
      }
    }
    for (var i = 0; i < paquetes.length; i += AppNumbers.maxPaquetesPorEnvio) {
      final envio = paquetes.sublist(i, (i + AppNumbers.maxPaquetesPorEnvio).clamp(0, paquetes.length));
      await cliente.subirCambios(s.boveda, envio, s.generacion);
    }
    await db.descartarCambiosHasta(pendientes.hastaId);
    await prefs.setInt(
      DBKeys.cambiosDesdeInstantanea,
      (prefs.getInt(DBKeys.cambiosDesdeInstantanea) ?? 0) + paquetes.length,
    );
  }

  // Baja lo que guarda el móvil desde la última vez. Devuelve cuántas filas aplicó.
  Future<int> _bajar(ClienteServidor cliente, _Sesion s, SharedPreferences prefs) async {
    final periodos = {
      ...periodosEnCache(inicioCache(ahora(), prefs.getInt(DBKeys.diaCobro) ?? 1), ahora()),
      ..._mesesAbiertos,
    };
    final desde = prefs.getInt(DBKeys.ultimaSecuenciaServidor) ?? 0;
    final r = await _bajarPeriodos(cliente, s, periodos, desde);
    await prefs.setInt(DBKeys.ultimaSecuenciaServidor, r.ultima);
    return r.aplicadas;
  }

  // Baja los cambios de [periodos] posteriores a [desde]. Si de algún mes solo queda la instantánea
  // (el servidor compactó su historial), baja esa instantánea y sigue con ese mes desde donde acaba.
  Future<({int ultima, int aplicadas})> _bajarPeriodos(
    ClienteServidor cliente,
    _Sesion s,
    Set<String> periodos,
    int desde,
  ) async {
    var cursor = desde;
    var aplicadas = 0;
    var ultima = desde;
    final pendientes = {...periodos};
    while (pendientes.isNotEmpty) {
      try {
        final r = await cliente.bajarCambios(s.boveda, cursor, periodos: pendientes);
        for (final c in r.cambios) {
          aplicadas += await _aplicar(c.datos, s.claveBoveda);
          cursor = c.secuencia;
        }
        ultima = r.ultima > ultima ? r.ultima : ultima;
        if (!r.hayMas) break;
      } on ErrorServidor catch (e) {
        if (e.codigo != ErrorServidor.instantaneaNecesaria || e.periodos.isEmpty) rethrow;
        for (final p in e.periodos) {
          final inst = await cliente.bajarInstantanea(s.boveda, p);
          pendientes.remove(p);
          if (inst == null) continue;
          aplicadas += await _aplicar(inst.datos, s.claveBoveda);
          final resto = await _bajarPeriodos(cliente, s, {p}, inst.hasta);
          aplicadas += resto.aplicadas;
          ultima = resto.ultima > ultima ? resto.ultima : ultima;
        }
      }
    }
    return (ultima: ultima, aplicadas: aplicadas);
  }

  // Tras muchos cambios sueltos, sube la copia completa de los meses que el móvil tiene enteros
  // para que el servidor descarte el historial. Nunca de un mes que el móvil solo tiene a medias.
  Future<void> _compactarSiToca(ClienteServidor cliente, _Sesion s, SharedPreferences prefs, DateTime desde) async {
    if ((prefs.getInt(DBKeys.cambiosDesdeInstantanea) ?? 0) < AppNumbers.cambiosParaInstantanea) return;
    final hasta = prefs.getInt(DBKeys.ultimaSecuenciaServidor) ?? 0;
    final completos = periodosEnCache(desde, ahora()).where((p) {
      if (p == AppStrings.periodoFijo) return true;
      final partes = p.split('-');
      return !DateTime(int.parse(partes[0]), int.parse(partes[1])).isBefore(desde);
    });
    try {
      for (final p in completos) {
        final filas = await db.filasDePeriodo(p);
        if (filas.isEmpty) continue;
        await cliente.subirInstantanea(s.boveda, p, hasta, await _empaquetar(filas, s.claveBoveda), s.generacion);
      }
      await prefs.setInt(DBKeys.cambiosDesdeInstantanea, 0);
    } on ErrorServidor {
      // Otro móvil subió una más nueva o llegaron cambios: se intentará en la próxima sincronización
    }
  }

  // --- Meses anteriores (bajo demanda, con conexión) ---

  // Meses con datos en el servidor, del más reciente al más antiguo (sin «fijos»)
  Future<List<String>> periodosEnServidor() => _conCliente((c, s) async {
    final lista = await c.periodos(s.boveda);
    return lista.where((p) => p != AppStrings.periodoFijo).toList()..sort((a, b) => b.compareTo(a));
  });

  // Trae un mes anterior al móvil para verlo. Se quitará en la próxima limpieza si no se toca.
  Future<int> cargarPeriodo(String periodo) => _conCliente((c, s) async {
    var aplicadas = 0;
    var desde = 0;
    final inst = await c.bajarInstantanea(s.boveda, periodo);
    if (inst != null) {
      aplicadas += await _aplicar(inst.datos, s.claveBoveda);
      desde = inst.hasta;
    }
    aplicadas += (await _bajarPeriodos(c, s, {periodo}, desde)).aplicadas;
    _mesesAbiertos.add(periodo);
    if (aplicadas > 0) datosCambiados.value++;
    return aplicadas;
  });

  // --- Compartir la bóveda ---

  Future<T> _conCliente<T>(Future<T> Function(ClienteServidor cliente, _Sesion sesion) accion) async {
    final s = await _leerSesion();
    if (s == null) throw const ErrorServidor(401, ErrorServidor.sinSesion);
    final cliente = ClienteServidor(s.url, cliente: crearClienteHttp(), token: s.token);
    try {
      return await accion(cliente, s);
    } finally {
      cliente.cerrar();
    }
  }

  Future<List<({String usuario, String rol})>> miembros() => _conCliente((c, s) => c.miembros(s.boveda));

  // Huella de la clave pública de alguien, para comprobarla en persona antes de compartir
  Future<String> huellaDe(String usuario) =>
      _conCliente((c, s) async => CifradoSincronizacion.huellaClavePublica(await c.clavePublicaDe(usuario)));

  Future<String> miHuella() => _conCliente(
    (c, s) async => CifradoSincronizacion.huellaClavePublica(
      await cifrado.clavePublica(await cifrado.parDesdePrivada(s.clavePrivada)),
    ),
  );

  Future<void> compartir(String usuario, String rol) => _conCliente((c, s) async {
    final publica = await c.clavePublicaDe(usuario);
    final sobre = await cifrado.sellarPara(await s.claveBoveda.extractBytes(), publica);
    await c.guardarMiembro(s.boveda, usuario, rol, claveBovedaCifrada: sobre);
  });

  Future<void> cambiarRol(String usuario, String rol) =>
      _conCliente((c, s) => c.guardarMiembro(s.boveda, usuario, rol));

  // Quita a alguien y cambia la clave de la bóveda, para que no pueda leer nada de lo que venga después
  Future<void> quitarMiembro(String usuario) async {
    await sincronizar(); // que no quede nada propio sin subir con la clave vieja
    await _conCliente((c, s) => c.quitarMiembro(s.boveda, usuario));
    await rotarClave();
  }

  Future<void> rotarClave() => _conCliente((c, s) async {
    for (var intento = 0; intento < 3; intento++) {
      try {
        await _rotar(c, s);
        return;
      } on ErrorServidor catch (e) {
        // Alguien subió algo mientras recifrábamos: se vuelve a empezar con lo nuevo
        if (e.codigo != ErrorServidor.cambiosNuevos) rethrow;
      }
    }
    throw const ErrorServidor(409, ErrorServidor.cambiosNuevos);
  });

  Future<void> _rotar(ClienteServidor c, _Sesion s) async {
    // 1. Todo lo que hay en el servidor, mes a mes, fusionado en memoria
    final periodos = await c.periodos(s.boveda);
    var hasta = 0;
    final porPeriodo = <String, Map<String, ({String tabla, Map<String, Object?> fila})>>{};
    for (final p in periodos) {
      final filas = porPeriodo[p] = {};
      Future<void> anadir(List<int> datos) async {
        for (final f in await _desempaquetar(datos, s.claveBoveda)) {
          final clave = '${f.tabla}/${f.fila[DBKeys.columnUuid]}';
          final previa = filas[clave]?.fila;
          filas[clave] = (tabla: f.tabla, fila: fusionarFila(local: previa, remota: f.fila));
        }
      }

      var desde = 0;
      final inst = await c.bajarInstantanea(s.boveda, p);
      if (inst != null) {
        await anadir(inst.datos);
        desde = inst.hasta;
      }
      while (true) {
        final r = await c.bajarCambios(s.boveda, desde, periodos: [p]);
        for (final cambio in r.cambios) {
          await anadir(cambio.datos);
          desde = cambio.secuencia;
        }
        hasta = r.ultima > hasta ? r.ultima : hasta;
        if (!r.hayMas) break;
      }
    }
    // 2. Clave nueva, recifrado y una copia de la clave para cada miembro que queda
    final nueva = await cifrado.nuevaClave();
    final bytes = await nueva.extractBytes();
    final instantaneas = <String, List<int>>{
      for (final e in porPeriodo.entries) e.key: await _empaquetar(e.value.values.toList(), nueva),
    };
    final claves = <String, List<int>>{};
    for (final m in await c.miembros(s.boveda)) {
      claves[m.usuario] = await cifrado.sellarPara(bytes, await c.clavePublicaDe(m.usuario));
    }
    final generacion = await c.rotarClave(
      s.boveda,
      generacionActual: s.generacion,
      claves: claves,
      hasta: hasta,
      instantaneas: instantaneas,
    );
    await secretos.guardar(DBKeys.claveBovedaServidor, base64.encode(bytes));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(DBKeys.generacionClaveServidor, generacion);
  }

  // Baja la clave nueva de la bóveda tras una rotación hecha desde otro móvil
  Future<_Sesion> _refrescarClave(ClienteServidor c, _Sesion s) async {
    final b = (await c.bovedas()).firstWhere(
      (b) => b.id == s.boveda,
      orElse: () => throw const ErrorServidor(404, ErrorServidor.bovedaNoExiste),
    );
    final par = await cifrado.parDesdePrivada(s.clavePrivada);
    final bytes = await cifrado.abrirSobre(b.claveBovedaCifrada, par);
    await secretos.guardar(DBKeys.claveBovedaServidor, base64.encode(bytes));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(DBKeys.generacionClaveServidor, b.generacionClave);
    return _Sesion(
      s.url,
      s.usuario,
      s.boveda,
      s.token,
      cifrado.claveDesdeBytes(bytes),
      s.clavePrivada,
      b.generacionClave,
    );
  }
}
