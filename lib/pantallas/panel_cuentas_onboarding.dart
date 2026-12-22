import 'package:flutter/material.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/l10n/app_localizations.dart';
import 'package:presupuesto_familiar/pantallas/campo_banco.dart';
import 'package:presupuesto_familiar/pantallas/conectar_banco.dart';
import 'package:presupuesto_familiar/pantallas/pantalla_cuentas_ahorro.dart';
import 'package:presupuesto_familiar/servicios/servicio_cuentas_ahorro.dart';
import 'package:presupuesto_familiar/utilidades/moneda.dart';

// Paso «Bancos y ahorro» de la bienvenida: cuentas con su saldo de hoy y, si se quiere, conexión con el banco.
// Las cuentas se guardan al momento con el mismo diálogo y servicio que en Configuración.
// Sin cuentas, se pide solo cuánto hay ahorrado (el controlador es de la pantalla, que lo libera).
class PanelCuentasOnboarding extends StatefulWidget {
  final TextEditingController ahorroController;
  const PanelCuentasOnboarding({super.key, required this.ahorroController});

  @override
  State<PanelCuentasOnboarding> createState() => _PanelCuentasOnboardingState();
}

class _PanelCuentasOnboardingState extends State<PanelCuentasOnboarding> {
  List<CuentaBancaria> _cuentas = [];

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    final cuentas = await ServicioCuentasAhorro.cargarTodas();
    if (mounted) setState(() => _cuentas = cuentas);
  }

  // La primera suele ser donde entra la nómina y se queda lo que sobra; las siguientes, de ahorro
  Future<void> _anadir() async {
    final tipo = _cuentas.isEmpty ? TipoCuenta.mixta : TipoCuenta.ahorro;
    if (await mostrarDialogoCuentaAhorro(context, tipo: tipo) != null) _cargar();
  }

  Future<void> _editar(CuentaBancaria cuenta) async {
    if (await mostrarDialogoCuentaAhorro(context, editar: cuenta) != null) _cargar();
  }

  Future<void> _conectar(CuentaBancaria cuenta) async {
    await conectarCuentaConBanco(context, cuenta);
    _cargar();
  }

  Future<void> _borrar(CuentaBancaria cuenta) async {
    await ServicioCuentasAhorro.eliminar(cuenta.id);
    _cargar();
  }

  String _uso(AppLocalizations l10n, TipoCuenta tipo) => switch (tipo) {
        TipoCuenta.corriente => l10n.usoGasto,
        TipoCuenta.ahorro => l10n.ahorro,
        TipoCuenta.mixta => l10n.usoAmbos,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final esquema = Theme.of(context).colorScheme;
    final moneda = Moneda.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ElevatedButton.icon(
          onPressed: _anadir,
          icon: const Icon(Icons.add),
          label: Text(l10n.anadirCuenta),
          style: ElevatedButton.styleFrom(backgroundColor: esquema.primaryContainer, foregroundColor: esquema.onPrimaryContainer),
        ),
        const SizedBox(height: AppNumbers.paddingStandard),
        if (_cuentas.isEmpty) ...[
          Text(l10n.ningunaCuentaOnboarding, textAlign: TextAlign.center, style: TextStyle(color: esquema.onSurfaceVariant)),
          const SizedBox(height: AppNumbers.paddingLargo),
          TextField(
            controller: widget.ahorroController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: l10n.ahorroActualOpcional,
              helperText: l10n.ahorroActualAyuda,
              helperMaxLines: 3,
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.savings),
              suffixText: moneda.simbolo,
            ),
          ),
        ],
        for (final cuenta in _cuentas)
          Card(
            child: ListTile(
              leading: AvatarBanco(banco: cuenta.bancoCatalogo),
              title: Text(cuenta.nombreCompleto, overflow: TextOverflow.ellipsis),
              subtitle: Text([
                _uso(l10n, cuenta.tipo),
                if (cuenta.conectada) l10n.conectadaConBanco,
              ].join(' · ')),
              onTap: () => _editar(cuenta),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (cuenta.saldo != null) Text(moneda.formatear(cuenta.saldo!), style: const TextStyle(fontWeight: FontWeight.bold)),
                  // A la vista: conectar es lo que pidieron los testers en este paso
                  if (!cuenta.conectada)
                    IconButton(
                      icon: Icon(Icons.link, color: esquema.primary),
                      tooltip: l10n.conectarConBanco,
                      onPressed: () => _conectar(cuenta),
                    ),
                  IconButton(
                    icon: Icon(Icons.delete, color: esquema.onSurfaceVariant),
                    tooltip: l10n.borrar,
                    onPressed: () => _borrar(cuenta),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
