import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/constants/app_strings.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';
import 'package:presupuesto_familiar/modelos/transaccion.dart';
import 'package:presupuesto_familiar/modelos/activo.dart';
import 'package:presupuesto_familiar/sincronizacion/fusion.dart';
import 'package:presupuesto_familiar/sincronizacion/identificadores.dart';
import 'package:presupuesto_familiar/sincronizacion/periodos.dart';
import 'package:presupuesto_familiar/sincronizacion/reloj_hibrido.dart';

class DBHelper {
  static const int versionBaseDatos = 7;
  // Tablas cuyas filas se sincronizan entre dispositivos
  static const List<String> tablasSincronizables = [
    DBKeys.tableTransacciones,
    DBKeys.tableActivos,
    DBKeys.tableAjustes,
  ];

  static final DBHelper _instancia = DBHelper._interno();
  factory DBHelper() => _instancia;
  DBHelper._interno();

  // Sustituibles en tests (base de datos en memoria con sqflite_common_ffi y hora controlada)
  static DatabaseFactory? fabricaBaseDatos;
  static String? rutaBaseDatos;
  static DateTime Function() ahora = DateTime.now;

  Database? _baseDatos;
  RelojHibrido? _reloj;

  Future<Database> get baseDatos async {
    if (_baseDatos != null) return _baseDatos!;
    _baseDatos = await _iniciarBaseDatos();
    return _baseDatos!;
  }

  // Cierra la base y olvida el reloj (tests y, más adelante, cambio de bóveda)
  Future<void> cerrar() async {
    await _baseDatos?.close();
    _baseDatos = null;
    _reloj = null;
  }

  Future<Database> _iniciarBaseDatos() async {
    final fabrica = fabricaBaseDatos ?? databaseFactory;
    final ruta = rutaBaseDatos ?? join(await getDatabasesPath(), DBKeys.nombreBaseDatos);

    return await fabrica.openDatabase(
      ruta,
      options: OpenDatabaseOptions(
        version: versionBaseDatos,
        onCreate: _crearBaseDatos,
        onUpgrade: _actualizarBaseDatos,
      ),
    );
  }

