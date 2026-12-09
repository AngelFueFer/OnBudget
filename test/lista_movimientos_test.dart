import 'package:flutter_test/flutter_test.dart';

import 'package:presupuesto_familiar/l10n/app_localizations.dart';
import 'package:presupuesto_familiar/modelos/lista_movimientos.dart';
import 'package:presupuesto_familiar/modelos/transaccion.dart';

Transaccion _mov(int id, DateTime fecha) => Transaccion(
  id: id,
  montoEnCentimos: 100,
  concepto: 'x',
  fecha: fecha,
  categoria: 'General',
  esIngreso: false,
  tarroDestino: 'Cuenta Mensual',
);

void main() {
  test('ordena por fecha y pone un separador al empezar cada mes', () {
    final filas = filasPorMes([
      _mov(3, DateTime(2026, 11, 28)), // llegó del banco después pero es de noviembre
      _mov(1, DateTime(2026, 12, 8)),
      _mov(2, DateTime(2026, 12, 8)),
      _mov(4, DateTime(2026, 12, 4)),
    ]);
    final resumen = filas
        .map((f) => switch (f) {
              SeparadorMes(:final mes) => 'M${mes.month}',
              FilaMovimiento(:final transaccion) => '${transaccion.id}',
            })
        .toList();
    expect(resumen, ['M12', '2', '1', '4', 'M11', '3']);
  });

  test('sin movimientos no hay separadores', () {
    expect(filasPorMes([]), isEmpty);
  });

  test('día y mes de cada movimiento en cada idioma', () {
    final fecha = DateTime(2026, 12, 8);
    expect(AppLocalizations('es').fechaDiaMes(fecha), '8 dic');
    expect(AppLocalizations('en').fechaDiaMes(fecha), 'Dec 8');
    expect(AppLocalizations('ja').fechaDiaMes(fecha), '12月8日');
    expect(AppLocalizations('es').mesAnio(fecha), 'Diciembre 2026');
    expect(AppLocalizations('zh').mesAnio(fecha), '2026年12月');
  });
}
