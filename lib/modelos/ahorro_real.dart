import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/modelos/division_presupuesto.dart';
import 'package:presupuesto_familiar/modelos/transaccion.dart';
import 'package:presupuesto_familiar/servicios/servicio_cuentas_ahorro.dart';

// Ahorro de una cuenta tal como está en el banco.
// Si la cuenta tiene un saldo del banco (conectada o escrito a mano), ese saldo manda sobre la suma de los
// apuntes de Ahorro. Y si en esa cuenta también vive el dinero del mes (es la única cuenta, o el usuario
// dijo que sirve para gastos y ahorro), se le resta lo que queda del Presupuesto Mensual: eso aún no es
// ahorro. Al cerrar el mes, el remanente deja de restarse y pasa a contar como ahorro.
class AhorroReal {
  final double total;
  final double? enBanco; // Suma de los saldos del banco usados; null si ninguna cuenta tiene saldo
  final double delMes; // Lo que se ha restado por ser dinero del mes en curso

  const AhorroReal(this.total, this.enBanco, this.delMes);

  // La cuenta donde vive también el dinero del mes. Con una sola cuenta, esa. Con varias, la que el
  // usuario marcó para gastos y ahorro a la vez (si hay varias así, la principal: el mes se resta una vez).
  static String? cuentaDelMes(List<CuentaBancaria> todas) {
    if (todas.length == 1) return todas.single.id;
    final mixtas = todas.where((c) => c.tipo == TipoCuenta.mixta);
    return (mixtas.where((c) => c.principal).firstOrNull ?? mixtas.firstOrNull)?.id;
  }

  // [cuentas]: las que se muestran (una o todas). [saldoApuntes]: suma de los apuntes de Ahorro de cada una.
  // [mensual]: movimientos del Presupuesto Mensual, para saber lo que quedaba del mes el día del saldo.
  static AhorroReal calcular({
    required List<CuentaBancaria> cuentas,
    required String? cuentaDelMes,
    required double Function(String id) saldoApuntes,
    required List<Transaccion> mensual,
  }) {
    double total = 0;
    double? enBanco;
    double delMes = 0;
    for (final c in cuentas) {
      final saldo = c.saldo;
      if (saldo == null) {
        total += saldoApuntes(c.id);
        continue;
      }
      enBanco = (enBanco ?? 0) + saldo;
      var ahorro = saldo;
      if (c.id == cuentaDelMes) {
        // Lo que quedaba del mes el día de ese saldo: lo apuntado después aún no está en el banco
        final restante = restanteDelMes(mensual, hasta: c.saldoFecha);
        if (restante > 0) {
          ahorro -= restante;
          delMes += restante;
        }
      }
      total += ahorro;
    }
    return AhorroReal(total, enBanco, delMes);
  }

  // Dinero que queda en el Presupuesto Mensual (en euros) contando lo apuntado hasta ese día incluido
  static double restanteDelMes(List<Transaccion> mensual, {DateTime? hasta}) {
    final limite = hasta == null ? null : DateTime(hasta.year, hasta.month, hasta.day + 1);
    final hastaEseDia = limite == null ? mensual : mensual.where((t) => t.fecha.isBefore(limite)).toList();
    return DivisionPresupuesto.saldoDesdeUltimoCierre(hastaEseDia) / AppNumbers.centimosEnEuro;
  }
}