  // Migraciones para instalaciones existentes (no se pierden datos)
  Future<void> _actualizarBaseDatos(Database db, int versionAnterior, int versionNueva) async {
    if (versionAnterior < 2) {
      // v2: método de pago de cada transacción
      await db.execute('ALTER TABLE ${DBKeys.tableTransacciones} ADD COLUMN ${DBKeys.columnMetodoPago} TEXT');
      await db.execute('ALTER TABLE ${DBKeys.tableTransacciones} ADD COLUMN ${DBKeys.columnTarjeta} TEXT');
    }
    if (versionAnterior < 3) {
      // v3: cuenta de ahorro (banco) de cada movimiento de Ahorro
      await db.execute('ALTER TABLE ${DBKeys.tableTransacciones} ADD COLUMN ${DBKeys.columnCuentaAhorro} TEXT');
    }
    if (versionAnterior < 4) {
      // v4: tipo de inversión, nombre personalizado e ISIN de cada activo
      await db.execute('ALTER TABLE ${DBKeys.tableActivos} ADD COLUMN ${DBKeys.columnTipo} TEXT');
      await db.execute('ALTER TABLE ${DBKeys.tableActivos} ADD COLUMN ${DBKeys.columnNombre} TEXT');
      await db.execute('ALTER TABLE ${DBKeys.tableActivos} ADD COLUMN ${DBKeys.columnIsin} TEXT');
    }
    if (versionAnterior < 5) {
      // v5: foto del tiquet de cada gasto
      await db.execute('ALTER TABLE ${DBKeys.tableTransacciones} ADD COLUMN ${DBKeys.columnTiquet} TEXT');
    }
    if (versionAnterior < 6) {
      // v6: preparación para sincronizar. Solo añade columnas y una tabla; las filas existentes
      // reciben un uuid y relojes iniciales para que puedan subirse al servidor más adelante.
      for (final tabla in const [DBKeys.tableTransacciones, DBKeys.tableActivos]) {
        await db.execute('ALTER TABLE $tabla ADD COLUMN ${DBKeys.columnUuid} TEXT');
        await db.execute('ALTER TABLE $tabla ADD COLUMN ${DBKeys.columnRelojes} TEXT');
        await db.execute('ALTER TABLE $tabla ADD COLUMN ${DBKeys.columnModificado} TEXT');
        await db.execute('ALTER TABLE $tabla ADD COLUMN ${DBKeys.columnBorrado} INTEGER NOT NULL DEFAULT 0');
        await db.execute('ALTER TABLE $tabla ADD COLUMN ${DBKeys.columnDispositivo} TEXT');
      }
      final reloj = await _obtenerReloj();
      for (final tabla in const [DBKeys.tableTransacciones, DBKeys.tableActivos]) {
        final filas = await db.query(tabla);
        for (final fila in filas) {
          final marca = reloj.siguiente();
          await db.update(
            tabla,
            {
              DBKeys.columnUuid: nuevoUuid(),
              DBKeys.columnRelojes: jsonEncode(marcarCambios(null, fila, const {}, marca)),
              DBKeys.columnModificado: marca,
              DBKeys.columnDispositivo: reloj.dispositivo,
            },
            where: '${DBKeys.columnId} = ?',
            whereArgs: [fila[DBKeys.columnId]],
          );
        }
        await _crearIndiceUuid(db, tabla);
      }
      await _crearTablaCambios(db);
    }
    if (versionAnterior < 7) {
      // v7: ajustes compartidos del presupuesto (para sincronizarlos) y mes anterior de cada cambio
      // pendiente (si a un gasto se le cambia la fecha de mes, el mes viejo también debe enterarse)
      await _crearTablaAjustes(db);
      final columnas = await db.rawQuery('PRAGMA table_info(${DBKeys.tableCambiosPendientes})');
      if (!columnas.any((c) => c['name'] == DBKeys.columnPeriodoAnterior)) {
        await db.execute(
          'ALTER TABLE ${DBKeys.tableCambiosPendientes} ADD COLUMN ${DBKeys.columnPeriodoAnterior} TEXT',
        );
      }
    }
  }

  static const String _columnasSync =
      '''
        ${DBKeys.columnUuid} TEXT,
        ${DBKeys.columnRelojes} TEXT,
        ${DBKeys.columnModificado} TEXT,
        ${DBKeys.columnBorrado} INTEGER NOT NULL DEFAULT 0,
        ${DBKeys.columnDispositivo} TEXT''';

  Future<void> _crearTablaAjustes(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ${DBKeys.tableAjustes}(
        ${DBKeys.columnId} INTEGER PRIMARY KEY AUTOINCREMENT,
        ${DBKeys.columnClave} TEXT NOT NULL,
        ${DBKeys.columnValor} TEXT,
$_columnasSync
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_${DBKeys.tableAjustes}_${DBKeys.columnUuid} '
      'ON ${DBKeys.tableAjustes}(${DBKeys.columnUuid})',
    );
  }

