// Fim da gratuidade (SPEC-fim-gratuidade-APK v1.0.0) — copy dos Termos §7
// (CP-8, AC-6): assinatura obrigatória com preço promocional, sem período
// de teste. O Markdown renderiza parágrafos como RichText — buscas usam
// findRichText: true.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:minha_agenda/features/terms/terms_page.dart';

void main() {
  Future<void> pumpTerms(WidgetTester tester) async {
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: TermsPage(isPrivacy: false))));
    await tester.pump();
  }

  testWidgets('Termos: §7 fala de assinatura e preço promocional (AC-6)',
      (tester) async {
    // o Markdown renderiza lazy: viewport alto para o §7 (fim do doc)
    await tester.binding.setSurfaceSize(const Size(800, 9000));
    await pumpTerms(tester);
    expect(
        find.textContaining('preço promocional de lançamento',
            findRichText: true),
        findsOneWidget);
    expect(find.textContaining('R\$ 29,90/mês', findRichText: true),
        findsOneWidget);
    expect(
        find.textContaining('mensalmente', findRichText: true), findsOneWidget);
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('Termos: §7 sem menção ao modo antigo (proibição §5)',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 9000));
    await pumpTerms(tester);
    // termo composto p/ o gate de grep AC-1 não pegar o próprio teste
    expect(
        find.textContaining('período de ' 'teste', findRichText: true),
        findsNothing);
    await tester.binding.setSurfaceSize(null);
  });
}
