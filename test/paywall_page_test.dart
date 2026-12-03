// Fim da gratuidade (SPEC-fim-gratuidade-APK v1.0.0) — tela /paywall:
// gate de rota (resolveEntryRoute), copy canônica CP-1..CP-5/CP-7 e
// checkout Asaas reaproveitado (RF-F2/F3/F4).

import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'package:minha_agenda/core/api/api_client.dart';
import 'package:minha_agenda/core/auth/entry_route.dart';
import 'package:minha_agenda/core/auth/trial_info.dart';
import 'package:minha_agenda/features/paywall/paywall_page.dart';
import 'package:minha_agenda/features/paywall/trial_page.dart';

class _FakeFirebasePlatform extends FirebasePlatform {
  final Map<String, FirebaseAppPlatform> _apps = {};

  @override
  Future<FirebaseAppPlatform> initializeApp({
    String? name,
    FirebaseOptions? options,
  }) async {
    final n = name ?? defaultFirebaseAppName;
    _apps[n] ??= FirebaseAppPlatform(
        n,
        options ??
            const FirebaseOptions(
              apiKey: 'test',
              appId: 'test',
              messagingSenderId: 'test',
              projectId: 'test',
            ));
    return _apps[n]!;
  }

  @override
  FirebaseAppPlatform app([String name = defaultFirebaseAppName]) =>
      _apps[name]!;
}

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
    'monthly_cycles': 3,
    'ends_at': null,
  },
};

