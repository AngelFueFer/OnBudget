import 'package:flutter/material.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/l10n/app_localizations.dart';
import 'package:presupuesto_familiar/servicios/servicio_cuentas_ahorro.dart';

// Botones para elegir para qué se usa una cuenta: gastos, ahorro o las dos cosas
Widget selectorUsoCuenta(AppLocalizations l10n, TipoCuenta valor, ValueChanged<TipoCuenta> cambiar) {
  return SegmentedButton<TipoCuenta>(
    segments: [
      ButtonSegment(value: TipoCuenta.corriente, label: Text(l10n.usoGasto)),
      ButtonSegment(value: TipoCuenta.ahorro, label: Text(l10n.ahorro)),
      ButtonSegment(value: TipoCuenta.mixta, label: Text(l10n.usoAmbos)),
    ],
    selected: {valor},
    showSelectedIcon: false,
    onSelectionChanged: (s) => cambiar(s.first),
  );
}

// Con varias cuentas, el usuario dice para qué es cada una. Así el ahorro resta el dinero del mes
// solo de la cuenta donde vive. Devuelve true si se guardó.
Future<bool> mostrarDialogoUsoCuentas(BuildContext context) async {
  final cuentas = await ServicioCuentasAhorro.cargarTodas();
  if (!context.mounted) return false;
  final guardado = await showDialog<bool>(
    context: context,
    builder: (context) => _DialogoUsoCuentas(cuentas: cuentas),
  );
  return guardado ?? false;
}

class _DialogoUsoCuentas extends StatefulWidget {
  final List<CuentaBancaria> cuentas;
  const _DialogoUsoCuentas({required this.cuentas});

  @override
  State<_DialogoUsoCuentas> createState() => _DialogoUsoCuentasState();
}

class _DialogoUsoCuentasState extends State<_DialogoUsoCuentas> {
  late final Map<String, TipoCuenta> _usos = {for (final c in widget.cuentas) c.id: c.tipo};

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.usoCuentasTitulo),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.usoCuentasExplicacion, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            for (final c in widget.cuentas) ...[
              const SizedBox(height: AppNumbers.paddingStandard),
              Text(c.nombreCompleto, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: AppNumbers.paddingCorto),
              selectorUsoCuenta(l10n, _usos[c.id]!, (t) => setState(() => _usos[c.id] = t)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.cancelar)),
        FilledButton(
          onPressed: () async {
            final navegador = Navigator.of(context);
            await ServicioCuentasAhorro.guardarUsos(_usos);
            navegador.pop(true);
          },
          child: Text(l10n.guardar),
        ),
      ],
    );
  }
}
