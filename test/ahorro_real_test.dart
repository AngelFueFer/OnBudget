import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:presupuesto_familiar/constants/app_strings.dart';
import 'package:presupuesto_familiar/modelos/ahorro_real.dart';
import 'package:presupuesto_familiar/modelos/transaccion.dart';
import 'package:presupuesto_familiar/servicios/servicio_cuentas_ahorro.dart';

Transaccion _mensual(int centimos, DateTime fecha, {bool ingreso = false, String categoria = 'Comida'}) => Transaccion(
  montoEnCentimos: centimos,
  concepto: 'x',
  fecha: fecha,
  categoria: categoria,
  esIngreso: ingreso,
  tarroDestino: AppStrings.cuentaMensual,
);

void main() {
  final unaCuenta = CuentaBancaria(
    id: 'a',
    nombre: 'Cuenta',
    principal: true,
    saldo: 3000,
    saldoFecha: DateTime(2026, 12, 9),
  );
  // Quedan 400 € del mes: 1000 de presupuesto menos 600 gastados
  final mes = [_mensual(100000, DateTime(2026, 12, 1), ingreso: true), _mensual(60000, DateTime(2026, 12, 5))];

  double apuntes(String id) => 500;

  test('con una sola cuenta, el ahorro es el saldo del banco menos lo que queda del mes', () {
    final cuentaDelMes = AhorroReal.cuentaDelMes([unaCuenta]);
    expect(cuentaDelMes, 'a');
    final r = AhorroReal.calcular(
      cuentas: [unaCuenta],
      cuentaDelMes: cuentaDelMes,
      saldoApuntes: apuntes,
      mensual: mes,
    );
    expect((r.total, r.enBanco, r.delMes), (2600.0, 3000.0, 400.0));
  });

  test('lo apuntado después del saldo del banco no cambia el ahorro (aún no está en el banco)', () {
    final conGastoNuevo = [...mes, _mensual(5000, DateTime(2026, 12, 10))];
    final r = AhorroReal.calcular(
      cuentas: [unaCuenta],
      cuentaDelMes: 'a',
      saldoApuntes: apuntes,
      mensual: conGastoNuevo,
    );
    expect(r.total, 2600.0);
  });

  test('al cerrar el mes el remanente deja de restarse y cuenta como ahorro', () {
    final cerrado = [
      ...mes,
      _mensual(40000, DateTime(2026, 12, 31), categoria: AppStrings.categoriaRemanente),
      _mensual(100000, DateTime(2027, 1, 1), ingreso: true),
    ];
    final cuenta = unaCuenta.copiar(saldo: 4000, saldoFecha: DateTime(2027, 1, 1));
    // En el banco 4000: 3000 de antes + 1000 de la nómina nueva, de la que todo es del mes
    final r = AhorroReal.calcular(cuentas: [cuenta], cuentaDelMes: 'a', saldoApuntes: apuntes, mensual: cerrado);
    expect((r.total, r.delMes), (3000.0, 1000.0));
  });

  test('si el mes va en negativo no se suma nada al ahorro', () {
    final enRojo = [_mensual(20000, DateTime(2026, 12, 3))];
    final r = AhorroReal.calcular(cuentas: [unaCuenta], cuentaDelMes: 'a', saldoApuntes: apuntes, mensual: enRojo);
    expect((r.total, r.delMes), (3000.0, 0.0));
  });

  test('con cuenta corriente aparte, la de ahorro muestra su saldo tal cual', () {
    final corriente = CuentaBancaria(id: 'c', nombre: 'Nómina', tipo: TipoCuenta.corriente);
    expect(AhorroReal.cuentaDelMes([corriente, unaCuenta]), isNull);
    final r = AhorroReal.calcular(cuentas: [unaCuenta], cuentaDelMes: null, saldoApuntes: apuntes, mensual: mes);
    expect(r.total, 3000.0);
  });

  test('con varias cuentas, el mes solo se resta de la marcada para gastos y ahorro', () {
    final ahorro = CuentaBancaria(id: 'b', nombre: 'Hucha', saldo: 1000, saldoFecha: DateTime(2026, 12, 9));
    // Sin decir para qué es cada una, no se resta nada (la app pregunta)
    expect(AhorroReal.cuentaDelMes([unaCuenta, ahorro]), isNull);
    final mixta = unaCuenta.copiar(tipo: TipoCuenta.mixta);
    final delMes = AhorroReal.cuentaDelMes([mixta, ahorro]);
    expect(delMes, 'a');
    final r = AhorroReal.calcular(cuentas: [mixta, ahorro], cuentaDelMes: delMes, saldoApuntes: apuntes, mensual: mes);
    // 3000 + 1000 en el banco, menos los 400 que quedan del mes, una sola vez
    expect((r.total, r.enBanco, r.delMes), (3600.0, 4000.0, 400.0));
  });

  test('si todas son de gastos y ahorro, el mes se resta una vez de la principal', () {
    final otra = CuentaBancaria(
      id: 'b',
      nombre: 'Otra',
      tipo: TipoCuenta.mixta,
      saldo: 1000,
      saldoFecha: DateTime(2026, 12, 9),
    );
    final principal = unaCuenta.copiar(tipo: TipoCuenta.mixta);
    final delMes = AhorroReal.cuentaDelMes([otra, principal]);
    expect(delMes, 'a');
    final r = AhorroReal.calcular(
      cuentas: [otra, principal],
      cuentaDelMes: delMes,
      saldoApuntes: apuntes,
      mensual: mes,
    );
    expect(r.total, 3600.0);
  });

  test('el uso de la cuenta se guarda y una versión antigua lo lee como ahorro', () {
    final mixta = unaCuenta.copiar(tipo: TipoCuenta.mixta);
    expect(CuentaBancaria.fromJson(mixta.toJson()).tipo, TipoCuenta.mixta);
    expect(CuentaBancaria.fromJson({...mixta.toJson(), 'tipo': 'otro'}).tipo, TipoCuenta.ahorro);
    expect((mixta.esAhorro, mixta.esGasto), (true, true));
  });

  test('sin saldo del banco se usa la suma de los apuntes, como siempre', () {
    final sinSaldo = CuentaBancaria(id: 'b', nombre: 'Hucha');
    final r = AhorroReal.calcular(
      cuentas: [sinSaldo, unaCuenta],
      cuentaDelMes: 'a',
      saldoApuntes: apuntes,
      mensual: mes,
    );
    expect((r.total, r.enBanco), (3100.0, 3000.0));
  });

  test('al elegir el uso de cada cuenta se recuerda y la principal sigue siendo de ahorro', () async {
    SharedPreferences.setMockInitialValues({});
    ServicioCuentasAhorro.reasignarMovimientos = (desde, hacia) async => 0; // sin base de datos
    final a = await ServicioCuentasAhorro.anadir('Nómina', 'ING');
    final b = await ServicioCuentasAhorro.anadir('Hucha', 'ING');
    expect(await ServicioCuentasAhorro.faltaElegirUso(), isTrue);
    await ServicioCuentasAhorro.guardarUsos({a.id: TipoCuenta.corriente, b.id: TipoCuenta.ahorro});
    expect(await ServicioCuentasAhorro.faltaElegirUso(), isFalse);
    final todas = await ServicioCuentasAhorro.cargarTodas();
    expect(todas.firstWhere((c) => c.principal).id, b.id);
  });
}