  Future<void> _crearBaseDatos(Database db, int version) async {
    // Columnas de sincronización comunes (ver v6)
    const columnasSync = _columnasSync;

    // Tabla 1: Dinero plano
    await db.execute('''
      CREATE TABLE ${DBKeys.tableTransacciones}(
        ${DBKeys.columnId} INTEGER PRIMARY KEY AUTOINCREMENT,
        ${DBKeys.columnMonto} INTEGER,
        ${DBKeys.columnConcepto} TEXT,
        ${DBKeys.columnFecha} TEXT,
        ${DBKeys.columnCategoria} TEXT,
        ${DBKeys.columnEsIngreso} INTEGER,
        ${DBKeys.columnTarro} TEXT,
        ${DBKeys.columnMetodoPago} TEXT,
        ${DBKeys.columnTarjeta} TEXT,
        ${DBKeys.columnCuentaAhorro} TEXT,
        ${DBKeys.columnTiquet} TEXT,
$columnasSync
      )
    ''');

    // Tabla 2: Mercado de valores
    await db.execute('''
      CREATE TABLE ${DBKeys.tableActivos}(
        ${DBKeys.columnId} INTEGER PRIMARY KEY AUTOINCREMENT,
        ${DBKeys.columnTicker} TEXT,
        ${DBKeys.columnCantidad} REAL,
        ${DBKeys.columnPrecioCompra} REAL,
        ${DBKeys.columnTipo} TEXT,
        ${DBKeys.columnNombre} TEXT,
        ${DBKeys.columnIsin} TEXT,
$columnasSync
      )
    ''');

    for (final tabla in const [DBKeys.tableTransacciones, DBKeys.tableActivos]) {
      await _crearIndiceUuid(db, tabla);
    }
    await _crearTablaCambios(db);
    await _crearTablaAjustes(db);
  }

