// Card Assinatura no settings: só a situação do plano. O app das lojas não
// vende (Apple/Google): sem preço, sem "Assinar agora", sem "Pagar agora".

import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';

import 'package:minha_agenda/core/api/api_client.dart';
import 'package:minha_agenda/core/auth/auth_controller.dart';
import 'package:minha_agenda/features/settings/settings_page.dart';

/// Firebase mockado (padrão do login_page_test): o AuthController toca
/// FirebaseAuth.instance no construtor, e o settings lê authControllerProvider.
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

class _FakeAuthController extends AuthController {
  _FakeAuthController() : super.forTest();
}

Widget _wrap(ApiClient api) {
  final router = GoRouter(initialLocation: '/settings', routes: [
    GoRoute(path: '/settings', builder: (_, __) => SettingsPage(api: api)),
    GoRoute(
        path: '/subscription',
        builder: (_, __) => const Scaffold(body: Text('ASSINATURA'))),
    GoRoute(
        path: '/login',
        builder: (_, __) => const Scaffold(body: Text('LOGIN'))),
  ]);
  return ProviderScope(
    overrides: [
      authControllerProvider.overrideWith((ref) => _FakeAuthController()),
    ],
    child: MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('pt', 'BR')],
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    FirebasePlatform.instance = _FakeFirebasePlatform();
    await Firebase.initializeApp();
  });

  late DioAdapter adapter;
  late ApiClient api;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    final dio = Dio(BaseOptions(baseUrl: 'http://mock.local'));
    adapter = DioAdapter(dio: dio);
    api = ApiClient(adapter: adapter);

    // default: novo usuário pós-fim-da-gratuidade (SPEC §3.1)
    adapter.onGet(
        '/me',
        (s) => s.reply(200, {
              'name': 'Studio Teste',
              'business_type': 'beauty',
              'subscription_status': 'incomplete',
              'email': 'x@t.com',
            }));
  });

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();
  }

  /// Nada que convide a comprar no card.
  void expectNoPurchase() {
    for (final word in ['Assinar', 'Pagar', 'R\$', '/mês']) {
      expect(find.textContaining(word), findsNothing, reason: word);
    }
  }

  testWidgets('incomplete: sem plano ativo, sem preço nem botão de compra',
      (tester) async {
    await pumpPage(tester);
    expect(find.text('Sua conta não tem um plano ativo.'), findsOneWidget);
    expectNoPurchase();
  });

  testWidgets('em teste: dias restantes, sem botão de assinar', (tester) async {
    adapter.onGet(
      '/me',
      (s) => s.reply(200, {
        'name': 'Studio Teste',
        'subscription_status': 'pilot',
        'trial_ends_at':
            DateTime.now().add(const Duration(days: 5)).toIso8601String(),
        'email': 'x@t.com',
      }),
    );
    await pumpPage(tester);
    expect(find.text('Faltam 5 dias do seu teste'), findsOneWidget);
    expectNoPurchase();
  });

  testWidgets('pilot: acesso liberado, sem abrir a assinatura (RF-F5)',
      (tester) async {
    adapter.onGet(
        '/me',
        (s) => s.reply(200, {
              'name': 'Studio Teste',
              'subscription_status': 'pilot',
              'email': 'x@t.com',
            }));
    await pumpPage(tester);
    expect(find.text('Acesso liberado — grupo piloto'), findsOneWidget);
    await tester.tap(find.text('Acesso liberado — grupo piloto'));
    await tester.pumpAndSettle();
    expect(find.text('ASSINATURA'), findsNothing);
  });

  testWidgets('active, cancelado e vencido: só a situação', (tester) async {
    for (final (status, label) in [
      ('active', 'Plano ativo'),
      ('canceled', 'Plano cancelado'),
      ('past_due', 'Plano vencido'),
    ]) {
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'name': 'Studio Teste',
                'subscription_status': status,
                'email': 'x@t.com',
              }));
      await pumpPage(tester);
      expect(find.text(label), findsOneWidget);
      expectNoPurchase();
    }
  });

  testWidgets('tocar no card abre Minha assinatura', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('Sua conta não tem um plano ativo.'));
    await tester.pumpAndSettle();
    expect(find.text('ASSINATURA'), findsOneWidget);
  });
}
