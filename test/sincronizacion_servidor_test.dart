import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:presupuesto_familiar/base_datos/db_helper.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/constants/app_strings.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';
import 'package:presupuesto_familiar/modelos/division_presupuesto.dart';
import 'package:presupuesto_familiar/modelos/transaccion.dart';
import 'package:presupuesto_familiar/servicios/almacen_secretos.dart';
import 'package:presupuesto_familiar/sincronizacion/cifrado.dart';
import 'package:presupuesto_familiar/sincronizacion/identificadores.dart';
import 'package:presupuesto_familiar/sincronizacion/periodos.dart';
import 'package:presupuesto_familiar/sincronizacion/servicio_sincronizacion.dart';

import 'servidor_falso.dart';

const _url = 'https://servidor.casa';
final _hoy = DateTime(2026, 12, 9);

Transaccion _mov(
  DateTime fecha,
  int monto, {
  bool ingreso = false,
  String categoria = 'Comida',
  String tarro = 'Gastos',
}) => Transaccion(
  montoEnCentimos: monto,
  concepto: 'Prueba',
  fecha: fecha,
  categoria: categoria,
  esIngreso: ingreso,
  tarroDestino: tarro,
);

void main() {
  group('Cifrado', () {
    final cifrado = CifradoSincronizacion();

    test('lo cifrado solo se abre con la misma clave', () async {
      final clave = await cifrado.nuevaClave();
      final caja = await cifrado.cifrar([1, 2, 3], clave);
      expect(await cifrado.descifrar(caja, clave), [1, 2, 3]);
      final otra = await cifrado.nuevaClave();
      expect(() => cifrado.descifrar(caja, otra), throwsA(isA<ExcepcionCifrado>()));
    });

    test('un paquete manipulado se rechaza', () async {
      final clave = await cifrado.nuevaClave();
      final caja = await cifrado.cifrar([9, 9, 9], clave);
      caja[caja.length - 1] ^= 1;
      expect(() => cifrado.descifrar(caja, clave), throwsA(isA<ExcepcionCifrado>()));
    });

    test('un sobre sellado solo lo abre el destinatario', () async {
      final ana = await cifrado.nuevoParClaves();
      final luis = await cifrado.nuevoParClaves();
      final sobre = await cifrado.sellarPara([7, 7], await cifrado.clavePublica(ana));
      expect(await cifrado.abrirSobre(sobre, ana), [7, 7]);
      expect(() => cifrado.abrirSobre(sobre, luis), throwsA(isA<ExcepcionCifrado>()));
    });

    test('parámetros de derivación débiles dictados por el servidor se rechazan', () async {
      final debil = ParametrosKdf(
        algoritmo: AppStrings.kdfArgon2id,
        memoriaKiB: 1024,
        iteraciones: 1,
        paralelismo: 1,
        sal: List.filled(AppNumbers.bytesSal, 0),
      );
      expect(debil.seguros, isFalse);
      expect(() => cifrado.derivar('una contraseña larga', debil), throwsA(isA<ExcepcionCifrado>()));
    });

    test('la huella de una clave pública es estable y legible', () async {
      final par = await cifrado.nuevoParClaves();
      final publica = await cifrado.clavePublica(par);
      final huella = await CifradoSincronizacion.huellaClavePublica(publica);
      expect(huella, await CifradoSincronizacion.huellaClavePublica(publica));
      expect(huella.replaceAll(' ', ''), matches(RegExp(r'^[0-9A-Fa-f]{32}$')));
    });
  });

  group('Meses en el móvil', () {
    test('cada fila va al mes de su fecha; ahorros y ajustes a «fijos»', () {
      final gasto = _mov(DateTime(2026, 10, 3), 100).toMap();
      final ahorro = _mov(DateTime(2026, 10, 3), 100, tarro: AppStrings.ahorro).toMap();
      expect(periodoDeFila(DBKeys.tableTransacciones, gasto), '2026-10');
      expect(periodoDeFila(DBKeys.tableTransacciones, ahorro), AppStrings.periodoFijo);
      expect(periodoDeFila(DBKeys.tableActivos, const {}), AppStrings.periodoFijo);
      expect(periodoDeFila(DBKeys.tableAjustes, const {}), AppStrings.periodoFijo);
    });

    test('el móvil guarda desde el inicio del periodo anterior', () {
      expect(inicioCache(DateTime(2026, 12, 9), 1), DateTime(2026, 11, 1));
      // Cobro el 25: el periodo en curso empezó el 25 de noviembre, el anterior el 25 de octubre
      expect(inicioCache(DateTime(2026, 12, 9), 25), DateTime(2026, 10, 25));
      // Día de cobro mayor que los días del mes: se usa el último día
      expect(inicioCache(DateTime(2026, 3, 10), 31), DateTime(2026, 1, 31));
    });

    test('meses en caché y mes anterior, también al cambiar de año', () {
      expect(periodosEnCache(DateTime(2026, 11, 25), DateTime(2027, 1, 3)), [
        AppStrings.periodoFijo,
        '2026-11',
        '2026-12',
        '2027-01',
      ]);
      expect(periodoAnterior('2026-01'), '2025-12');
    });
  });

  group('Identificadores estables', () {
    test('el mismo texto da el mismo uuid en cualquier móvil', () {
      expect(uuidEstable('nomina/2026-12'), uuidEstable('nomina/2026-12'));
      expect(uuidEstable('nomina/2026-12'), isNot(uuidEstable('nomina/2026-11')));
      expect(
        uuidEstable('x'),
        matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')),
      );
    });
  });

  group('Saldo desde el último cierre', () {
    test('sin cierres suma todo', () {
      final lista = [_mov(DateTime(2026, 11, 2), 5000, ingreso: true), _mov(DateTime(2026, 11, 3), 1200)];
      expect(DivisionPresupuesto.saldoDesdeUltimoCierre(lista), 3800);
    });

    test('ignora lo anterior al último cierre y el propio cierre', () {
      final lista = [
        _mov(DateTime(2026, 10, 2), 99999, ingreso: true), // mes viejo: da igual si está o no
        _mov(DateTime(2026, 11, 1), 3000, ingreso: true, categoria: AppStrings.categoriaRemanente),
        _mov(DateTime(2026, 11, 5), 1000),
        _mov(DateTime(2026, 11, 6), 2000, ingreso: true),
      ];
      expect(DivisionPresupuesto.saldoDesdeUltimoCierre(lista), 1000);
    });
  });

  group('Servicio de sincronización (servidor falso)', () {
    late Directory carpeta;
    late ServidorFalso servidor;

    setUpAll(() {
      sqfliteFfiInit();
      DBHelper.fabricaBaseDatos = databaseFactoryFfi;
    });

    setUp(() async {
      SharedPreferences.setMockInitialValues({DBKeys.diaCobro: 1});
      carpeta = await Directory.systemTemp.createTemp('sync_servidor_test');
      DBHelper.rutaBaseDatos = p.join(carpeta.path, 'presupuesto.db');
      servidor = ServidorFalso();
    });

    tearDown(() async {
      await DBHelper().cerrar();
      await carpeta.delete(recursive: true);
    });

    ServicioSincronizacion nuevoServicio([AlmacenSecretos? secretos]) => ServicioSincronizacion(
      secretos: secretos ?? AlmacenSecretosMemoria(),
      crearClienteHttp: servidor.cliente,
      ahora: () => _hoy,
    );

    // Simula otro móvil (o reinstalar): base de datos y preferencias vacías
    Future<void> moviNuevo() async {
      await DBHelper().cerrar();
      await File(DBHelper.rutaBaseDatos!).delete();
      SharedPreferences.setMockInitialValues({DBKeys.diaCobro: 1});
    }

    test('crear cuenta sube lo que hay; otro móvil lo baja, y los meses viejos se piden aparte', () async {
      final db = DBHelper();
      await db.insertarTransaccion(_mov(DateTime(2026, 12, 3), 1500));
      await db.insertarTransaccion(_mov(DateTime(2026, 9, 15), 4200));
      final a = nuevoServicio();
      await a.crearCuenta(url: _url, invitacion: 'INVITACION', usuario: 'Ana', contrasena: 'contraseña segura');
      expect(a.estado.value.error, isNull);
      expect(await a.conectado, isTrue);
      // El servidor solo ve el mes de cada cambio, nunca el contenido
      final periodos = servidor.cambios.map((c) => c['periodo']).toSet();
      expect(periodos, containsAll(['2026-12', '2026-09', AppStrings.periodoFijo]));
      // El mes viejo ya no está en el móvil tras sincronizar
      expect((await db.obtenerTransacciones()).map((t) => t.montoEnCentimos), [1500]);

      await moviNuevo();
      final b = nuevoServicio();
      await b.iniciarSesion(url: _url, usuario: 'ana', contrasena: 'contraseña segura');
      expect(b.estado.value.error, isNull);
      expect((await DBHelper().obtenerTransacciones()).map((t) => t.montoEnCentimos), [1500]);
      expect(await b.periodosEnServidor(), ['2026-12', '2026-09']);

      expect(await b.cargarPeriodo('2026-09'), greaterThan(0));
      final montos = (await DBHelper().obtenerTransacciones()).map((t) => t.montoEnCentimos).toList()..sort();
      expect(montos, [1500, 4200]);
    });

    test('los ajustes compartidos viajan al otro móvil', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(DBKeys.diaCobro, 25);
      await prefs.setDouble(DBKeys.tasaAhorro, 0.2);
      await nuevoServicio().crearCuenta(
        url: _url,
        invitacion: 'INVITACION',
        usuario: 'ana',
        contrasena: 'contraseña segura',
      );

      await moviNuevo();
      await nuevoServicio().iniciarSesion(url: _url, usuario: 'ana', contrasena: 'contraseña segura');
      final otras = await SharedPreferences.getInstance();
      expect(otras.getInt(DBKeys.diaCobro), 25);
      expect(otras.getDouble(DBKeys.tasaAhorro), 0.2);
    });

    test('contraseña incorrecta: no entra y no guarda nada', () async {
      await nuevoServicio().crearCuenta(
        url: _url,
        invitacion: 'INVITACION',
        usuario: 'ana',
        contrasena: 'contraseña segura',
      );
      await moviNuevo();
      final b = nuevoServicio();
      await expectLater(b.iniciarSesion(url: _url, usuario: 'ana', contrasena: 'otra contraseña'), throwsA(anything));
      expect(await b.conectado, isFalse);
    });

    test('rotar la clave: lo viejo se sigue leyendo con la clave nueva', () async {
      final db = DBHelper();
      await db.insertarTransaccion(_mov(DateTime(2026, 12, 3), 700));
      final secretos = AlmacenSecretosMemoria();
      final a = nuevoServicio(secretos);
      await a.crearCuenta(url: _url, invitacion: 'INVITACION', usuario: 'ana', contrasena: 'contraseña segura');
      final claveVieja = secretos.valores[DBKeys.claveBovedaServidor];

      await a.rotarClave();
      expect(secretos.valores[DBKeys.claveBovedaServidor], isNot(claveVieja));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(DBKeys.generacionClaveServidor), 2);

      // Otro móvil entra después de la rotación y ve los datos
      await moviNuevo();
      final b = nuevoServicio();
      await b.iniciarSesion(url: _url, usuario: 'ana', contrasena: 'contraseña segura');
      expect((await DBHelper().obtenerTransacciones()).map((t) => t.montoEnCentimos), [700]);
    });

    test('cerrar sesión vuelve al modo local y conserva los datos', () async {
      final db = DBHelper();
      await db.insertarTransaccion(_mov(DateTime(2026, 12, 3), 300));
      final a = nuevoServicio();
      await a.crearCuenta(url: _url, invitacion: 'INVITACION', usuario: 'ana', contrasena: 'contraseña segura');
      await a.cerrarSesion();
      expect(await a.conectado, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DBKeys.modoAlmacenamiento), AppStrings.almacenamientoLocal);
      expect((await db.obtenerTransacciones()).length, 1);
    });
  });
}