  Future<void> _crearIndiceUuid(Database db, String tabla) async {
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_${tabla}_${DBKeys.columnUuid} ON $tabla(${DBKeys.columnUuid})',
    );
  }

  // Cola de filas modificadas localmente pendientes de subir. Basta con (tabla, uuid): al subir
  // se lee la fila actual con sus relojes, así varios cambios seguidos viajan como uno.
  Future<void> _crearTablaCambios(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS ${DBKeys.tableCambiosPendientes}(
        ${DBKeys.columnId} INTEGER PRIMARY KEY AUTOINCREMENT,
        ${DBKeys.columnEntidad} TEXT NOT NULL,
        ${DBKeys.columnUuid} TEXT NOT NULL,
        ${DBKeys.columnReloj} TEXT NOT NULL,
        ${DBKeys.columnPeriodoAnterior} TEXT
      )
    ''');
  }

  // --- RELOJ E IDENTIDAD DEL DISPOSITIVO ---

  Future<RelojHibrido> _obtenerReloj() async {
    if (_reloj != null) return _reloj!;
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(DBKeys.idDispositivo);
    if (id == null) {
      id = nuevoUuid();
      await prefs.setString(DBKeys.idDispositivo, id);
    }
    _reloj = RelojHibrido(id, ahora: () => ahora());
    return _reloj!;
  }

  // Id de este dispositivo (el mismo que firma los relojes); se crea la primera vez
  Future<String> idDispositivo() async => (await _obtenerReloj()).dispositivo;

  // --- ESCRITURA COMÚN A LAS TABLAS SINCRONIZABLES ---
  // Toda escritura pasa por aquí para sellar relojes y apuntar el cambio en la cola,
  // en la misma transacción, de modo que nunca se pierde un cambio aunque la app se cierre.

  // [uuid] fijo para filas que varios móviles pueden crear a la vez (p. ej. la nómina de un mes):
  // así se fusionan en una sola fila en lugar de duplicarse.
  Future<int> _insertar(String tabla, Map<String, Object?> datos, {String? uuid}) async {
    final db = await baseDatos;
    final reloj = await _obtenerReloj();
    return db.transaction((txn) async {
      if (uuid != null) {
        final existente = await txn.query(tabla, where: '${DBKeys.columnUuid} = ?', whereArgs: [uuid]);
        if (existente.isNotEmpty) {
          await _actualizarEn(txn, tabla, existente.first, {...datos}..remove(DBKeys.columnId), reloj);
          return existente.first[DBKeys.columnId] as int;
        }
      }
      final id = datos[DBKeys.columnId];
      if (id != null) {
        // Reinsertar con id existente (antes era un "replace"): se trata como edición
        final existente = await txn.query(tabla, where: '${DBKeys.columnId} = ?', whereArgs: [id]);
        if (existente.isNotEmpty) {
          await _actualizarEn(txn, tabla, existente.first, datos, reloj);
          return id as int;
        }
      }
      final marca = reloj.siguiente();
      final uuidFila = uuid ?? nuevoUuid();
      final fila = {...datos, DBKeys.columnBorrado: 0};
      final idNuevo = await txn.insert(tabla, {
        ...fila,
        DBKeys.columnUuid: uuidFila,
        DBKeys.columnRelojes: jsonEncode(marcarCambios(null, fila, const {}, marca)),
        DBKeys.columnModificado: marca,
        DBKeys.columnDispositivo: reloj.dispositivo,
      });
      await _apuntarCambio(txn, tabla, uuidFila, marca);
      return idNuevo;
    });
  }

  Future<int> _actualizar(String tabla, Map<String, Object?> datos) async {
    final db = await baseDatos;
    final reloj = await _obtenerReloj();
    return db.transaction((txn) async {
      final existente = await txn.query(tabla, where: '${DBKeys.columnId} = ?', whereArgs: [datos[DBKeys.columnId]]);
      if (existente.isEmpty) return 0;
      return _actualizarEn(txn, tabla, existente.first, datos, reloj);
    });
  }

  Future<int> _actualizarEn(
    Transaction txn,
    String tabla,
    Map<String, Object?> anterior,
    Map<String, Object?> datos,
    RelojHibrido reloj,
  ) async {
    final marca = reloj.siguiente();
    // Editar una fila deja claro que está viva: si otro móvil la borró antes, la edición la recupera
    final nueva = {...datos, DBKeys.columnBorrado: 0};
    final relojes = marcarCambios(anterior, nueva, leerRelojes(anterior[DBKeys.columnRelojes]), marca);
    relojes[DBKeys.columnBorrado] = marca;
    final uuid = anterior[DBKeys.columnUuid] as String;
    final filas = await txn.update(
      tabla,
      {
        ...nueva,
        DBKeys.columnRelojes: jsonEncode(relojes),
        DBKeys.columnModificado: marca,
        DBKeys.columnDispositivo: reloj.dispositivo,
      },
      where: '${DBKeys.columnId} = ?',
      whereArgs: [anterior[DBKeys.columnId]],
    );
    // Si cambia de mes (p. ej. otra fecha), el mes viejo también recibe la fila para que deje de mostrarla
    final antes = periodoDeFila(tabla, anterior);
    final despues = periodoDeFila(tabla, {...anterior, ...nueva});
    await _apuntarCambio(txn, tabla, uuid, marca, periodoAnterior: antes == despues ? null : antes);
    return filas;
  }

  // Borrado lógico: la fila se queda marcada para que el borrado llegue al resto de dispositivos
  Future<int> _eliminar(String tabla, int id) async {
    final db = await baseDatos;
    final reloj = await _obtenerReloj();
    return db.transaction((txn) async {
      final existente = await txn.query(tabla, where: '${DBKeys.columnId} = ?', whereArgs: [id]);
      if (existente.isEmpty) return 0;
      final anterior = existente.first;
      final marca = reloj.siguiente();
      final relojes = leerRelojes(anterior[DBKeys.columnRelojes])..[DBKeys.columnBorrado] = marca;
      final filas = await txn.update(
        tabla,
        {
          DBKeys.columnBorrado: 1,
          DBKeys.columnRelojes: jsonEncode(relojes),
          DBKeys.columnModificado: marca,
          DBKeys.columnDispositivo: reloj.dispositivo,
        },
        where: '${DBKeys.columnId} = ?',
        whereArgs: [id],
      );
      await _apuntarCambio(txn, tabla, anterior[DBKeys.columnUuid] as String, marca);
      return filas;
    });
  }

  Future<void> _apuntarCambio(
    Transaction txn,
    String tabla,
    String uuid,
    String marca, {
    String? periodoAnterior,
  }) async {
    await txn.insert(DBKeys.tableCambiosPendientes, {
      DBKeys.columnEntidad: tabla,
      DBKeys.columnUuid: uuid,
      DBKeys.columnReloj: marca,
      DBKeys.columnPeriodoAnterior: periodoAnterior,
    });
  }

  // --- PREPARACIÓN DE LA SINCRONIZACIÓN (la usará el cliente de la fase 4) ---

  // Filas pendientes de subir, una por (tabla, uuid), en su estado actual con relojes, y los meses
  // a los que hay que mandarlas (el suyo y, si se movió de mes, el anterior).
  // [hastaId] es el último apunte leído, para vaciar la cola sin perder lo escrito mientras tanto.
  Future<({int hastaId, List<({String tabla, Map<String, Object?> fila, Set<String> periodos})> filas})>
  obtenerCambiosPendientes() async {
    final db = await baseDatos;
    final pendientes = await db.query(DBKeys.tableCambiosPendientes, orderBy: DBKeys.columnId);
    final anteriores = <String, Set<String>>{};
    final orden = <({String tabla, String uuid})>[];
    var hastaId = 0;
    for (final p in pendientes) {
      hastaId = p[DBKeys.columnId] as int;
      final tabla = p[DBKeys.columnEntidad] as String;
      final uuid = p[DBKeys.columnUuid] as String;
      final clave = '$tabla/$uuid';
      if (!anteriores.containsKey(clave)) {
        anteriores[clave] = {};
        orden.add((tabla: tabla, uuid: uuid));
      }
      final previo = p[DBKeys.columnPeriodoAnterior];
      if (previo is String) anteriores[clave]!.add(previo);
    }
    final filas = <({String tabla, Map<String, Object?> fila, Set<String> periodos})>[];
    for (final o in orden) {
      final actual = await db.query(o.tabla, where: '${DBKeys.columnUuid} = ?', whereArgs: [o.uuid]);
      if (actual.isEmpty) continue;
      final fila = Map<String, Object?>.from(actual.first)..remove(DBKeys.columnId);
      filas.add((
        tabla: o.tabla,
        fila: fila,
        periodos: {periodoDeFila(o.tabla, fila), ...anteriores['${o.tabla}/${o.uuid}']!},
      ));
    }
    return (hastaId: hastaId, filas: filas);
  }

  // Todas las filas (también las borradas) de un mes, para subir su copia completa
  Future<List<({String tabla, Map<String, Object?> fila})>> filasDePeriodo(String periodo) async {
    final db = await baseDatos;
    final resultado = <({String tabla, Map<String, Object?> fila})>[];
    for (final tabla in tablasSincronizables) {
      for (final f in await db.query(tabla)) {
        if (periodoDeFila(tabla, f) != periodo) continue;
        resultado.add((tabla: tabla, fila: Map<String, Object?>.from(f)..remove(DBKeys.columnId)));
      }
    }
    return resultado;
  }

  // Quita del móvil los movimientos anteriores a [desde] que ya están en el servidor (modo servidor:
  // el móvil solo guarda el periodo en curso y el anterior). Ahorros, inversiones y ajustes se quedan,
  // y nunca se borra nada que esté pendiente de subir. Devuelve cuántas filas se quitaron.
  // [conservar]: meses que el usuario ha abierto en esta sesión y no deben desaparecer mientras los mira.
  Future<int> purgarAnterioresA(DateTime desde, {Set<String> conservar = const {}}) async {
    final db = await baseDatos;
    return db.transaction((txn) async {
      final pendientes = (await txn.query(
        DBKeys.tableCambiosPendientes,
        columns: [DBKeys.columnUuid],
      )).map((p) => p[DBKeys.columnUuid]).toSet();
      final filas = await txn.query(
        DBKeys.tableTransacciones,
        columns: [DBKeys.columnId, DBKeys.columnUuid, DBKeys.columnFecha, DBKeys.columnTarro],
        where: '${DBKeys.columnTarro} != ?',
        whereArgs: [AppStrings.ahorro],
      );
      var quitadas = 0;
      for (final f in filas) {
        final fecha = DateTime.tryParse('${f[DBKeys.columnFecha]}');
        if (fecha == null || !fecha.isBefore(desde) || pendientes.contains(f[DBKeys.columnUuid])) continue;
        if (conservar.contains(periodoDeFecha(fecha))) continue;
        quitadas += await txn.delete(
          DBKeys.tableTransacciones,
          where: '${DBKeys.columnId} = ?',
          whereArgs: [f[DBKeys.columnId]],
        );
      }
      return quitadas;
    });
  }

  // Borra todos los datos sincronizables del móvil (al cerrar sesión en el servidor o cambiar de bóveda)
  Future<void> vaciarDatosSincronizables() async {
    final db = await baseDatos;
    await db.transaction((txn) async {
      for (final tabla in [...tablasSincronizables, DBKeys.tableCambiosPendientes]) {
        await txn.delete(tabla);
      }
    });
  }

  // Apunta en la cola todas las filas vivas, para subir los datos locales al conectar un servidor por primera vez
  Future<void> marcarTodoPendiente() async {
    final db = await baseDatos;
    await db.transaction((txn) async {
      for (final tabla in tablasSincronizables) {
        for (final f in await txn.query(tabla, columns: [DBKeys.columnUuid, DBKeys.columnModificado])) {
          final uuid = f[DBKeys.columnUuid];
          if (uuid is! String) continue;
          await txn.insert(DBKeys.tableCambiosPendientes, {
            DBKeys.columnEntidad: tabla,
            DBKeys.columnUuid: uuid,
            DBKeys.columnReloj: f[DBKeys.columnModificado] ?? '',
          });
        }
      }
    });
  }

  // --- AJUSTES COMPARTIDOS (se sincronizan como una tabla más) ---

  // Valor JSON de cada ajuste compartido guardado
  Future<Map<String, String?>> obtenerAjustes() async {
    final db = await baseDatos;
    final filas = await db.query(DBKeys.tableAjustes, where: _soloVivas);
    return {for (final f in filas) f[DBKeys.columnClave] as String: f[DBKeys.columnValor] as String?};
  }

  // Guarda un ajuste. El uuid sale de la clave para que todos los móviles escriban en la misma fila.
  Future<void> guardarAjuste(String clave, String? valorJson) => _insertar(DBKeys.tableAjustes, {
    DBKeys.columnClave: clave,
    DBKeys.columnValor: valorJson,
  }, uuid: uuidEstable('ajuste/$clave'));

  // Vacía la cola hasta el id indicado (tras confirmar el servidor la subida)
  Future<void> descartarCambiosHasta(int idMaximo) async {
    final db = await baseDatos;
    await db.delete(DBKeys.tableCambiosPendientes, where: '${DBKeys.columnId} <= ?', whereArgs: [idMaximo]);
  }

  // Aplica una fila llegada de otro dispositivo fusionándola campo a campo con la local.
  // No se apunta en la cola: ya está en el servidor.
  Future<void> aplicarFilaRemota(String tabla, Map<String, Object?> remota) async {
    if (!tablasSincronizables.contains(tabla)) return;
    final db = await baseDatos;
    final reloj = await _obtenerReloj();
    final modificadoRemoto = remota[DBKeys.columnModificado];
    if (modificadoRemoto is String) reloj.recibir(modificadoRemoto);
    await db.transaction((txn) async {
      final existente = await txn.query(
        tabla,
        where: '${DBKeys.columnUuid} = ?',
        whereArgs: [remota[DBKeys.columnUuid]],
      );
      final local = existente.isEmpty ? null : existente.first;
      // Solo se aceptan columnas que la tabla conoce (una versión más nueva puede traer más)
      final columnas = (await txn.rawQuery('PRAGMA table_info($tabla)')).map((c) => c['name'] as String).toSet();
      final fusionada = fusionarFila(local: local, remota: remota)..removeWhere((k, _) => !columnas.contains(k));
      if (local == null) {
        await txn.insert(tabla, fusionada);
      } else {
        await txn.update(tabla, fusionada, where: '${DBKeys.columnId} = ?', whereArgs: [local[DBKeys.columnId]]);
      }
    });
  }

  // --- MÉTODOS PARA TRANSACCIONES (Dinero) ---
  // Las lecturas ignoran las filas borradas

  static const String _soloVivas = '${DBKeys.columnBorrado} = 0';

  // [uuid] estable para movimientos automáticos que varios móviles pueden crear a la vez (nómina, gastos fijos, remanente)
  Future<int> insertarTransaccion(Transaccion transaccion, {String? uuid}) =>
      _insertar(DBKeys.tableTransacciones, transaccion.toMap(), uuid: uuid);

  Future<List<Transaccion>> obtenerTransacciones() async {
    final db = await baseDatos;
    final mapas = await db.query(DBKeys.tableTransacciones, where: _soloVivas, orderBy: '${DBKeys.columnId} DESC');
    return mapas.map((m) => Transaccion.fromMap(m)).toList();
  }

  // Mueve los movimientos de Ahorro de una cuenta de ahorro a otra (null = sin cuenta asignada).
  // Fila a fila para que cada cambio quede sellado y se sincronice.
  Future<int> reasignarCuentaAhorro(String? desde, String? hacia) async {
    final db = await baseDatos;
    final condicion = desde == null ? '${DBKeys.columnCuentaAhorro} IS NULL' : '${DBKeys.columnCuentaAhorro} = ?';
    final filas = await db.query(
      DBKeys.tableTransacciones,
      where: '${DBKeys.columnTarro} = ? AND $condicion AND $_soloVivas',
      whereArgs: [AppStrings.ahorro, ?desde],
    );
    var total = 0;
    for (final fila in filas) {
      total += await _actualizar(DBKeys.tableTransacciones, {
        DBKeys.columnId: fila[DBKeys.columnId],
        DBKeys.columnCuentaAhorro: hacia,
      });
    }
    return total;
  }

  Future<List<Transaccion>> obtenerTransaccionesPorCuenta(String cuenta) async {
    final db = await baseDatos;
    final mapas = await db.query(
      DBKeys.tableTransacciones,
      where: '${DBKeys.columnTarro} = ? AND $_soloVivas',
      whereArgs: [cuenta],
      orderBy: '${DBKeys.columnId} DESC',
    );
    return mapas.map((m) => Transaccion.fromMap(m)).toList();
  }

  Future<int> insertarActivo(ActivoFinanciero activo) => _insertar(DBKeys.tableActivos, activo.toMap());

  Future<List<ActivoFinanciero>> obtenerActivos() async {
    final db = await baseDatos;
    final mapas = await db.query(DBKeys.tableActivos, where: _soloVivas, orderBy: '${DBKeys.columnId} DESC');
    return mapas.map((m) => ActivoFinanciero.fromMap(m)).toList();
  }

  Future<int> actualizarTransaccion(Transaccion transaccion) =>
      _actualizar(DBKeys.tableTransacciones, transaccion.toMap());

  Future<int> eliminarTransaccion(int id) => _eliminar(DBKeys.tableTransacciones, id);

  Future<int> actualizarActivo(ActivoFinanciero activo) => _actualizar(DBKeys.tableActivos, activo.toMap());

  Future<int> eliminarActivo(int id) => _eliminar(DBKeys.tableActivos, id);

  Future<List<String>> obtenerTopCategorias() async {
    final db = await baseDatos;
    // Consulta SQL rápida que agrupa y cuenta las veces que aparece cada categoría
    final List<Map<String, dynamic>> resultado = await db.rawQuery(
      '''
      SELECT ${DBKeys.columnCategoria}, COUNT(*) as usos
      FROM ${DBKeys.tableTransacciones}
      WHERE ${DBKeys.columnCategoria} NOT IN (?, ?) AND $_soloVivas
      GROUP BY ${DBKeys.columnCategoria}
      ORDER BY usos DESC
      LIMIT ${AppNumbers.maxCategoriasDefault}
    ''',
      [AppStrings.categoriaRemanente, AppStrings.categoriaDeficit],
    );
    return resultado.map((m) => m[DBKeys.columnCategoria] as String).toList();
  }
}
