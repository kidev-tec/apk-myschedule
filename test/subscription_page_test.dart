// Minha assinatura no app: só a situação do plano. O app das lojas não vende
// (Apple/Google): sem preço, sem pagar, sem cancelar, sem renovar, sem link.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';

import 'package:minha_agenda/core/api/api_client.dart';
import 'package:minha_agenda/core/push/push_events.dart';
import 'package:minha_agenda/features/paywall/subscription_page.dart';

Map<String, dynamic> _sub([Map<String, dynamic> over = const {}]) => {
      'status': 'active',
      'plan': 'monthly',
      'paid_until': '2099-01-10T15:00:00Z',
      'price_cents': 2990,
      'regular_cents': 6499,
      'promo_cycles': null,
      'installments': null,
      'overdue': false,
      'grace_until': null,
      'canceled': false,
      'can_pay': true,
      'can_cancel': true,
      'payments': [
        {
          'id': 'p1',
          'plan': 'monthly',
          'status': 'paid',
          'value_cents': 2990,
          'due_date': '2098-12-10',
        },
      ],
      ...over,
    };

void main() {
  late DioAdapter adapter;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    adapter = DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
  });

  void mock(Map<String, dynamic> sub) =>
      adapter.onGet('/billing/subscription', (s) => s.reply(200, sub));

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: SubscriptionPage(
        api: ApiClient(
          adapter: adapter,
          idToken: ({bool forceRefresh = false}) async => null,
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  /// Nada que convide a comprar, pagar ou cancelar fora.
  void expectNoPurchase() {
    for (final word in [
      'R\$',
      'Pagar',
      'Cancelar',
      'Renovar',
      'Assinar',
      'plano mensal',
      'Escolha',
      'http',
    ]) {
      expect(find.textContaining(word), findsNothing, reason: word);
    }
  }

  testWidgets('mensal em dia: plano e vencimento, sem preço nem botões',
      (tester) async {
    mock(_sub());
    await pump(tester);
    expect(find.text('Plano mensal'), findsOneWidget);
    expect(find.text('Ativo. Próximo vencimento: 10/01/2099.'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(TextButton), findsNothing);
    expectNoPurchase();
  });

  testWidgets('anual: até quando vale', (tester) async {
    mock(_sub({'plan': 'annual', 'installments': 12}));
    await pump(tester);
    expect(find.text('Plano anual'), findsOneWidget);
    expect(find.text('Ativo até 10/01/2099.'), findsOneWidget);
    expectNoPurchase();
  });

  testWidgets('cancelado e vencido: situação; Android cita o site sem link',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    mock(_sub({'canceled': true}));
    await pump(tester);
    expect(find.text('Cancelado. Você usa até 10/01/2099.'), findsOneWidget);
    expect(find.text('Acesse nosso site para gerenciar sua assinatura.'),
        findsOneWidget);
    expectNoPurchase();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('iPhone: vencido sem citar o site', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    mock(_sub({
      'overdue': true,
      'grace_until': '2099-01-13T15:00:00Z',
    }));
    await pump(tester);
    expect(find.text('Vencido. Você usa normalmente até 13/01/2099.'),
        findsOneWidget);
    expect(find.textContaining('site'), findsNothing);
    expectNoPurchase();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('depois dos 3 dias: explica que é só leitura', (tester) async {
    mock(_sub({'status': 'past_due', 'overdue': true}));
    await pump(tester);
    expect(find.textContaining('não cria nem edita'), findsOneWidget);
  });

  testWidgets('em teste e sem plano', (tester) async {
    mock(_sub({'status': 'pilot', 'plan': null, 'paid_until': null}));
    await pump(tester);
    expect(find.text('Você está no período gratuito.'), findsOneWidget);
    mock(_sub({'status': 'incomplete', 'plan': null, 'paid_until': null}));
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.text('Sua conta não tem um plano ativo.'), findsOneWidget);
  });

  testWidgets('ativo sem data', (tester) async {
    mock(_sub({'paid_until': null}));
    await pump(tester);
    expect(find.text('Ativo.'), findsOneWidget);
  });

  testWidgets('sem rede: tenta de novo', (tester) async {
    await pump(tester);
    mock(_sub({'status': 'incomplete', 'plan': null}));
    await tester.tap(find.text('Tentar de novo'));
    await tester.pumpAndSettle();
    expect(find.text('Sua conta não tem um plano ativo.'), findsOneWidget);
  });

  test('aviso de vencimento leva à assinatura', () {
    expect(PushTarget.from({'type': 'billing'})?.openSubscription, isTrue);
    expect(PushTarget.from({'type': 'link_ended'})?.openSubscription, isFalse);
  });
}
