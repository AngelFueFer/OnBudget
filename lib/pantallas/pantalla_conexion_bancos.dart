import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:presupuesto_familiar/constants/app_colors.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';
import 'package:presupuesto_familiar/l10n/app_localizations.dart';
import 'package:presupuesto_familiar/pantallas/tutorial_foco.dart';
import 'package:presupuesto_familiar/servicios/open_banking/config_open_banking.dart';
import 'package:presupuesto_familiar/servicios/open_banking/proveedor_bancario.dart';

// Configuración > Conexión con los bancos (Open Banking). Misma estructura que Conexión con los mercados.
class PantallaConexionBancos extends StatefulWidget {
  const PantallaConexionBancos({super.key});

  @override
  State<PantallaConexionBancos> createState() => _PantallaConexionBancosState();
}

class _PantallaConexionBancosState extends State<PantallaConexionBancos> {
  late final TextEditingController _id = TextEditingController(text: ConfigOpenBanking.idAplicacion);
  late final TextEditingController _clave = TextEditingController(text: ConfigOpenBanking.clavePrivada);
  late final TextEditingController _url = TextEditingController(text: ConfigOpenBanking.urlVuelta);
  late final TextEditingController _pais = TextEditingController(text: ConfigOpenBanking.pais);
  TipoProveedor _proveedor = ConfigOpenBanking.proveedor;
  bool _mostrarClave = false;
  bool _probando = false;

  // Lo que señala el tutorial de esta pantalla
  final GlobalKey _claveAyuda = GlobalKey();
  final GlobalKey _claveId = GlobalKey();
  final GlobalKey _claveClave = GlobalKey();
  final GlobalKey _claveUrl = GlobalKey();
  final GlobalKey _clavePais = GlobalKey();
  final GlobalKey _claveBotones = GlobalKey();

