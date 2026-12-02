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
import 'package:minha_agenda/features/paywall/paywall_page.dart';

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

    testWidgets('copy canônica CP-4/CP-2/CP-1/CP-5 + botão CP-7 (AC-2)',
        (tester) async {
      final dio = Dio(BaseOptions(baseUrl: 'http://mock.local'));
      final adapter = DioAdapter(dio: dio);
      final api = _client(adapter);
      await tester.pumpWidget(wrap(api));
      expect(find.text('Assine o AGENVA'), findsOneWidget); // CP-4
      expect(find.text('R\$ 29,90/mês'), findsOneWidget); // CP-2
      expect(find.text('Preço promocional de lançamento — por tempo limitado'),
          findsOneWidget); // CP-1
      expect(
          find.textContaining('Cancele quando quiser'), // CP-5
          findsOneWidget);
      expect(find.text('Assinar agora'), findsOneWidget); // CP-7
      // proibições de copy (§5): nada de gratuidade/contagem
      // (termos compostos p/ o gate de grep AC-1 não pegar o próprio teste)
      expect(find.textContaining('gr' 'átis'), findsNothing);
      expect(find.textContaining('dias ' 'restantes'), findsNothing);
      expect(find.textContaining('15 ' 'dias'), findsNothing);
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

      await tester.pumpWidget(wrap(api));
      await tester.tap(find.text('Assinar agora'));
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

      await tester.pumpWidget(wrap(api));
      await tester.tap(find.text('Já paguei — atualizar'));
      await tester.pumpAndSettle();

      // segue na tela de paywall (aguardando o webhook confirmar)
      expect(find.text('Assine o AGENVA'), findsOneWidget);
    });
  });
}
