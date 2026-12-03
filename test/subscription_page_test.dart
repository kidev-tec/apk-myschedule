// Minha assinatura: situação, pagar a mensalidade aberta, cancelar e renovar.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'package:minha_agenda/core/api/api_client.dart';
import 'package:minha_agenda/core/push/push_events.dart';
import 'package:minha_agenda/features/paywall/subscription_page.dart';

class _FakeLauncher extends UrlLauncherPlatform {
  final List<String> launched = [];
  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launch(
    String url, {
    required bool useSafariVC,
    required bool useWebView,
    required bool enableJavaScript,
    required bool enableDomStorage,
    required bool universalLinksOnly,
    required Map<String, String> headers,
    String? webOnlyWindowName,
  }) async {
    launched.add(url);
    return true;
  }
}

const _plansJson = {
  'monthly': {'price_cents': 2990, 'regular_cents': 6499},
  'annual': {
    'price_cents': 64990,
    'regular_cents': 64990,
    'savings_cents': 12998,
    'installments': [
      {'count': 12, 'installment_cents': 6093, 'total_cents': 73116},
    ],
  },
  'promotion': {
    'name': 'Lançamento',
    'message': 'Mensagem do painel',
    'monthly': true,
    'annual': false,
    'monthly_cycles': null,
    'ends_at': null,
  },
};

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
      'can_pay': false,
      'can_cancel': true,
      'payments': <dynamic>[],
      ...over,
    };

void main() {
  late DioAdapter adapter;
  late _FakeLauncher launcher;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    launcher = _FakeLauncher();
    UrlLauncherPlatform.instance = launcher;
    adapter = DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
    adapter.onGet('/plans', (s) => s.reply(200, _plansJson));
  });

  void mock(Map<String, dynamic> sub) =>
      adapter.onGet('/billing/subscription', (s) => s.reply(200, sub));

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(500, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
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

  testWidgets('mensal em dia: vencimento, pagamentos e cancelar',
      (tester) async {
    mock(_sub({
      'payments': [
        {
          'plan': 'monthly',
          'status': 'paid',
          'value_cents': 2990,
          'due_date': '2098-12-10'
        },
        {
          'plan': 'annual',
          'status': 'overdue',
          'value_cents': null,
          'due_date': null
        },
        {
          'plan': 'monthly',
          'status': 'refunded',
          'value_cents': 100,
          'due_date': '2098-11-10'
        },
      ],
    }));
    await pump(tester);
    expect(find.text('Plano mensal'), findsOneWidget);
    expect(find.text('Ativa. Próximo vencimento: 10/01/2099.'), findsOneWidget);
    expect(find.text('Vencimento: 10/12/2098'), findsOneWidget);
    expect(find.text('Pago'), findsOneWidget);
    expect(find.text('Escolha seu plano'), findsNothing);
  });

  testWidgets('cancelar: pede confirmação e mostra até quando usa',
      (tester) async {
    mock(_sub());
    adapter.onPost('/billing/cancel', (s) => s.reply(200, {'ok': true}));
    await pump(tester);
    await tester.tap(find.text('Cancelar assinatura'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Você usa o AGENVA até 10/01/2099'),
        findsOneWidget);
    await tester.tap(find.text('Manter'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancelar assinatura'));
    await tester.pumpAndSettle();
    mock(_sub({'canceled': true, 'can_cancel': false, 'can_pay': true}));
    await tester.tap(find.widgetWithText(FilledButton, 'Cancelar assinatura'));
    await tester.pumpAndSettle();
    expect(find.text('Cancelada. Você usa até 10/01/2099.'), findsOneWidget);
    expect(find.text('Escolha seu plano'), findsOneWidget);
  });

  testWidgets('cancelamento falhou: avisa e nada muda', (tester) async {
    mock(_sub());
    adapter.onPost('/billing/cancel',
        (s) => s.reply(503, {'error': 'Não conseguimos cancelar agora.'}));
    await pump(tester);
    await tester.tap(find.text('Cancelar assinatura'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Cancelar assinatura'));
    await tester.pumpAndSettle();
    expect(find.text('Não conseguimos cancelar agora.'), findsOneWidget);
    expect(find.textContaining('Próximo vencimento'), findsOneWidget);
  });

  testWidgets('atrasada: paga a mensalidade aberta, sem trocar o preço',
      (tester) async {
    mock(_sub({
      'overdue': true,
      'grace_until': '2099-01-13T15:00:00Z',
      'can_pay': true,
    }));
    adapter.onPost('/billing/checkout',
        (s) => s.reply(200, {'invoiceUrl': 'https://pay.asaas.com/aberta'}),
        data: {
          'cpf_cnpj': '20447670824',
          'plan': 'monthly',
          'installments': 1,
        });
    await pump(tester);
    expect(
        find.text('Pagamento atrasado. Você usa normalmente até 13/01/2099.'),
        findsOneWidget);
    expect(find.text('Ou troque para o anual'), findsOneWidget);
    expect(find.text('Mensal'), findsNothing);
    await tester.tap(find.text('Pagar mensalidade'));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.widgetWithText(TextField, 'CPF (só números)'), '20447670824');
    await tester.tap(find.text('Continuar'));
    await tester.pumpAndSettle();
    expect(launcher.launched, ['https://pay.asaas.com/aberta']);
  });

  testWidgets('depois dos 3 dias: explica que é só leitura', (tester) async {
    mock(_sub({'status': 'past_due', 'overdue': true, 'can_pay': true}));
    await pump(tester);
    expect(find.textContaining('não cria nem edita'), findsOneWidget);
  });

  testWidgets('anual perto de vencer: oferece renovar', (tester) async {
    mock(_sub({
      'plan': 'annual',
      'price_cents': 73116,
      'installments': 12,
      'can_cancel': false,
      'can_pay': true,
    }));
    await pump(tester);
    expect(
        find.text('Ativa até 10/01/2099. Não renova sozinha.'), findsOneWidget);
    expect(find.text('R\$ 731,16 em 12x'), findsOneWidget);
    expect(find.text('Renovar'), findsOneWidget);
  });

  testWidgets('sem rede: tenta de novo', (tester) async {
    await pump(tester);
    mock(_sub({'status': 'incomplete', 'plan': null, 'can_pay': true}));
    await tester.tap(find.text('Tentar de novo'));
    await tester.pumpAndSettle();
    expect(find.text('Você ainda não assinou.'), findsOneWidget);
  });

  test('aviso de vencimento leva à assinatura', () {
    expect(PushTarget.from({'type': 'billing'})?.openSubscription, isTrue);
    expect(PushTarget.from({'type': 'link_ended'})?.openSubscription, isFalse);
  });
}
