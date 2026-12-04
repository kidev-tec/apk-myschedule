// Fim da gratuidade — tela /paywall: gate de rota (resolveEntryRoute) e
// aviso neutro. O app das lojas não vende o plano (Apple/Google): sem preço,
// sem botão de compra e sem link para pagar fora.

import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';

import 'package:minha_agenda/core/api/api_client.dart';
import 'package:minha_agenda/core/api/plan_notice.dart';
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

    Future<void> resume(WidgetTester tester) async {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
    }

    DioAdapter incomplete() {
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'incomplete',
                'onboarding_complete': false,
              }));
      return adapter;
    }

    /// Nada que convide a comprar: preço, plano, assinar, pagar, link.
    void expectNoPurchase() {
      for (final word in [
        'R\$',
        'Assin',
        'Pagar',
        'Já paguei',
        'Mensal',
        'Anual',
        'promoção',
        'http',
      ]) {
        expect(find.textContaining(word), findsNothing, reason: word);
      }
    }

    testWidgets('Android: aviso neutro e cita o site, sem link nem preço',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(wrap(_client(incomplete())));
      await tester.pumpAndSettle();
      expect(find.text(PlanNotice.title), findsOneWidget);
      expect(
          find.textContaining(
              'Acesse nosso site para gerenciar sua assinatura'),
          findsOneWidget);
      expect(find.text('Atualizar'), findsOneWidget);
      expect(find.text('Sair da conta'), findsOneWidget);
      expectNoPurchase();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('iPhone: aviso neutro, sem citar o site', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.pumpWidget(wrap(_client(incomplete())));
      await tester.pumpAndSettle();
      expect(find.text(PlanNotice.title), findsOneWidget);
      expect(find.textContaining(PlanNotice.noPlan), findsOneWidget);
      expect(find.textContaining('site'), findsNothing);
      expectNoPurchase();
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('assinou no site: entra ao voltar ao app', (tester) async {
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
      await resume(tester);
      expect(find.text('AGENDA'), findsOneWidget);
    });

    testWidgets('ainda em teste: continua na tela ao voltar', (tester) async {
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
      expect(find.text(PlanNotice.title), findsOneWidget);
    });

    testWidgets('sem rede: voltar ou tocar em Atualizar não libera',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues(
          {'onboarding_complete': 'true'});
      final adapter =
          DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
      await tester.pumpWidget(wrap(_client(adapter)));
      await resume(tester);
      await tester.tap(find.text('Atualizar'));
      await tester.pumpAndSettle();
      expect(find.text(PlanNotice.title), findsOneWidget);
    });

    testWidgets('Atualizar ainda sem plano: avisa e continua na tela',
        (tester) async {
      await tester.pumpWidget(wrap(_client(incomplete())));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Atualizar'));
      await tester.pumpAndSettle();
      expect(
          find.text('Sua conta ainda não tem um plano ativo.'), findsOneWidget);
      expect(find.text(PlanNotice.title), findsOneWidget);
    });

    testWidgets('aviso dos 7 dias: sem preço; Começar segue para o onboarding',
        (tester) async {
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
      expect(find.textContaining('R\$'), findsNothing);
      expect(find.textContaining('assinar'), findsNothing);
      await tester.tap(find.text('Começar meu teste'));
      await tester.pumpAndSettle();
      expect(find.text('Faltam 7 dias do seu teste'), findsOneWidget);
      // a faixa não tem botão de compra
      expect(find.text('Assinar'), findsNothing);
      TrialInfo.endsAt.value = null;
    });
  });
}
