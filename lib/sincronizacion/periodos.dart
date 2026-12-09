import 'package:presupuesto_familiar/constants/app_strings.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';

// Mes ('AAAA-MM') al que pertenece una fecha. Es lo único que el servidor ve de cada cambio.
String periodoDeFecha(DateTime fecha) => '${fecha.year}-${fecha.month.toString().padLeft(2, '0')}';

// Mes de una fila sincronizable. Lo que el móvil necesita siempre (ahorros, inversiones, ajustes)
// va a [AppStrings.periodoFijo]; el resto de movimientos, al mes de su fecha.
String periodoDeFila(String tabla, Map<String, Object?> fila) {
  if (tabla != DBKeys.tableTransacciones) return AppStrings.periodoFijo;
  if (fila[DBKeys.columnTarro] == AppStrings.ahorro) return AppStrings.periodoFijo;
  final fecha = DateTime.tryParse('${fila[DBKeys.columnFecha]}');
  return fecha == null ? AppStrings.periodoFijo : periodoDeFecha(fecha);
}

// Inicio del periodo presupuestario anterior al actual (los periodos empiezan el día de cobro).
// El móvil guarda desde aquí: el periodo en curso y el anterior, que hace falta para cerrar el remanente.
DateTime inicioCache(DateTime ahora, int diaCobro) {
  DateTime cobro(int anio, int mes) {
    final dias = DateTime(anio, mes + 1, 0).day;
    return DateTime(anio, mes, diaCobro > dias ? dias : diaCobro);
  }

  final esteMes = cobro(ahora.year, ahora.month);
  final inicioActual = ahora.isBefore(esteMes) ? cobro(ahora.year, ahora.month - 1) : esteMes;
  return cobro(inicioActual.year, inicioActual.month - 1);
}

// Meses (del servidor) que el móvil guarda: «fijos» y los que tocan desde [desde] hasta [ahora]
List<String> periodosEnCache(DateTime desde, DateTime ahora) {
  final periodos = <String>[AppStrings.periodoFijo];
  var mes = DateTime(desde.year, desde.month);
  while (!mes.isAfter(DateTime(ahora.year, ahora.month))) {
    periodos.add(periodoDeFecha(mes));
    mes = DateTime(mes.year, mes.month + 1);
  }
  return periodos;
}

// Mes anterior a uno dado ('2026-01' → '2025-12'), para ir pidiendo meses viejos al servidor
String periodoAnterior(String periodo) {
  final partes = periodo.split('-');
  final fecha = DateTime(int.parse(partes[0]), int.parse(partes[1]) - 1);
  return periodoDeFecha(fecha);
}
