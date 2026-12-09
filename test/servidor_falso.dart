import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// Servidor de sincronización falso, en memoria, con el mismo contrato que servidor/ (API v2).
// Solo lo que usa la app: lo justo para probar el cliente de extremo a extremo sin red.
class ServidorFalso {
  final Map<String, Map<String, Object?>> usuarios = {}; // nombre → datos
  final Map<String, String> tokens = {}; // token → usuario
  final Map<String, Map<String, Object?>> bovedas = {}; // id → {nombre, generacion, miembros: {usuario: {rol, clave}}}
  final List<Map<String, Object?>> cambios = []; // {secuencia, boveda, periodo, datos}
  final Map<String, Map<String, Object?>> instantaneas = {}; // 'boveda/periodo' → {hasta, datos}
  final Set<String> invitaciones = {'INVITACION'};
  var _secuencia = 0;
  var _ids = 0;
  int peticiones = 0;

  http.Client cliente() => MockClient(_atender);

  http.Response _json(Object cuerpo, [int estado = 200]) =>
      http.Response(jsonEncode(cuerpo), estado, headers: {'content-type': 'application/json'});

  http.Response _error(int estado, String codigo, [Map<String, Object?> extra = const {}]) =>
      _json({'error': codigo, ...extra}, estado);

  int _ultima(String boveda) {
    var u = 0;
    for (final c in cambios.where((c) => c['boveda'] == boveda)) {
      u = (c['secuencia'] as int) > u ? c['secuencia'] as int : u;
    }
    for (final e in instantaneas.entries.where((e) => e.key.startsWith('$boveda/'))) {
      u = (e.value['hasta'] as int) > u ? e.value['hasta'] as int : u;
    }
    return u;
  }

  Set<String> _periodos(String boveda) => {
    for (final c in cambios.where((c) => c['boveda'] == boveda)) c['periodo'] as String,
    for (final k in instantaneas.keys.where((k) => k.startsWith('$boveda/'))) k.substring(boveda.length + 1),
  };

  Map<String, Object?> _sesion(String nombre) {
    final token = 'token-${++_ids}';
    tokens[token] = nombre;
    final u = usuarios[nombre]!;
    return {
      'token': token,
      'usuario': nombre,
      'kdf': u['kdf'],
      'clavePublica': u['publica'],
      'clavePrivadaCifrada': u['privada'],
    };
  }

