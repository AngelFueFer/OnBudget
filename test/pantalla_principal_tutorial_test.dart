import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:presupuesto_familiar/base_datos/db_helper.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';
import 'package:presupuesto_familiar/l10n/app_localizations.dart';
import 'package:presupuesto_familiar/pantallas/pantalla_principal.dart';

// La pantalla principal real, con base de datos de verdad: el tutorial sale solo al abrirla
// la primera vez y no vuelve a salir después.
void main() {
  late Directory carpeta;

  setUpAll(() {
    sqfliteFfiInit();
    DBHelper.fabricaBaseDatos = databaseFactoryFfi;
  });

  setUp(() async {
    carpeta = await Directory.systemTemp.createTemp('presupuesto_tutorial');
    DBHelper.rutaBaseDatos = p.join(carpeta.path, 'presupuesto.db');
  });

  tearDown(() async {
    await DBHelper().cerrar();
    await carpeta.delete(recursive: true);
  });

  Future<void> abrirPantalla(WidgetTester tester) async {
    // Sin almacén seguro en los tests: responde vacío
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (llamada) async => null,
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.idiomasSoportados,
          locale: const Locale('es'),
          home: const PantallaPrincipal(),
        ),
      );
      // La base de datos va en otro hilo: se deja correr el tiempo real mientras se pinta
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
      }
    });
  }

  testWidgets('al abrir la app por primera vez sale el tutorial y queda marcado como visto', (tester) async {
    SharedPreferences.setMockInitialValues({DBKeys.esPrimeraVez: false, DBKeys.gastoMensual: 1000.0, DBKeys.nominaMensual: 2000.0});
    await abrirPantalla(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('es'));
    expect(find.text(l10n.tutorialPresupuestoTitulo), findsOneWidget);
    expect((await SharedPreferences.getInstance()).getBool(DBKeys.tutorialPrincipalVisto), isTrue);
  });

  testWidgets('si ya se vio, no vuelve a salir', (tester) async {
    SharedPreferences.setMockInitialValues({DBKeys.esPrimeraVez: false, DBKeys.tutorialPrincipalVisto: true});
    await abrirPantalla(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('es'));
    expect(find.text(l10n.tutorialPresupuestoTitulo), findsNothing);
  });
}
