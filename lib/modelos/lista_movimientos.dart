import 'package:presupuesto_familiar/modelos/transaccion.dart';

// Fila de la lista de movimientos: o un separador de mes o un movimiento
sealed class FilaMovimientos {
  const FilaMovimientos();
}

class SeparadorMes extends FilaMovimientos {
  final DateTime mes; // Día 1 del mes
  const SeparadorMes(this.mes);
}

class FilaMovimiento extends FilaMovimientos {
  final Transaccion transaccion;
  const FilaMovimiento(this.transaccion);
}

// Movimientos del más reciente al más antiguo por fecha (no por cuándo se apuntaron: lo que llega
// del banco puede ser de días atrás), con un separador al empezar cada mes.
// A igualdad de fecha, el último apuntado va primero.
List<FilaMovimientos> filasPorMes(List<Transaccion> movimientos) {
  final ordenados = [...movimientos]
    ..sort((a, b) {
      final porFecha = b.fecha.compareTo(a.fecha);
      return porFecha != 0 ? porFecha : (b.id ?? 0).compareTo(a.id ?? 0);
    });
  final filas = <FilaMovimientos>[];
  DateTime? mesActual;
  for (final t in ordenados) {
    final mes = DateTime(t.fecha.year, t.fecha.month);
    if (mes != mesActual) {
      filas.add(SeparadorMes(mes));
      mesActual = mes;
    }
    filas.add(FilaMovimiento(t));
  }
  return filas;
}
