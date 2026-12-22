import 'package:presupuesto_familiar/base_datos/db_helper.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/constants/app_strings.dart';
import 'package:presupuesto_familiar/modelos/transaccion.dart';
import 'package:presupuesto_familiar/servicios/servicio_cuentas_ahorro.dart';

// Lo que el usuario ya tenía ahorrado al empezar (paso «Bancos y ahorro» de la bienvenida).
// Solo se apunta si no añadió cuentas: con cuentas manda su saldo y se contaría dos veces.
class ServicioAhorroInicial {
  // Se puede sustituir en los tests
  static Future<int> Function(Transaccion) insertar = (t) => DBHelper().insertarTransaccion(t);

  // Texto del campo → céntimos; null si está vacío, no es un número o no es positivo
  static int? centimosDe(String texto) {
    final importe = double.tryParse(texto.replaceAll(',', '.').trim());
    if (importe == null || importe <= 0) return null;
    return (importe * AppNumbers.centimosEnEuro).round();
  }

  // Ingreso en Ahorro, sin cuenta: si luego se crea la primera cuenta de ahorro, pasa a ella
  static Transaccion crear(int centimos, DateTime fecha) => Transaccion(
        montoEnCentimos: centimos,
        concepto: AppStrings.conceptoAhorroInicial,
        fecha: fecha,
        categoria: AppStrings.categoriaGeneral,
        esIngreso: true,
        tarroDestino: AppStrings.ahorro,
      );

  // Devuelve true si se apuntó
  static Future<bool> guardar(String texto, {DateTime? fecha}) async {
    final centimos = centimosDe(texto);
    if (centimos == null) return false;
    if ((await ServicioCuentasAhorro.cargarTodas()).isNotEmpty) return false;
    await insertar(crear(centimos, fecha ?? DateTime.now()));
    return true;
  }
}
