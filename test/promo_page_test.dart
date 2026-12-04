// Link de promoção: código, espera do login, oferta, pagamento e colar o link.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'package:minha_agenda/core/api/api_client.dart';
import 'package:minha_agenda/core/push/promo_link.dart';
import 'package:minha_agenda/features/paywall/promo_page.dart';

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

const _code = 'K7M2QX9P';

Map<String, dynamic> _promo([Map<String, dynamic> over = const {}]) => {
      'code': _code,
      'message': 'Só para você',
      'plan': 'monthly',
      'price_cents': 1990,
      'regular_cents': 6499,
      'monthly_cycles': 6,
      'installments': <dynamic>[],
      'ends_at': null,
      ...over,
    };

void main() {
  tearDown(() => PendingPromo.code = null);

  test('acha o código no link, no endereço do app ou digitado', () {
    for (final t in [
      'https://agenva.app.br/promo/K7M2QX9P',
      'https://agenva.app.br/promo/K7M2QX9P?x=1',
      'agenva://app/promo/k7m2qx9p',
      'Olha só: https://agenva.app.br/promo/K7M2QX9P aproveite!',
      ' k7m2qx9p ',
      '/promo/K7M2QX9P',
    ]) {
      expect(parsePromoCode(t), _code, reason: t);
    }
    for (final t in [
      '',
      '/',
      'K7M2',
      'K7M2QX9O',
      'promo/K7M2QX9PP',
      '/agenda'
    ]) {
      expect(parsePromoCode(t), isNull, reason: t);
    }
  });

  test('link aberto sem login espera a pessoa entrar', () {
    PendingPromo.captureInitial('https://agenva.app.br/promo/$_code');
    String? go({required bool auth, String at = '/agenda'}) =>
        pendingPromoRoute(isAuthenticated: auth, location: at);
    expect(go(auth: false), isNull);
    expect(go(auth: true), '/promo/$_code');
    expect(go(auth: true, at: '/promo/$_code'), isNull);
    expect(PendingPromo.take(), _code);
    expect(go(auth: true), isNull);
    PendingPromo.captureInitial('/');
    expect(PendingPromo.code, isNull);
  });

  group('telas', () {
    late DioAdapter adapter;
    late _FakeLauncher launcher;
    late ApiClient api;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      launcher = _FakeLauncher();
      UrlLauncherPlatform.instance = launcher;
      adapter = DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      api = ApiClient(
        adapter: adapter,
        idToken: ({bool forceRefresh = false}) async => null,
      );
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'active',
                'onboarding_complete': true,
              }));
    });

    void mock(Map<String, dynamic> promo) => adapter.onGet(
        '/billing/promo-links/$_code', (s) => s.reply(200, promo));

    Future<void> pump(WidgetTester tester,
        {String at = '/promo/$_code'}) async {
      await tester.binding.setSurfaceSize(const Size(500, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp.router(
        routerConfig: GoRouter(initialLocation: at, routes: [
          GoRoute(
              path: '/promo/:code',
              builder: (_, s) =>
                  PromoPage(code: s.pathParameters['code']!, api: api)),
          GoRoute(
              path: '/agenda',
              builder: (_, __) => const Scaffold(body: Text('AGENDA'))),
          GoRoute(
              path: '/onboarding',
              builder: (_, __) => const Scaffold(body: Text('CADASTRO'))),
          GoRoute(
              path: '/subscription',
              builder: (_, __) =>
                  const Scaffold(body: Text('MINHA ASSINATURA'))),
          GoRoute(
              path: '/planos',
              builder: (_, __) => const Scaffold(body: PromoLinkButton())),
        ]),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> pay(WidgetTester tester) async {
      await tester.tap(find.text('Assinar com esta promoção'));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.widgetWithText(TextField, 'CPF (só números)'), '24971563792');
      await tester.tap(find.text('Continuar'));
      await tester.pumpAndSettle();
    }

    testWidgets('mensal: mostra a oferta e paga sem escolher plano',
        (tester) async {
      PendingPromo.code = _code;
      mock(_promo());
      adapter.onPost('/billing/checkout',
          (s) => s.reply(201, {'invoiceUrl': 'https://pay.asaas.com/p'}),
          data: {
            'cpf_cnpj': '24971563792',
            'plan': 'monthly',
            'installments': 1,
            'expected_cents': 1990,
            'promo_code': _code,
          });
      await pump(tester);
      expect(PendingPromo.code, isNull);
      expect(find.text('Só para você'), findsOneWidget);
      expect(find.text('R\$ 64,99'), findsOneWidget);
      expect(find.text('R\$ 19,90/mês'), findsOneWidget);
      expect(find.textContaining('Por 6 meses; depois, R\$ 64,99/mês'),
          findsOneWidget);
      expect(find.text('Como pagar'), findsNothing);
      await pay(tester);
      expect(launcher.launched, ['https://pay.asaas.com/p']);
    });

    testWidgets('"Já paguei": só sai da tela quando a API confirma',
        (tester) async {
      mock(_promo());
      adapter.onPost('/billing/checkout',
          (s) => s.reply(201, {'invoiceUrl': 'https://pay.asaas.com/p'}),
          data: Matchers.any);
      void status(String v) => adapter.onGet(
          '/billing/subscription', (s) => s.reply(200, {'status': v}));
      status('pilot');
      await pump(tester);
      await pay(tester);
      await tester.tap(find.text('Já paguei — atualizar'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Ainda não vimos'), findsOneWidget);
      expect(find.text('Assinar com esta promoção'), findsOneWidget);

      status('active');
      await pay(tester);
      await tester.pumpAndSettle(const Duration(seconds: 5));
      await tester.tap(find.text('Já paguei — atualizar'));
      await tester.pumpAndSettle();
      expect(find.text('MINHA ASSINATURA'), findsOneWidget);
    });

    testWidgets('"Já paguei" fica na tela; conta nova vai ao cadastro',
        (tester) async {
      mock(_promo());
      adapter.onPost('/billing/checkout',
          (s) => s.reply(201, {'invoiceUrl': 'https://pay.asaas.com/p'}),
          data: Matchers.any);
      void status(String v) => adapter.onGet(
          '/billing/subscription', (s) => s.reply(200, {'status': v}));
      status('pilot');
      await pump(tester);
      expect(find.text('Já paguei'), findsNothing);
      await pay(tester);
      // aviso some, o botão continua
      await tester.pumpAndSettle(const Duration(seconds: 10));
      await tester.tap(find.text('Já paguei'));
      await tester.pumpAndSettle();
      expect(find.text('Já paguei'), findsOneWidget);

      status('active');
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'active',
                'onboarding_complete': false,
              }));
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await tester.pumpAndSettle();
      expect(find.text('CADASTRO'), findsOneWidget);
    });

    testWidgets('anual parcelado: mostra total, juros e prazo', (tester) async {
      mock(_promo({
        'plan': 'annual',
        'price_cents': 30000,
        'regular_cents': 64990,
        'monthly_cycles': null,
        'ends_at': '2099-01-10T15:00:00Z',
        'installments': [
          {'count': 2, 'installment_cents': 15500, 'total_cents': 31000},
        ],
      }));
      await pump(tester);
      expect(find.text('R\$ 300,00/ano'), findsOneWidget);
      expect(find.textContaining('Promoção até'), findsOneWidget);
      await tester.tap(find.text('À vista: R\$ 300,00'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2x de R\$ 155,00').last);
      await tester.pumpAndSettle();
      expect(find.text('Só no cartão. Total: R\$ 310,00 (R\$ 10,00 de juros).'),
          findsOneWidget);
    });

    testWidgets('desligado: explica e deixa seguir no app', (tester) async {
      adapter.onGet(
          '/billing/promo-links/$_code',
          (s) => s.reply(
              410, {'error': 'Esta promoção não está mais disponível.'}));
      await pump(tester);
      expect(
          find.text('Esta promoção não está mais disponível.'), findsOneWidget);
      await tester.tap(find.text('Continuar no app'));
      await tester.pumpAndSettle();
      expect(find.text('AGENDA'), findsOneWidget);
    });

    testWidgets('desligaram com a tela aberta: não paga e atualiza',
        (tester) async {
      mock(_promo());
      const gone = {'error': 'Esta promoção não está mais disponível.'};
      adapter.onPost('/billing/checkout', (s) => s.reply(410, gone),
          data: Matchers.any);
      await pump(tester);
      adapter.onGet('/billing/promo-links/$_code', (s) => s.reply(410, gone));
      await pay(tester);
      expect(launcher.launched, isEmpty);
      expect(find.text('Assinar com esta promoção'), findsNothing);
    });

    testWidgets('colar o link: erro humano e depois abre a oferta',
        (tester) async {
      mock(_promo());
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async => call.method == 'Clipboard.getData'
              ? {'text': 'https://agenva.app.br/promo/$_code'}
              : null);
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      await pump(tester, at: '/planos');
      await tester.tap(find.text('Tenho um link de promoção'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'errado');
      await tester.tap(find.text('Ver promoção'));
      await tester.pumpAndSettle();
      expect(find.textContaining('inválido'), findsOneWidget);
      await tester.tap(find.byTooltip('Colar'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ver promoção'));
      await tester.pumpAndSettle();
      expect(find.text('R\$ 19,90/mês'), findsOneWidget);
      await tester.tap(find.text('Agora não'));
      await tester.pumpAndSettle();
      expect(find.text('Tenho um link de promoção'), findsOneWidget);
    });
  });
}