  Future<http.Response> _atender(http.Request r) async {
    peticiones++;
    final ruta = r.url.pathSegments;
    final cuerpo = r.body.isEmpty ? <String, Object?>{} : (jsonDecode(r.body) as Map).cast<String, Object?>();
    final q = r.url.queryParameters;

    if (r.method == 'POST' && r.url.path == '/v2/usuarios') {
      if (!invitaciones.remove(cuerpo['invitacion'])) return _error(403, 'invitacion_invalida');
      final nombre = (cuerpo['nombre'] as String).toLowerCase();
      if (usuarios.containsKey(nombre)) return _error(409, 'nombre_en_uso');
      usuarios[nombre] = {
        'kdf': cuerpo['kdf'],
        'huella': cuerpo['huellaAcceso'],
        'publica': cuerpo['clavePublica'],
        'privada': cuerpo['clavePrivadaCifrada'],
      };
      return _json(_sesion(nombre), 201);
    }
    if (r.method == 'GET' && ruta.length == 4 && ruta[1] == 'usuarios' && ruta[3] == 'kdf') {
      return _json({'kdf': usuarios[ruta[2]]?['kdf']});
    }
    if (r.method == 'POST' && r.url.path == '/v2/sesion') {
      final u = usuarios[(cuerpo['nombre'] as String).toLowerCase()];
      if (u == null || u['huella'] != cuerpo['huellaAcceso']) return _error(401, 'credenciales_incorrectas');
      return _json(_sesion((cuerpo['nombre'] as String).toLowerCase()));
    }

    final yo = tokens[(r.headers['authorization'] ?? '').replaceFirst('Bearer ', '')];
    if (yo == null) return _error(401, 'sesion_invalida');

    if (r.method == 'DELETE' && r.url.path == '/v2/sesion') {
      tokens.removeWhere((_, u) => u == yo);
      return http.Response('', 204);
    }
    if (r.method == 'GET' && ruta.length == 4 && ruta[1] == 'usuarios' && ruta[3] == 'clave-publica') {
      final u = usuarios[ruta[2]];
      return u == null ? _error(404, 'usuario_no_existe') : _json({'usuario': ruta[2], 'clavePublica': u['publica']});
    }
    if (r.url.path == '/v2/bovedas') {
      if (r.method == 'POST') {
        final id = 'boveda-${++_ids}';
        bovedas[id] = {
          'nombre': cuerpo['nombreCifrado'],
          'generacion': 1,
          'miembros': <String, Map<String, Object?>>{
            yo: {'rol': 'propietario', 'clave': cuerpo['claveBovedaCifrada']},
          },
        };
        return _json({'id': id, 'rol': 'propietario', 'generacionClave': 1}, 201);
      }
      return _json({
        'bovedas': [
          for (final e in bovedas.entries)
            if ((e.value['miembros'] as Map).containsKey(yo))
              {
                'id': e.key,
                'nombreCifrado': e.value['nombre'],
                'rol': ((e.value['miembros'] as Map)[yo] as Map)['rol'],
                'claveBovedaCifrada': ((e.value['miembros'] as Map)[yo] as Map)['clave'],
                'generacionClave': e.value['generacion'],
              },
        ],
      });
    }

    // /v2/bovedas/{id}/...
    final id = ruta[2];
    final b = bovedas[id];
    final miembros = b?['miembros'] as Map<String, Map<String, Object?>>?;
    if (b == null || !miembros!.containsKey(yo)) return _error(404, 'boveda_no_existe');
    final accion = ruta.length > 3 ? ruta[3] : '';

    switch ((r.method, accion)) {
      case ('GET', 'miembros'):
        return _json({
          'miembros': [
            for (final e in miembros.entries) {'usuario': e.key, 'rol': e.value['rol']},
          ],
        });
      case ('PUT', 'miembros'):
        final actual = miembros[ruta[4]];
        miembros[ruta[4]] = {'rol': cuerpo['rol'], 'clave': cuerpo['claveBovedaCifrada'] ?? actual?['clave']};
        return http.Response('', 204);
      case ('DELETE', 'miembros'):
        miembros.remove(ruta[4]);
        return http.Response('', 204);
      case ('POST', 'cambios'):
        final g = cuerpo['generacionClave'];
        if (g != null && g != b['generacion']) return _error(409, 'clave_rotada');
        final secuencias = <int>[];
        for (final c in cuerpo['cambios'] as List) {
          final m = c as Map;
          cambios.add({
            'secuencia': ++_secuencia,
            'boveda': id,
            'periodo': m['periodo'] ?? 'fijos',
            'datos': m['datos'],
          });
          secuencias.add(_secuencia);
        }
        return _json({'secuencias': secuencias, 'ultima': secuencias.last});
      case ('GET', 'cambios'):
        final desde = int.parse(q['desde'] ?? '0');
        final periodos = q['periodos']?.split(',').toSet();
        final necesarias = [
          for (final p in periodos ?? _periodos(id))
            if (((instantaneas['$id/$p']?['hasta'] as int?) ?? 0) > desde) p,
        ];
        if (necesarias.isNotEmpty) return _error(409, 'instantanea_necesaria', {'periodos': necesarias});
        final lista = [
          for (final c in cambios)
            if (c['boveda'] == id &&
                (c['secuencia'] as int) > desde &&
                (periodos == null || periodos.contains(c['periodo'])))
              c,
        ];
        return _json({
          'cambios': [
            for (final c in lista)
              {'secuencia': c['secuencia'], 'dispositivo': 'x', 'periodo': c['periodo'], 'datos': c['datos']},
          ],
          'ultima': _ultima(id),
          'hayMas': false,
        });
      case ('GET', 'periodos'):
        return _json({
          'ultima': _ultima(id),
          'periodos': [
            for (final p in _periodos(id).toList()..sort()) {'periodo': p, 'cambios': 0, 'instantanea': null},
          ],
        });
      case ('GET', 'instantanea'):
        final inst = instantaneas['$id/${q['periodo'] ?? 'fijos'}'];
        if (inst == null) return _error(404, 'sin_instantanea');
        return _json({'hasta': inst['hasta'], 'generacionClave': b['generacion'], 'datos': inst['datos']});
      case ('PUT', 'instantanea'):
        final periodo = q['periodo'] ?? 'fijos';
        instantaneas['$id/$periodo'] = {'hasta': cuerpo['hasta'], 'datos': cuerpo['datos']};
        cambios.removeWhere(
          (c) => c['boveda'] == id && c['periodo'] == periodo && (c['secuencia'] as int) <= (cuerpo['hasta'] as int),
        );
        return http.Response('', 204);
      case ('PUT', 'clave'):
        if (cuerpo['generacionActual'] != b['generacion']) return _error(409, 'clave_rotada');
        if (cuerpo['hasta'] != _ultima(id)) return _error(409, 'cambios_nuevos');
        final claves = (cuerpo['claves'] as Map).cast<String, Object?>();
        if (claves.keys.toSet().length != miembros.length || !claves.keys.every(miembros.containsKey)) {
          return _error(400, 'claves_incompletas');
        }
        final nuevas = (cuerpo['instantaneas'] as Map).cast<String, Object?>();
        if (!_periodos(id).every(nuevas.containsKey)) return _error(400, 'periodos_incompletos');
        claves.forEach((u, c) => miembros[u]!['clave'] = c);
        b['generacion'] = (b['generacion'] as int) + 1;
        cambios.removeWhere((c) => c['boveda'] == id);
        nuevas.forEach((p, d) => instantaneas['$id/$p'] = {'hasta': cuerpo['hasta'], 'datos': d});
        return _json({'generacionClave': b['generacion']});
    }
    return _error(404, 'no_existe');
  }
}
