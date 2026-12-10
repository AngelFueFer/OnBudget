import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/sincronizacion/servicio_sincronizacion.dart';

// Sincroniza solo, sin que el usuario tenga que pulsar nada: al abrir la app, al volver a ella
// y cada pocos minutos mientras está en pantalla. Si no hay sesión con un servidor, no hace nada.
class SincronizacionAutomatica with WidgetsBindingObserver {
  final ServicioSincronizacion servicio;
  Timer? _temporizador;

  SincronizacionAutomatica(this.servicio);

  Future<void> iniciar() async {
    WidgetsBinding.instance.addObserver(this);
    await servicio.cargarEstado();
    _programar();
    await _sincronizarSiConectado();
  }

  void _programar() {
    _temporizador?.cancel();
    _temporizador = Timer.periodic(
      const Duration(minutes: AppNumbers.minutosEntreSincronizaciones),
      (_) => _sincronizarSiConectado(),
    );
  }

  Future<void> _sincronizarSiConectado() async {
    if (await servicio.conectado) await servicio.sincronizar();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _programar();
      _sincronizarSiConectado();
    } else if (state == AppLifecycleState.paused) {
      // En segundo plano no se gasta batería; lo pendiente se sube al volver
      _temporizador?.cancel();
    }
  }
}
