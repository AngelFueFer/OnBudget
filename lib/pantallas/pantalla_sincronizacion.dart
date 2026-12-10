import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:presupuesto_familiar/constants/app_colors.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/constants/db_keys.dart';
import 'package:presupuesto_familiar/l10n/app_localizations.dart';
import 'package:presupuesto_familiar/sincronizacion/cifrado.dart';
import 'package:presupuesto_familiar/sincronizacion/cliente_servidor.dart';
import 'package:presupuesto_familiar/sincronizacion/servicio_sincronizacion.dart';
import 'package:presupuesto_familiar/utilidades/url_servidor.dart';

// Texto para el usuario de un error de la sincronización (código del servidor o del cifrado)
String mensajeErrorSincronizacion(AppLocalizations l10n, Object error) {
  final codigo = switch (error) {
    ErrorServidor() => error.codigo,
    ExcepcionCifrado() => error.error.name,
    String() => error,
    _ => '$error',
  };
  return switch (codigo) {
    ErrorServidor.sinConexion => l10n.errorSinConexion,
    ErrorServidor.credencialesIncorrectas => l10n.errorCredenciales,
    ErrorServidor.invitacionInvalida => l10n.errorInvitacion,
    ErrorServidor.nombreEnUso => l10n.errorNombreEnUso,
    ErrorServidor.nombreInvalido => l10n.errorNombreInvalido,
    ErrorServidor.demasiadosIntentos => l10n.errorDemasiadosIntentos,
    ErrorServidor.sesionInvalida || ErrorServidor.sinSesion => l10n.errorSesionCaducada,
    ErrorServidor.usuarioNoExiste => l10n.errorUsuarioNoExiste,
    ErrorServidor.soloPropietario => l10n.errorSoloPropietario,
    ErrorServidor.ultimoPropietario => l10n.errorUltimoPropietario,
    ErrorServidor.bovedaNoExiste => l10n.errorBovedaNoExiste,
    _ when codigo == ErrorCifrado.kdfInseguro.name => l10n.errorKdfInseguro,
    _ when codigo == ErrorCifrado.datosDanados.name => l10n.errorDatosDanados,
    _ => l10n.errorServidorGenerico(codigo),
  };
}

String nombreRol(AppLocalizations l10n, String rol) => switch (rol) {
  RolBoveda.lectura => l10n.rolLectura,
  RolBoveda.escritura => l10n.rolEscritura,
  _ => l10n.rolPropietario,
};

// Conectar este móvil a tu propio servidor (entrar o crear cuenta) y, ya conectado,
// ver el estado, sincronizar a mano y compartir el presupuesto con la familia.
// Opción «Quitar» del menú de cada miembro (el resto de opciones son roles)
const String _opcionQuitar = 'quitar';

class PantallaSincronizacion extends StatefulWidget {
  const PantallaSincronizacion({super.key, this.servicio});

  final ServicioSincronizacion? servicio; // Sustituible en tests

  @override
  State<PantallaSincronizacion> createState() => _PantallaSincronizacionState();
}

class _PantallaSincronizacionState extends State<PantallaSincronizacion> {
  late final ServicioSincronizacion _servicio = widget.servicio ?? ServicioSincronizacion.instancia;

  final _urlController = TextEditingController();
  final _usuarioController = TextEditingController();
  final _contrasenaController = TextEditingController();
  final _repetirController = TextEditingController();
  final _invitacionController = TextEditingController();
  final _nuevoMiembroController = TextEditingController(); // Diálogo «Añadir persona»

  bool _cargando = true;
  bool _conectado = false;
  bool _crearCuenta = false;
  bool _trabajando = false;
  String? _error;
  String? _usuario;
  List<({String usuario, String rol})>? _miembros;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  @override
  void dispose() {
    _urlController.dispose();
    _usuarioController.dispose();
    _contrasenaController.dispose();
    _repetirController.dispose();
    _invitacionController.dispose();
    _nuevoMiembroController.dispose();
    super.dispose();
  }

  Future<void> _cargar() async {
    final prefs = await SharedPreferences.getInstance();
    _urlController.text = prefs.getString(DBKeys.urlServidor) ?? '';
    final conectado = await _servicio.conectado;
    final usuario = await _servicio.usuario;
    if (!mounted) return;
    setState(() {
      _conectado = conectado;
      _usuario = usuario;
      _cargando = false;
    });
    if (conectado) _cargarMiembros();
  }