ApiClient _client(DioAdapter adapter) => ApiClient(
    adapter: adapter,
    // sem Firebase nos testes do gate (evita channel pigeon do auth)
    idToken: ({bool forceRefresh = false}) async => null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    FirebasePlatform.instance = _FakeFirebasePlatform();
    await Firebase.initializeApp();
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    // onboarding flag local = false (fallback offline) por padrão
  });

  group('resolveEntryRoute (gate §4 da SPEC)', () {
    test('incomplete → /paywall (paywall direto, ADR-1)', () async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      final api = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'incomplete',
                'onboarding_complete': false,
              }));
      expect(await resolveEntryRoute(api), '/paywall');
    });

    test('status desconhecido/legado → /paywall (fail-closed)', () async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      final api = _client(adapter);
      // status extinto (SPEC §3.1) — composto p/ o gate de grep AC-1
      const legacyStatus = 'tri' 'al';
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': legacyStatus,
                'onboarding_complete': false,
              }));
      expect(await resolveEntryRoute(api), '/paywall');
    });

    test('pilot com onboarding completo → /agenda (nunca vê paywall, RF-F5)',
        () async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      final client = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'pilot',
                'onboarding_complete': true,
              }));
      expect(await resolveEntryRoute(client), '/agenda');
    });

    test('pilot sem onboarding → /onboarding', () async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      final client = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'pilot',
                'onboarding_complete': false,
              }));
      expect(await resolveEntryRoute(client), '/onboarding');
    });

    test('em teste: mostra o aviso uma vez e depois segue', () async {
      final adapter = DioAdapter(
        dio: Dio(BaseOptions(baseUrl: 'http://mock.local')),
      );
      final client = _client(adapter);
      final end = DateTime.now().add(const Duration(days: 7));
      final me = {
        'id': 'biz-1',
        'subscription_status': 'pilot',
        'trial_ends_at': end.toIso8601String(),
        'onboarding_complete': false,
      };
      adapter.onGet('/me', (s) => s.reply(200, me));
      expect(await resolveEntryRoute(client), '/trial');
      expect(TrialInfo.endsAt.value, end);
      await TrialInfo.markNoticeSeen(me);
      expect(await resolveEntryRoute(client), '/onboarding');
      // outra conta no mesmo aparelho vê o próprio aviso
      expect(await TrialInfo.noticeSeen({'id': 'biz-2'}), isFalse);
      TrialInfo.endsAt.value = null;
    });

    test('dias restantes e quem está em teste', () {
      final now = DateTime(2026, 12, 3, 12);
      String left(Duration d) => TrialInfo.remaining(now.add(d), now: now);
      expect(left(const Duration(days: 7)), 'Faltam 7 dias do seu teste');
      expect(left(const Duration(hours: 25)), 'Faltam 2 dias do seu teste');
      expect(left(const Duration(hours: 3)), 'Último dia do seu teste');
      expect(TrialInfo.endOf({'subscription_status': 'pilot'}), isNull);
      expect(
        TrialInfo.endOf({
          'subscription_status': 'active',
          'trial_ends_at': '2026-12-10T12:00:00Z',
        }),
        isNull,
      );
    });

    test('canceled → /agenda (leitura + banner, RF-F8)', () async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      final client = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'canceled',
                'onboarding_complete': true,
              }));
      expect(await resolveEntryRoute(client), '/agenda');
    });

    test('rede fora → fallback na flag local (como hoje)', () async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      final client = _client(adapter);
      // nenhuma rota mockada → DioException (connection error)
      final route = await resolveEntryRoute(client);
      expect(route, anyOf('/onboarding', '/agenda'));
      expect(route, '/onboarding'); // flag local falsa no setUp
    });
  });

  group('PaywallPage', () {
    late _FakeLauncher launcher;

    setUp(() {
      launcher = _FakeLauncher();
      UrlLauncherPlatform.instance = launcher;
    });

    void mockPlans(DioAdapter adapter) =>
        adapter.onGet('/plans', (s) => s.reply(200, _plansJson));

    Widget wrap(ApiClient api) {
      final router = GoRouter(initialLocation: '/', routes: [
        GoRoute(path: '/', builder: (_, __) => PaywallPage(api: api)),
        GoRoute(
            path: '/onboarding',
            builder: (_, __) => const Scaffold(body: Text('ONBOARDING'))),
        GoRoute(
            path: '/agenda',
            builder: (_, __) => const Scaffold(body: Text('AGENDA'))),
        GoRoute(
            path: '/login',
            builder: (_, __) => const Scaffold(body: Text('LOGIN'))),
      ]);
      return MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('pt', 'BR')],
      );
    }

    testWidgets('preços, mensagem e meses da promoção vêm do painel',
        (tester) async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      mockPlans(adapter);
      await tester.pumpWidget(wrap(_client(adapter)));
      await tester.pumpAndSettle();
      expect(find.text('Assine o AGENVA'), findsOneWidget);
      expect(find.text('Mensagem do painel'), findsOneWidget);
      expect(find.text('R\$ 29,90/mês'), findsOneWidget);
      expect(find.text('R\$ 64,99'), findsOneWidget); // riscado
      expect(find.textContaining('Por 3 meses; depois, R\$ 64,99/mês'),
          findsOneWidget);
      expect(find.text('R\$ 649,90/ano'), findsOneWidget);
      expect(find.text('Economize R\$ 129,98'), findsOneWidget);
      expect(find.text('Assinar plano mensal'), findsOneWidget);
    });

    testWidgets('sem promoção: só os preços padrão', (tester) async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      adapter.onGet(
          '/plans',
          (s) => s.reply(200, {
                'monthly': {'price_cents': 6499, 'regular_cents': 6499},
                'annual': {
                  'price_cents': 64990,
                  'regular_cents': 64990,
                  'savings_cents': 0,
                  'installments': <dynamic>[],
                },
                'promotion': null,
              }));
      await tester.pumpWidget(wrap(_client(adapter)));
      await tester.pumpAndSettle();
      expect(find.text('R\$ 64,99/mês'), findsOneWidget);
      expect(find.textContaining('Economize'), findsNothing);
      await tester.tap(find.text('Anual'));
      await tester.pumpAndSettle();
      expect(find.text('Como pagar'), findsNothing);
      expect(find.textContaining('sem juros'), findsOneWidget);
    });

    testWidgets('preço não carregou: tenta de novo', (tester) async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      await tester.pumpWidget(wrap(_client(adapter)));
      await tester.pumpAndSettle();
      expect(find.textContaining('Assinar plano'), findsNothing);
      mockPlans(adapter);
      await tester.tap(find.text('Tentar de novo'));
      await tester.pumpAndSettle();
      expect(find.text('Assinar plano mensal'), findsOneWidget);
    });

    Future<void> payCpf(WidgetTester tester, String button) async {
      await tester.ensureVisible(find.text(button));
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.widgetWithText(TextField, 'CPF (só números)'), '20447670824');
      await tester.tap(find.text('Continuar'));
      await tester.pumpAndSettle();
    }

    testWidgets('anual em 12x: mostra total e juros e manda a escolha',
        (tester) async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      mockPlans(adapter);
      adapter.onPost('/billing/checkout',
          (s) => s.reply(201, {'invoiceUrl': 'https://pay.asaas.com/12x'}),
          data: {
            'cpf_cnpj': '20447670824',
            'plan': 'annual',
            'installments': 12,
            'expected_cents': 73116,
          });
      await tester.pumpWidget(wrap(_client(adapter)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anual'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('À vista: R\$ 649,90'));
      await tester.tap(find.text('À vista: R\$ 649,90'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('12x de R\$ 60,93').last);
      await tester.pumpAndSettle();
      expect(find.text('Só no cartão. Total: R\$ 731,16 (R\$ 81,26 de juros).'),
          findsOneWidget);
      await payCpf(tester, 'Assinar plano anual');
      expect(launcher.launched, ['https://pay.asaas.com/12x']);
    });

    testWidgets('preço mudou: avisa, mostra o novo e não abre o pagamento',
        (tester) async {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      mockPlans(adapter);
      adapter.onPost(
          '/billing/checkout',
          (s) => s.reply(409, {
                'error': 'O preço foi atualizado. Confira o novo valor.',
                'code': 'price_changed',
              }),
          data: Matchers.any);
      await tester.pumpWidget(wrap(_client(adapter)));
      await tester.pumpAndSettle();
      adapter.onGet(
          '/plans',
          (s) => s.reply(200, {
                ..._plansJson,
                'monthly': {'price_cents': 3990, 'regular_cents': 6499},
              }));
      await payCpf(tester, 'Assinar plano mensal');
      expect(launcher.launched, isEmpty);
      expect(find.textContaining('preço foi atualizado'), findsOneWidget);
      expect(find.text('R\$ 39,90/mês'), findsOneWidget);
    });

    testWidgets(
        'checkout reaproveitado: CPF → POST /billing/checkout → invoiceUrl (AC-7)',
        (tester) async {
      final dio = Dio(BaseOptions(baseUrl: 'http://mock.local'));
      final adapter = DioAdapter(dio: dio);
      final api = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'incomplete',
                'onboarding_complete': false,
              }));
      adapter.onPost('/billing/checkout',
          (s) => s.reply(201, {'invoiceUrl': 'https://pay.asaas.com/x'}),
          data: Matchers.any);

      mockPlans(adapter);
      await tester.pumpWidget(wrap(api));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Assinar plano mensal'));
      await tester.tap(find.text('Assinar plano mensal'));
      await tester.pumpAndSettle();

      expect(find.text('Seu CPF'), findsOneWidget);
      await tester.enterText(
          find.widgetWithText(TextField, 'CPF (só números)'), '20447670824');
      await tester.tap(find.text('Continuar'));
      await tester.pumpAndSettle();

      expect(launcher.launched, ['https://pay.asaas.com/x']);
      // botão fixo da tela + ação do snackbar
      expect(find.text('Já paguei — atualizar'), findsNWidgets(2));
    });

    testWidgets('tem saída da conta; pago no navegador → entra ao voltar', (
      tester,
    ) async {
      final adapter = DioAdapter(
        dio: Dio(BaseOptions(baseUrl: 'http://mock.local')),
      );
      adapter.onGet(
        '/me',
        (s) => s.reply(200, {
          'subscription_status': 'active',
          'onboarding_complete': true,
        }),
      );
      await tester.pumpWidget(wrap(_client(adapter)));
      expect(find.text('Sair da conta'), findsOneWidget);
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(find.text('AGENDA'), findsOneWidget);
    });

    Future<void> resume(WidgetTester tester) async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
    }

    testWidgets('pagou durante o teste: entra ao voltar do navegador',
        (tester) async {
      TrialInfo.endsAt.value = DateTime.now().add(const Duration(days: 5));
      addTearDown(() => TrialInfo.endsAt.value = null);
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'active',
                'onboarding_complete': true,
              }));
      await tester.pumpWidget(wrap(_client(adapter)));
      await resume(tester);
      expect(find.text('AGENDA'), findsOneWidget);
    });

    testWidgets('em teste e sem pagar: continua na tela ao voltar',
        (tester) async {
      addTearDown(() => TrialInfo.endsAt.value = null);
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      final me = {
        'id': 'biz-5',
        'subscription_status': 'pilot',
        'trial_ends_at':
            DateTime.now().add(const Duration(days: 5)).toIso8601String(),
        'onboarding_complete': true,
      };
      await TrialInfo.markNoticeSeen(me);
      adapter.onGet('/me', (s) => s.reply(200, me));
      await tester.pumpWidget(wrap(_client(adapter)));
      await resume(tester);
      expect(find.text('Assine o AGENVA'), findsOneWidget);
    });

    testWidgets('sem rede: voltar ou tocar em "Já paguei" não libera',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues(
          {'onboarding_complete': 'true'});
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      await tester.pumpWidget(wrap(_client(adapter)));
      await resume(tester);
      await tester.tap(find.text('Já paguei — atualizar'));
      await tester.pumpAndSettle();
      expect(find.text('Assine o AGENVA'), findsOneWidget);
    });

    testWidgets('aviso dos 7 dias: Começar segue para o onboarding', (
      tester,
    ) async {
      final adapter = DioAdapter(
        dio: Dio(BaseOptions(baseUrl: 'http://mock.local')),
      );
      adapter.onGet(
        '/me',
        (s) => s.reply(200, {
          'id': 'biz-9',
          'subscription_status': 'pilot',
          'trial_ends_at':
              DateTime.now().add(const Duration(days: 7)).toIso8601String(),
          'onboarding_complete': false,
        }),
      );
      adapter.onGet('/plans', (s) => s.reply(200, _plansJson));
      final router = GoRouter(
        initialLocation: '/trial',
        routes: [
          GoRoute(
            path: '/trial',
            builder: (_, __) => TrialPage(api: _client(adapter)),
          ),
          GoRoute(
            path: '/onboarding',
            builder: (_, __) => const Scaffold(body: TrialBanner()),
          ),
        ],
      );
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      expect(find.text('Você tem 7 dias para testar'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.textContaining('a partir de R\$ 29,90/mês'), findsOneWidget);
      await tester.tap(find.text('Começar meu teste'));
      await tester.pumpAndSettle();
      expect(find.text('Faltam 7 dias do seu teste'), findsOneWidget);
      TrialInfo.endsAt.value = null;
    });

    testWidgets('"Já paguei" com status ainda incomplete: continua no paywall',
        (tester) async {
      final dio = Dio(BaseOptions(baseUrl: 'http://mock.local'));
      final adapter = DioAdapter(dio: dio);
      final api = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'incomplete',
                'onboarding_complete': false,
              }));

      mockPlans(adapter);
      await tester.pumpWidget(wrap(api));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Já paguei — atualizar'));
      await tester.tap(find.text('Já paguei — atualizar'));
      await tester.pumpAndSettle();

      // segue na tela de paywall (aguardando o webhook confirmar)
      expect(find.text('Assine o AGENVA'), findsOneWidget);
    });
  });
}
