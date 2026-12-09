import 'dart:convert';

import 'package:presupuesto_familiar/base_datos/db_helper.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Ajustes del presupuesto que comparten todos los móviles de una bóveda. El resto de la app los sigue
// leyendo de SharedPreferences como siempre; aquí solo se copian a la tabla sincronizable y de vuelta.
// Lo que es de cada móvil (idioma, tema, conexión con el banco, notificaciones) no está en la lista.
class AjustesCompartidos {
  static const List<String> claves = [
    DBKeys.gastoMensual,
    DBKeys.nominaMensual,
    DBKeys.diaCobro,
    DBKeys.tasaAhorro,
    DBKeys.gastosFijos,
    DBKeys.categoriasJson,
    DBKeys.cuentasAhorro,
    DBKeys.historialSaldos,
    DBKeys.tarjetas,
    DBKeys.limitesEfectivo,
    DBKeys.ultimoMesNomina,
    DBKeys.moneda,
  ];

  static const String _tipo = 't';
  static const String _valor = 'v';
  static const String _double = 'd';
  static const String _int = 'i';
  static const String _bool = 'b';
  static const String _texto = 's';

  // Valor de SharedPreferences como JSON con su tipo, para restaurarlo igual en otro móvil
  static String? codificar(SharedPreferences prefs, String clave) {
    final v = prefs.get(clave);
    final tipo = switch (v) {
      double() => _double,
      int() => _int,
      bool() => _bool,
      String() => _texto,
      _ => null,
    };
    return tipo == null ? null : jsonEncode({_tipo: tipo, _valor: v});
  }

  static Future<void> _escribir(SharedPreferences prefs, String clave, String json) async {
    final Object? mapa;
    try {
      mapa = jsonDecode(json);
    } on FormatException {
      return;
    }
    if (mapa is! Map) return;
    final v = mapa[_valor];
    switch (mapa[_tipo]) {
      case _double when v is num:
        await prefs.setDouble(clave, v.toDouble());
      case _int when v is int:
        await prefs.setInt(clave, v);
      case _bool when v is bool:
        await prefs.setBool(clave, v);
      case _texto when v is String:
        await prefs.setString(clave, v);
    }
  }

  // Pasa a la tabla los ajustes que cambiaron en este móvil desde la última sincronización
  static Future<int> guardarCambiosLocales(DBHelper db, SharedPreferences prefs) async {
    final guardados = await db.obtenerAjustes();
    var cambios = 0;
    for (final clave in claves) {
      final local = codificar(prefs, clave);
      if (local == null || local == guardados[clave]) continue;
      await db.guardarAjuste(clave, local);
      cambios++;
    }
    return cambios;
  }

  // Copia a SharedPreferences lo que llegó de otros móviles. Devuelve true si algo cambió.
  static Future<bool> aplicarRemotos(DBHelper db, SharedPreferences prefs) async {
    final guardados = await db.obtenerAjustes();
    var cambiado = false;
    for (final clave in claves) {
      final remoto = guardados[clave];
      if (remoto == null || remoto == codificar(prefs, clave)) continue;
      await _escribir(prefs, clave, remoto);
      cambiado = true;
    }
    return cambiado;
  }
}
