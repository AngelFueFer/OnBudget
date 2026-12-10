import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:presupuesto_familiar/l10n/app_localizations.dart';
import 'package:presupuesto_familiar/pantallas/tutorial_foco.dart';

void main() {
  final a = GlobalKey();
  final b = GlobalKey();
  final ausente = GlobalKey(); // Nunca está en pantalla: su paso se salta solo

  bool? resultado; // Lo que devuelve mostrarTutorial: si llegó a verse algún paso

  Future<void> abrir(WidgetTester tester, List<PasoTutorial> pasos) async {
    resultado = null;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.idiomasSoportados,
        locale: const Locale('es'),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                SizedBox(key: a, width: 100, height: 40),
                const SizedBox(height: 300),
                SizedBox(key: b, width: 100, height: 40),
                TextButton(onPressed: () async => resultado = await mostrarTutorial(context, pasos), child: const Text('abrir')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
  }

  testWidgets('recorre los pasos, salta los que no están en pantalla y se cierra al final', (tester) async {
    await abrir(tester, [
      PasoTutorial(objetivos: [a], titulo: 'Paso A', texto: 'texto A'),
      PasoTutorial(objetivos: [ausente], titulo: 'Paso fantasma', texto: ''),
      PasoTutorial(objetivos: [b], titulo: 'Paso B', texto: 'texto B'),
    ]);
    expect(find.text('Paso A'), findsOneWidget);
    expect(find.text('1/3'), findsOneWidget);
    await tester.tap(find.text('Siguiente'));
    // El paso sin objetivo espera un poco a que aparezca y luego se salta
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Paso fantasma'), findsNothing);
    expect(find.text('Paso B'), findsOneWidget);
    await tester.tap(find.text('Entendido'));
    await tester.pumpAndSettle();
    expect(find.text('Paso B'), findsNothing);
  });

  testWidgets('«Saltar tutorial» lo cierra en cualquier paso', (tester) async {
    await abrir(tester, [
      PasoTutorial(objetivos: [a], titulo: 'Paso A', texto: ''),
      PasoTutorial(objetivos: [b], titulo: 'Paso B', texto: ''),
    ]);
    await tester.tap(find.text('Saltar tutorial'));
    await tester.pumpAndSettle();
    expect(find.text('Paso A'), findsNothing);
    expect(find.text('abrir'), findsOneWidget);
    expect(resultado, isTrue);
  });

  testWidgets('el primer paso espera a que se pinte lo que señala (datos que tardan en cargar)', (tester) async {
    final tardio = GlobalKey();
    final aparece = ValueNotifier(false);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.idiomasSoportados,
        locale: const Locale('es'),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                ValueListenableBuilder<bool>(
                  valueListenable: aparece,
                  builder: (_, si, _) => si ? SizedBox(key: tardio, width: 100, height: 40) : const SizedBox.shrink(),
                ),
                TextButton(
                  onPressed: () async => resultado = await mostrarTutorial(context, [
                    PasoTutorial(objetivos: [tardio], titulo: 'Paso tardío', texto: ''),
                  ]),
                  child: const Text('abrir'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('abrir'));
    await tester.pump(const Duration(seconds: 4));
    aparece.value = true;
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.text('Paso tardío'), findsOneWidget);
    aparece.dispose();
  });

  testWidgets('devuelve false si no se pudo señalar nada, para intentarlo otro día', (tester) async {
    await abrir(tester, [PasoTutorial(objetivos: [ausente], titulo: 'Paso fantasma', texto: '')]);
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.text('Paso fantasma'), findsNothing);
    expect(resultado, isFalse);
  });
}
