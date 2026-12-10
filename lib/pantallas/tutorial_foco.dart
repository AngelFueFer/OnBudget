import 'dart:async';

import 'package:flutter/material.dart';
import 'package:presupuesto_familiar/constants/app_numbers.dart';
import 'package:presupuesto_familiar/l10n/app_localizations.dart';

// Un paso del tutorial: qué se señala (una o varias piezas, se ilumina el conjunto) y qué se cuenta.
// [antes] prepara la pantalla (p. ej. cambiar de pestaña).
class PasoTutorial {
  final List<GlobalKey> objetivos;
  final String titulo;
  final String texto;
  final Future<void> Function()? antes;

  const PasoTutorial({required this.objetivos, required this.titulo, required this.texto, this.antes});
}

// Tutorial sobre la propia pantalla: oscurece todo menos lo que se explica y muestra una tarjeta al lado.
// Tocar en cualquier sitio o «Siguiente» avanza; «Saltar» lo cierra. Los pasos cuyo objetivo no está
// en pantalla se saltan solos. Devuelve cuando el usuario termina o salta: true si llegó a verse
// algún paso (si no se pudo señalar nada, quien lo llama puede volver a intentarlo otro día).
Future<bool> mostrarTutorial(BuildContext context, List<PasoTutorial> pasos) async {
  if (pasos.isEmpty) return false;
  // Se apunta aquí si llega a mostrarse un paso, se cierre como se cierre (Saltar, Entendido o atrás)
  final visto = ValueNotifier(false);
  await Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: false,
      transitionDuration: const Duration(milliseconds: AppNumbers.msAnimacionTutorial),
      reverseTransitionDuration: const Duration(milliseconds: AppNumbers.msAnimacionTutorial),
      pageBuilder: (context, animacion, _) => FadeTransition(
        opacity: animacion,
        child: _Tutorial(pasos: pasos, visto: visto),
      ),
    ),
  );
  final resultado = visto.value;
  visto.dispose();
  return resultado;
}

class _Tutorial extends StatefulWidget {
  final List<PasoTutorial> pasos;
  final ValueNotifier<bool> visto;
  const _Tutorial({required this.pasos, required this.visto});

  @override
  State<_Tutorial> createState() => _TutorialState();
}

class _TutorialState extends State<_Tutorial> {
  int _indice = -1;
  Rect? _foco;
  bool _preparando = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _irA(0));
  }

  // Prepara el paso y espera a que su objetivo esté pintado; si no aparece, pasa al siguiente
  Future<void> _irA(int indice) async {
    if (_preparando) return;
    _preparando = true;
    try {
      for (var i = indice; i < widget.pasos.length; i++) {
        final paso = widget.pasos[i];
        await paso.antes?.call();
        // El primer paso espera más: al abrir la app los datos pueden tardar en pintarse
        final rect = await _esperarObjetivos(
          paso.objetivos,
          _indice < 0 ? AppNumbers.msEsperaPrimerObjetivoTutorial : AppNumbers.msEsperaObjetivoTutorial,
        );
        if (!mounted) return;
        if (rect != null) {
          setState(() {
            _indice = i;
            _foco = rect;
          });
          widget.visto.value = true;
          return;
        }
      }
      if (mounted) Navigator.of(context).pop();
    } finally {
      _preparando = false;
    }
  }

  // Une lo que esté en pantalla de las piezas del paso; espera un poco a que se pinten (datos cargando)
  Future<Rect?> _esperarObjetivos(List<GlobalKey> claves, int msMaximo) async {
    const espera = Duration(milliseconds: 50);
    for (var intento = 0; intento * espera.inMilliseconds < msMaximo; intento++) {
      final rects = claves.map(_rectDe).whereType<Rect>();
      if (rects.isNotEmpty) return rects.reduce((a, b) => a.expandToInclude(b));
      await Future<void>.delayed(espera);
    }
    return null;
  }

  Rect? _rectDe(GlobalKey clave) {
    final caja = clave.currentContext?.findRenderObject();
    if (caja is! RenderBox || !caja.hasSize || !caja.attached) return null;
    final origen = caja.localToGlobal(Offset.zero);
    final pantalla = Offset.zero & MediaQuery.sizeOf(context);
    final rect = (origen & caja.size).intersect(pantalla);
    return rect.width > 0 && rect.height > 0 ? rect.inflate(AppNumbers.margenFocoTutorial) : null;
  }

  void _siguiente() {
    if (_preparando) return;
    if (_indice >= widget.pasos.length - 1) {
      Navigator.of(context).pop();
    } else {
      _irA(_indice + 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final foco = _foco;
    final pantalla = MediaQuery.sizeOf(context);
    final esUltimo = _indice == widget.pasos.length - 1;
    final paso = _indice >= 0 ? widget.pasos[_indice] : null;
    // La tarjeta va en la mitad libre: debajo si lo señalado está arriba, encima si está abajo
    final abajo = foco == null || foco.center.dy < pantalla.height / 2;

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _siguiente,
              child: CustomPaint(
                painter: _PintorFoco(foco, Colors.black.withValues(alpha: AppNumbers.opacidadTutorial)),
              ),
            ),
          ),
          if (paso != null && foco != null)
            Positioned(
              left: AppNumbers.paddingStandard,
              right: AppNumbers.paddingStandard,
              top: abajo ? foco.bottom + AppNumbers.paddingStandard : null,
              bottom: abajo ? null : pantalla.height - foco.top + AppNumbers.paddingStandard,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: AppNumbers.anchoMaximoTarjetaTutorial),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(AppNumbers.paddingStandard),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            paso.titulo,
                            style: const TextStyle(fontSize: AppNumbers.fontSizeSubtitulo, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: AppNumbers.paddingCorto),
                          Text(paso.texto),
                          const SizedBox(height: AppNumbers.paddingCorto),
                          // Wrap: en pantallas estrechas o idiomas largos los botones bajan de línea en vez de desbordar
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: AppNumbers.paddingMedio,
                            children: [
                              if (!esUltimo)
                                TextButton(
                                  onPressed: () => Navigator.of(context).pop(),
                                  child: Text(l10n.saltarTutorial),
                                )
                              else
                                const SizedBox.shrink(),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${_indice + 1}/${widget.pasos.length}',
                                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                                  ),
                                  const SizedBox(width: AppNumbers.paddingMedio),
                                  FilledButton(
                                    onPressed: _siguiente,
                                    child: Text(esUltimo ? l10n.entendido : l10n.siguiente),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// Pinta el oscurecido con un hueco redondeado sobre lo que se explica
class _PintorFoco extends CustomPainter {
  final Rect? foco;
  final Color color;

  const _PintorFoco(this.foco, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final todo = Path()..addRect(Offset.zero & size);
    final f = foco;
    final pintura = Paint()..color = color;
    if (f == null) {
      canvas.drawPath(todo, pintura);
      return;
    }
    final hueco = Path()..addRRect(RRect.fromRectAndRadius(f, const Radius.circular(AppNumbers.radioFocoTutorial)));
    canvas.drawPath(Path.combine(PathOperation.difference, todo, hueco), pintura);
  }

  @override
  bool shouldRepaint(_PintorFoco anterior) => anterior.foco != foco || anterior.color != color;
}