  Future<void> _cargarMiembros() async {
    try {
      final miembros = await _servicio.miembros();
      if (mounted) setState(() => _miembros = miembros);
    } catch (e) {
      if (mounted) setState(() => _error = mensajeErrorSincronizacion(AppLocalizations.of(context), e));
    }
  }

  // --- Entrar o crear cuenta ---

  Future<void> _conectar() async {
    final l10n = AppLocalizations.of(context);
    final url = UrlServidor.normalizar(_urlController.text);
    final usuario = _usuarioController.text.trim();
    final contrasena = _contrasenaController.text;
    String? error;
    if (url == null) {
      error = l10n.urlServidorInvalida;
    } else if (_crearCuenta && contrasena.length < AppNumbers.longitudMinimaContrasenaMaestra) {
      error = l10n.contrasenaCorta('${AppNumbers.longitudMinimaContrasenaMaestra}');
    } else if (_crearCuenta && contrasena != _repetirController.text) {
      error = l10n.contrasenasNoCoinciden;
    } else if (usuario.isEmpty || contrasena.isEmpty || (_crearCuenta && _invitacionController.text.trim().isEmpty)) {
      error = l10n.errorCredenciales;
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _trabajando = true;
      _error = null;
    });
    try {
      if (_crearCuenta) {
        await _servicio.crearCuenta(
          url: url!,
          invitacion: _invitacionController.text.trim(),
          usuario: usuario,
          contrasena: contrasena,
        );
      } else {
        await _servicio.iniciarSesion(url: url!, usuario: usuario, contrasena: contrasena);
      }
      _contrasenaController.clear();
      _repetirController.clear();
      _invitacionController.clear();
      await _cargar();
    } catch (e) {
      if (mounted) setState(() => _error = mensajeErrorSincronizacion(l10n, e));
    } finally {
      if (mounted) setState(() => _trabajando = false);
    }
  }

  Future<void> _cerrarSesion() async {
    final l10n = AppLocalizations.of(context);
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.cerrarSesionServidor),
        content: Text(l10n.cerrarSesionAviso),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.cancelar)),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(l10n.cerrarSesionServidor)),
        ],
      ),
    );
    if (confirmar != true) return;
    await _servicio.cerrarSesion();
    if (!mounted) return;
    setState(() {
      _conectado = false;
      _miembros = null;
      _usuario = null;
    });
  }

  // --- Compartir ---

  Future<void> _accion(Future<void> Function() tarea) async {
    setState(() {
      _trabajando = true;
      _error = null;
    });
    try {
      await tarea();
      await _cargarMiembros();
    } catch (e) {
      if (mounted) setState(() => _error = mensajeErrorSincronizacion(AppLocalizations.of(context), e));
    } finally {
      if (mounted) setState(() => _trabajando = false);
    }
  }

  Future<void> _anadirPersona() async {
    final l10n = AppLocalizations.of(context);
    _nuevoMiembroController.clear();
    var rol = RolBoveda.escritura;
    final datos = await showDialog<({String usuario, String rol})>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogo) => AlertDialog(
          title: Text(l10n.anadirPersona),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _nuevoMiembroController,
                autocorrect: false,
                autofocus: true,
                decoration: InputDecoration(labelText: l10n.usuarioServidor, prefixIcon: const Icon(Icons.person)),
              ),
              const SizedBox(height: AppNumbers.paddingMedio),
              DropdownButtonFormField<String>(
                initialValue: rol,
                items: [
                  for (final r in RolBoveda.todos) DropdownMenuItem(value: r, child: Text(nombreRol(l10n, r))),
                ],
                onChanged: (r) => setDialogo(() => rol = r ?? rol),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.cancelar)),
            TextButton(
              onPressed: () {
                final u = _nuevoMiembroController.text.trim().toLowerCase();
                if (u.isNotEmpty) Navigator.pop(context, (usuario: u, rol: rol));
              },
              child: Text(l10n.anadir),
            ),
          ],
        ),
      ),
    );
    if (datos == null || !mounted) return;
    // Antes de compartir, comprobar en persona la huella de su clave pública
    final String huella;
    final String miHuella;
    try {
      huella = await _servicio.huellaDe(datos.usuario);
      miHuella = await _servicio.miHuella();
    } catch (e) {
      if (mounted) setState(() => _error = mensajeErrorSincronizacion(l10n, e));
      return;
    }
    if (!mounted) return;
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.huellaSeguridad),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              huella,
              style: const TextStyle(fontFamily: 'monospace', fontSize: AppNumbers.fontSizeSubtitulo, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: AppNumbers.paddingMedio),
            Text(l10n.comprobarHuella(datos.usuario)),
            const SizedBox(height: AppNumbers.paddingMedio),
            Text(l10n.miHuella(miHuella), style: const TextStyle(fontSize: AppNumbers.fontSizeAyuda)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.cancelar)),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(l10n.coincidenCompartir)),
        ],
      ),
    );
    if (confirmar == true) await _accion(() => _servicio.compartir(datos.usuario, datos.rol));
  }

  Future<void> _quitar(String usuario) async {
    final l10n = AppLocalizations.of(context);
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.quitarDeBoveda),
        content: Text(l10n.quitarMiembroAviso(usuario)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(l10n.cancelar)),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(l10n.quitarDeBoveda)),
        ],
      ),
    );
    if (confirmar == true) await _accion(() => _servicio.quitarMiembro(usuario));
  }

  // --- Vista ---

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.sincronizacion)),
      body: _cargando
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(AppNumbers.paddingStandard),
              children: [
                if (_error != null) ...[
                  Text(_error!, style: const TextStyle(color: AppColors.error)),
                  const SizedBox(height: AppNumbers.paddingMedio),
                ],
                ...(_conectado ? _vistaConectado(l10n) : _vistaFormulario(l10n)),
              ],
            ),
    );
  }

  List<Widget> _vistaFormulario(AppLocalizations l10n) {
    final ayuda = TextStyle(fontSize: AppNumbers.fontSizeAyuda, color: Theme.of(context).colorScheme.onSurfaceVariant);
    return [
      Text(l10n.sincronizacionDescripcion, style: ayuda),
      const SizedBox(height: AppNumbers.paddingStandard),
      SegmentedButton<bool>(
        segments: [
          ButtonSegment(value: false, label: Text(l10n.entrar), icon: const Icon(Icons.login)),
          ButtonSegment(value: true, label: Text(l10n.crearCuenta), icon: const Icon(Icons.person_add)),
        ],
        selected: {_crearCuenta},
        onSelectionChanged: _trabajando ? null : (v) => setState(() => _crearCuenta = v.first),
      ),
      const SizedBox(height: AppNumbers.paddingStandard),
      TextField(
        controller: _urlController,
        keyboardType: TextInputType.url,
        autocorrect: false,
        decoration: InputDecoration(labelText: l10n.urlServidor, hintText: 'https://', prefixIcon: const Icon(Icons.link)),
      ),
      const SizedBox(height: AppNumbers.paddingMedio),
      if (_crearCuenta) ...[
        TextField(
          controller: _invitacionController,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(labelText: l10n.codigoInvitacion, prefixIcon: const Icon(Icons.vpn_key)),
        ),
        const SizedBox(height: AppNumbers.paddingMedio),
      ],
      TextField(
        controller: _usuarioController,
        autocorrect: false,
        decoration: InputDecoration(labelText: l10n.usuarioServidor, prefixIcon: const Icon(Icons.person)),
      ),
      const SizedBox(height: AppNumbers.paddingMedio),
      TextField(
        controller: _contrasenaController,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(labelText: l10n.contrasenaMaestra, prefixIcon: const Icon(Icons.lock)),
      ),
      if (_crearCuenta) ...[
        const SizedBox(height: AppNumbers.paddingMedio),
        TextField(
          controller: _repetirController,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(labelText: l10n.repetirContrasena, prefixIcon: const Icon(Icons.lock_outline)),
        ),
        const SizedBox(height: AppNumbers.paddingMedio),
        Text(l10n.avisoContrasenaMaestra, style: ayuda),
      ],
      const SizedBox(height: AppNumbers.paddingMedio),
      Text(l10n.avisoSubidaDatos, style: ayuda),
      const SizedBox(height: AppNumbers.paddingStandard),
      ElevatedButton.icon(
        onPressed: _trabajando ? null : _conectar,
        icon: _trabajando
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : Icon(_crearCuenta ? Icons.person_add : Icons.login),
        label: Text(_trabajando ? l10n.preparandoCifrado : (_crearCuenta ? l10n.crearCuenta : l10n.entrar)),
      ),
    ];
  }

  List<Widget> _vistaConectado(AppLocalizations l10n) {
    final esquema = Theme.of(context).colorScheme;
    final yo = _miembros?.where((m) => m.usuario == _usuario).firstOrNull;
    final soyPropietario = yo?.rol == RolBoveda.propietario;
    return [
      ValueListenableBuilder<EstadoSincronizacion>(
        valueListenable: _servicio.estado,
        builder: (context, estado, _) {
          final ultima = estado.ultimaVez;
          final localizaciones = MaterialLocalizations.of(context);
          final fecha = ultima == null
              ? l10n.nuncaSincronizado
              : l10n.ultimaSincronizacion(
                  '${localizaciones.formatShortDate(ultima)} ${localizaciones.formatTimeOfDay(TimeOfDay.fromDateTime(ultima))}',
                );
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(AppNumbers.paddingStandard),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.cloud_done, color: esquema.primary),
                      const SizedBox(width: AppNumbers.paddingCorto),
                      Expanded(
                        child: Text(l10n.conectadoComo(_usuario ?? ''), style: const TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppNumbers.paddingCorto),
                  Text(_urlController.text, style: TextStyle(color: esquema.onSurfaceVariant)),
                  Text(fecha, style: TextStyle(fontSize: AppNumbers.fontSizeAyuda, color: esquema.onSurfaceVariant)),
                  if (estado.error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: AppNumbers.paddingCorto),
                      child: Text(
                        mensajeErrorSincronizacion(l10n, estado.error!),
                        style: const TextStyle(color: AppColors.error, fontSize: AppNumbers.fontSizeAyuda),
                      ),
                    ),
                  const SizedBox(height: AppNumbers.paddingMedio),
                  OutlinedButton.icon(
                    onPressed: estado.enCurso ? null : _servicio.sincronizar,
                    icon: const Icon(Icons.sync),
                    label: Text(estado.enCurso ? l10n.sincronizando : l10n.sincronizarAhora),
                  ),
                ],
              ),
            ),
          );
        },
      ),
      const SizedBox(height: AppNumbers.paddingStandard),
      Text(
        l10n.compartirPresupuesto,
        style: TextStyle(fontWeight: FontWeight.bold, color: esquema.primary),
      ),
      if (_miembros == null)
        const Padding(
          padding: EdgeInsets.all(AppNumbers.paddingStandard),
          child: Center(child: CircularProgressIndicator()),
        )
      else
        for (final m in _miembros!)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.person, color: esquema.primary),
            title: Text(m.usuario == _usuario ? '${m.usuario} ${l10n.tu}' : m.usuario),
            subtitle: Text(nombreRol(l10n, m.rol)),
            trailing: soyPropietario && m.usuario != _usuario
                ? PopupMenuButton<String>(
                    enabled: !_trabajando,
                    onSelected: (valor) => valor == _opcionQuitar
                        ? _quitar(m.usuario)
                        : _accion(() => _servicio.cambiarRol(m.usuario, valor)),
                    itemBuilder: (context) => [
                      for (final r in RolBoveda.todos)
                        if (r != m.rol) PopupMenuItem(value: r, child: Text(nombreRol(l10n, r))),
                      PopupMenuItem(
                        value: _opcionQuitar,
                        child: Text(l10n.quitarDeBoveda, style: const TextStyle(color: AppColors.error)),
                      ),
                    ],
                  )
                : null,
          ),
      if (soyPropietario)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _trabajando ? null : _anadirPersona,
            icon: const Icon(Icons.person_add),
            label: Text(l10n.anadirPersona),
          ),
        ),
      const Divider(),
      TextButton.icon(
        onPressed: _trabajando ? null : _cerrarSesion,
        icon: const Icon(Icons.logout, color: AppColors.error),
        label: Text(l10n.cerrarSesionServidor, style: const TextStyle(color: AppColors.error)),
      ),
    ];
  }
}
