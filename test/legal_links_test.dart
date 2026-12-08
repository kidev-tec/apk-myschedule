// Configurações: privacidade e termos abrem as páginas do site, que não
// têm menu nem caminho para a assinatura (regras da Apple e do Google).

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:minha_agenda/features/settings/legal_links.dart';

void main() {
  Future<List<Uri>> pump(WidgetTester tester, {bool ok = true}) async {
    final opened = <Uri>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LegalLinks(
            open: (u) async {
              opened.add(u);
              if (ok) return true;
              throw Exception('sem navegador');
            },
          ),
        ),
      ),
    );
    return opened;
  }

  testWidgets('abre a política de privacidade e os termos no site', (
    tester,
  ) async {
    final opened = await pump(tester);
    await tester.tap(find.text('Política de privacidade'));
    await tester.tap(find.text('Termos de uso'));
    await tester.pump();
    expect(opened.map((u) => u.toString()), [
      'https://agenva.app.br/privacidade',
      'https://agenva.app.br/termos',
    ]);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('se não abrir, mostra o endereço', (tester) async {
    await pump(tester, ok: false);
    await tester.tap(find.text('Termos de uso'));
    await tester.pump();
    expect(
      find.text('Não deu para abrir agora. Endereço: agenva.app.br/termos'),
      findsOneWidget,
    );
  });

  test('o app não aponta para nenhuma outra página do site', () {
    final hits = <String>[];
    final re = RegExp(r'agenva\.app\.br(/[a-z]*)?');
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      for (final m in re.allMatches(f.readAsStringSync())) {
        hits.add(m.group(1) ?? '');
      }
    }
    expect(
      hits.toSet().difference({'/privacidade', '/termos', '/assinatura'}),
      isEmpty,
      reason: 'endereços do site no app: ${hits.toSet()}',
    );
  });
}
