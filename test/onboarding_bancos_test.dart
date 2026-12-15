import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:presupuesto_familiar/constants/app_strings.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';
import 'package:presupuesto_familiar/l10n/app_localizations.dart';
import 'package:presupuesto_familiar/modelos/transaccion.dart';
import 'package:presupuesto_familiar/pantallas/panel_cuentas_onboarding.dart';
import 'package:presupuesto_familiar/servicios/servicio_ahorro_inicial.dart';
import 'package:presupuesto_familiar/servicios/servicio_cuentas_ahorro.dart';

Widget _app(Widget hijo) => MaterialApp(
      locale: const Locale('es'),
      supportedLocales: AppLocalizations.idiomasSoportados,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: SingleChildScrollView(child: hijo)),
    );

void main() {
  // Sin base de datos: se registran los apuntes y las reasignaciones
  late List<Transaccion> insertadas;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    insertadas = [];
    ServicioAhorroInicial.insertar = (t) async {
      insertadas.add(t);
      return insertadas.length;
    };
    ServicioCuentasAhorro.reasignarMovimientos = (desde, hacia) async {};
  });

  group('Ahorro inicial de la bienvenida', () {
    test('el texto se pasa a céntimos y se ignora si está vacío, no es número o no es positivo', () {
      expect(ServicioAhorroInicial.centimosDe('1500'), 150000);
      expect(ServicioAhorroInicial.centimosDe(' 1234,56 '), 123456);
      expect(ServicioAhorroInicial.centimosDe('0.1'), 10);
      expect(ServicioAhorroInicial.centimosDe(''), isNull);
      expect(ServicioAhorroInicial.centimosDe('abc'), isNull);
      expect(ServicioAhorroInicial.centimosDe('0'), isNull);
      expect(ServicioAhorroInicial.centimosDe('-20'), isNull);
    });

    test('sin cuentas se apunta como ingreso de Ahorro con el concepto sin traducir', () async {
      final fecha = DateTime(2026, 12, 15);
      expect(await ServicioAhorroInicial.guardar('2500,5', fecha: fecha), isTrue);
      expect(insertadas, hasLength(1));
      final t = insertadas.single;
      expect(t.montoEnCentimos, 250050);
      expect(t.esIngreso, isTrue);
      expect(t.tarroDestino, AppStrings.ahorro);
      expect(t.concepto, 'Ahorro inicial');
      expect(t.cuentaAhorro, isNull); // Pasa a la primera cuenta de ahorro cuando se cree
      expect(t.fecha, fecha);
    });

    test('con cuentas no se apunta: manda su saldo y se contaría dos veces', () async {
      await ServicioCuentasAhorro.anadir('Nómina', 'ING', tipo: TipoCuenta.mixta, saldo: 1800);
      expect(await ServicioAhorroInicial.guardar('2500'), isFalse);
      expect(insertadas, isEmpty);
    });

    test('vacío no apunta nada', () async {
      expect(await ServicioAhorroInicial.guardar(''), isFalse);
      expect(insertadas, isEmpty);
    });

    test('el concepto se muestra traducido en todos los idiomas', () {
      for (final codigo in AppLocalizations.tablasTraduccion.keys) {
        expect(AppLocalizations(codigo).concepto(AppStrings.conceptoAhorroInicial), isNot('ahorroInicial'), reason: codigo);
      }
      expect(AppLocalizations('en').concepto(AppStrings.conceptoAhorroInicial), 'Starting savings');
    });
  });

  group('Paso «Bancos y ahorro»', () {
    testWidgets('sin cuentas pide el ahorro; al añadir una, la muestra con su saldo y se puede conectar', (tester) async {
      final ahorro = TextEditingController();
      addTearDown(ahorro.dispose);
      await tester.pumpWidget(_app(PanelCuentasOnboarding(ahorroController: ahorro)));
      await tester.pumpAndSettle();

      expect(find.text('Todavía no has añadido ninguna cuenta.'), findsOneWidget);
      expect(find.widgetWithText(TextField, '¿Cuánto tienes ahorrado? (opcional)'), findsOneWidget);

      await tester.tap(find.text('Añadir cuenta'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Nombre de la cuenta'), 'Nómina');
      await tester.enterText(find.widgetWithText(TextField, 'Saldo actual (opcional)'), '1800');
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();

      // Con cuentas, el campo suelto desaparece: el ahorro sale de su saldo
      expect(find.widgetWithText(TextField, '¿Cuánto tienes ahorrado? (opcional)'), findsNothing);
      expect(find.text('Nómina'), findsOneWidget);
      expect(find.byTooltip('Conectar con el banco'), findsOneWidget);

      final cuentas = await ServicioCuentasAhorro.cargarTodas();
      expect(cuentas, hasLength(1));
      // La primera es donde entra la nómina y se queda lo que sobra
      expect(cuentas.single.tipo, TipoCuenta.mixta);
      expect(cuentas.single.saldo, 1800);
      expect(cuentas.single.principal, isTrue);

      await tester.tap(find.byTooltip('Borrar'));
      await tester.pumpAndSettle();
      expect(await ServicioCuentasAhorro.cargarTodas(), isEmpty);
      expect(find.widgetWithText(TextField, '¿Cuánto tienes ahorrado? (opcional)'), findsOneWidget);
    });

    test('al terminar con varias cuentas no se vuelve a preguntar su uso, y con una no hace falta', () async {
      await ServicioCuentasAhorro.anadir('Nómina', 'ING', tipo: TipoCuenta.mixta);
      await ServicioCuentasAhorro.confirmarUsosActuales();
      expect((await SharedPreferences.getInstance()).getBool(DBKeys.usoCuentasConfirmado), isNull);

      await ServicioCuentasAhorro.anadir('Hucha', 'ING', tipo: TipoCuenta.ahorro);
      expect(await ServicioCuentasAhorro.faltaElegirUso(), isTrue);
      await ServicioCuentasAhorro.confirmarUsosActuales();
      expect(await ServicioCuentasAhorro.faltaElegirUso(), isFalse);
      // Los usos elegidos al crearlas se mantienen
      final tipos = (await ServicioCuentasAhorro.cargarTodas()).map((c) => c.tipo);
      expect(tipos, [TipoCuenta.mixta, TipoCuenta.ahorro]);
    });
  });
}