  @override
  void initState() {
    super.initState();
    // La primera vez que se abre, se explica paso a paso
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(DBKeys.tutorialBancoVisto) ?? false) return;
      await prefs.setBool(DBKeys.tutorialBancoVisto, true);
      // Si no llegó a verse ningún paso, sale la próxima vez que se abra la pantalla
      if (mounted && !await _mostrarTutorial()) await prefs.setBool(DBKeys.tutorialBancoVisto, false);
    });
  }

  Future<bool> _mostrarTutorial() {
    final l10n = AppLocalizations.of(context);
    FocusScope.of(context).unfocus();
    // Los campos de abajo pueden quedar fuera de la pantalla: se desplaza hasta ellos antes de señalarlos
    Future<void> verA(GlobalKey clave) async {
      final contexto = clave.currentContext;
      if (contexto != null) await Scrollable.ensureVisible(contexto, duration: const Duration(milliseconds: 300), alignment: 0.3);
    }

    return mostrarTutorial(context, [
      PasoTutorial(objetivos: [_claveAyuda], titulo: l10n.tutorialBancoQueEsTitulo, texto: l10n.tutorialBancoQueEsTexto, antes: () => verA(_claveAyuda)),
      PasoTutorial(objetivos: [_claveId], titulo: l10n.tutorialBancoIdTitulo, texto: l10n.tutorialBancoIdTexto, antes: () => verA(_claveId)),
      PasoTutorial(objetivos: [_claveClave], titulo: l10n.tutorialBancoClaveTitulo, texto: l10n.tutorialBancoClaveTexto, antes: () => verA(_claveClave)),
      PasoTutorial(
        objetivos: [_claveUrl, _clavePais],
        titulo: l10n.tutorialBancoUrlTitulo,
        texto: l10n.tutorialBancoUrlTexto,
        antes: () => verA(_clavePais),
      ),
      PasoTutorial(objetivos: [_claveBotones], titulo: l10n.tutorialBancoProbarTitulo, texto: l10n.tutorialBancoProbarTexto, antes: () => verA(_claveBotones)),
    ]);
  }

  static const Map<TipoProveedor, String> _nombres = {TipoProveedor.enableBanking: 'Enable Banking'};

  @override
  void dispose() {
    _id.dispose();
    _clave.dispose();
    _url.dispose();
    _pais.dispose();
    super.dispose();
  }

  Future<void> _guardarConfig() => ConfigOpenBanking.guardar(
        proveedor: _proveedor,
        idAplicacion: _id.text,
        clavePrivada: _clave.text,
        urlVuelta: _url.text,
        pais: _pais.text.isEmpty ? 'ES' : _pais.text,
      );

  Future<void> _guardar() async {
    final l10n = AppLocalizations.of(context);
    await _guardarConfig();
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.configuracionGuardada)));
  }

  Future<void> _cargarClave() async {
    final ficheros = await FilePicker.pickFiles(type: FileType.any);
    if (ficheros.isEmpty) return;
    final texto = utf8.decode(await ficheros.first.readAsBytes(), allowMalformed: true);
    if (mounted) setState(() => _clave.text = texto.trim());
  }

  Future<void> _probar() async {
    final l10n = AppLocalizations.of(context);
    final mensajero = ScaffoldMessenger.of(context);
    await _guardarConfig(); // Se prueba lo escrito
    if (!mounted) return;
    setState(() => _probando = true);
    bool correcta;
    try {
      correcta = await ConfigOpenBanking.crear().probarConexion();
    } on ErrorBancario {
      correcta = false;
    }
    if (!mounted) return;
    setState(() => _probando = false);
    mensajero.showSnackBar(SnackBar(
      content: Text(correcta ? l10n.conexionCorrecta : l10n.conexionBancosFallida),
      backgroundColor: correcta ? AppColors.exito : AppColors.error,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.conexionBancos),
        actions: [IconButton(tooltip: l10n.verTutorial, icon: const Icon(Icons.help_outline), onPressed: _mostrarTutorial)],
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppNumbers.paddingStandard),
        children: [
          Text(key: _claveAyuda, l10n.conexionBancosAyuda, style: TextStyle(fontSize: AppNumbers.fontSizeAyuda, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          const SizedBox(height: AppNumbers.paddingStandard),
          DropdownButtonFormField<TipoProveedor>(
            initialValue: _proveedor,
            decoration: InputDecoration(
              labelText: l10n.proveedorBancario,
              prefixIcon: const Icon(Icons.hub),
              border: const OutlineInputBorder(),
            ),
            items: TipoProveedor.values.map((t) => DropdownMenuItem(value: t, child: Text(_nombres[t] ?? t.name))).toList(),
            onChanged: (t) {
              if (t != null) setState(() => _proveedor = t);
            },
          ),
          const SizedBox(height: AppNumbers.paddingMedio),
          TextField(
            key: _claveId,
            controller: _id,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: l10n.idAplicacion,
              prefixIcon: const Icon(Icons.badge),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: AppNumbers.paddingMedio),
          TextField(
            key: _claveClave,
            controller: _clave,
            autocorrect: false,
            enableSuggestions: false,
            obscureText: !_mostrarClave,
            maxLines: _mostrarClave ? 6 : 1,
            decoration: InputDecoration(
              labelText: l10n.clavePrivada,
              prefixIcon: const Icon(Icons.key),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(tooltip: l10n.cargarArchivo, icon: const Icon(Icons.upload_file), onPressed: _cargarClave),
                  IconButton(
                    icon: Icon(_mostrarClave ? Icons.visibility_off : Icons.visibility),
                    tooltip: _mostrarClave ? AppLocalizations.of(context).ocultarClave : AppLocalizations.of(context).mostrarClave,
                    onPressed: () => setState(() => _mostrarClave = !_mostrarClave),
                  ),
                ],
              ),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: AppNumbers.paddingMedio),
          TextField(
            key: _claveUrl,
            controller: _url,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: l10n.urlVuelta,
              helperText: l10n.urlVueltaAyuda,
              helperMaxLines: 2,
              prefixIcon: const Icon(Icons.link),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: AppNumbers.paddingMedio),
          TextField(
            key: _clavePais,
            controller: _pais,
            textCapitalization: TextCapitalization.characters,
            maxLength: 2,
            decoration: InputDecoration(
              labelText: l10n.paisBancos,
              prefixIcon: const Icon(Icons.flag),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: AppNumbers.paddingCorto),
          Row(
            key: _claveBotones,
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _probando ? null : _probar,
                  icon: _probando
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.network_check),
                  label: Text(l10n.probarConexion),
                ),
              ),
              const SizedBox(width: AppNumbers.paddingMedio),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _guardar,
                  icon: const Icon(Icons.save),
                  label: Text(l10n.guardar),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
