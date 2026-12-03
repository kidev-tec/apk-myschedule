// O contador da degustação acompanha o tempo com o app aberto.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minha_agenda/core/auth/trial_info.dart';
import 'package:minha_agenda/features/paywall/trial_page.dart';

void main() {
  final start = DateTime(2026, 12, 3, 14);
  late DateTime now;

  setUp(() {
    now = start;
    TrialInfo.endsAt.value = start.add(const Duration(days: 7));
  });
  tearDown(() => TrialInfo.endsAt.value = null);

  Future<void> pump(WidgetTester tester) => tester.pumpWidget(
      MaterialApp(home: Scaffold(body: TrialBanner(now: () => now))));

  testWidgets('voltou do segundo plano dias depois: mostra o número novo',
      (tester) async {
    await pump(tester);
    expect(find.text('Faltam 7 dias do seu teste'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    now = start.add(const Duration(days: 3));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('Faltam 4 dias do seu teste'), findsOneWidget);
  });

  testWidgets('app aberto na virada: o número cai sozinho até o último dia',
      (tester) async {
    await pump(tester);
    for (var left = 6; left >= 1; left--) {
      now = now.add(const Duration(days: 1));
      await tester.pump(const Duration(days: 1));
      expect(
          find.text(left == 1
              ? 'Último dia do seu teste'
              : 'Faltam $left dias do seu teste'),
          findsOneWidget);
    }
  });

  testWidgets('assinou: a faixa some', (tester) async {
    await pump(tester);
    TrialInfo.endsAt.value = null;
    await tester.pump();
    expect(find.text('Assinar'), findsNothing);
  });

  test('sem próxima mudança no último dia', () {
    final end = start.add(const Duration(hours: 5));
    expect(TrialInfo.untilNextChange(end, now: start), isNull);
  });
}
