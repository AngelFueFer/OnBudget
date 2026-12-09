import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:presupuesto_familiar/l10n/app_localizations.dart';
import 'package:presupuesto_familiar/pantallas/tutorial_foco.dart';

void main() {
  final a = GlobalKey();
  final b = GlobalKey();
  final ausente = GlobalKey(); // Nunca está en pantalla: su paso se salta solo

  Future<void> abrir(WidgetTester tester, List<PasoTutorial> pasos) async {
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
                TextButton(onPressed: () => mostrarTutorial(context, pasos), child: const Text('abrir')),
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
  });
}
