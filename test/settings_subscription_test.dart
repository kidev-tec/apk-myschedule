// Fim da gratuidade (SPEC-fim-gratuidade-APK v1.0.0): card Assinatura no
// settings — estados pós-fim-da-gratuidade (incomplete/pilot) + regressão (active,
// past_due) + checkout Asaas. A página usa ApiClient() direto; os testes
// mockam o adapter global do Dio (mesma técnica do client_form).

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

    adapter.onGet('/plans', (s) => s.reply(200, _plansJson));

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

  testWidgets(
      'incomplete: label Assine o AGENVA + preço promocional + botão Assinar agora',
      (tester) async {
    await pumpPage(tester);
    expect(find.text('Assine o AGENVA'), findsOneWidget);
    expect(find.text('Assinar agora'), findsOneWidget);
    // preço e mensagem do painel
    expect(find.text('R\$ 29,90/mês'), findsOneWidget);
    expect(find.text('Mensagem do painel'), findsOneWidget);
  });

  testWidgets('em teste: dias restantes COM botão de assinar', (tester) async {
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
    expect(find.text('Assinar agora'), findsOneWidget);
  });

  testWidgets('pilot: acesso liberado, SEM botão de assinar (RF-F5)',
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
    expect(find.text('Assinar agora'), findsNothing);
  });

  testWidgets('active: sem botão de assinar', (tester) async {
    adapter.onGet(
        '/me',
        (s) => s.reply(200, {
              'name': 'Studio Teste',
              'subscription_status': 'active',
              'email': 'x@t.com',
            }));
    await pumpPage(tester);
    expect(find.text('Assinatura ativa'), findsOneWidget);
    expect(find.text('Assinar agora'), findsNothing);
  });

  testWidgets('past_due: copy de pagamento pendente + botão (RF-F8)',
      (tester) async {
    adapter.onGet(
        '/me',
        (s) => s.reply(200, {
              'name': 'Studio Teste',
              'subscription_status': 'past_due',
              'email': 'x@t.com',
            }));
    await pumpPage(tester);
    expect(find.text('Pagamento pendente'), findsOneWidget);
    expect(find.text('Pagar agora'), findsOneWidget);
    // quem já assinou paga o preço contratado: sem preço novo no card
    expect(find.textContaining('/mês'), findsNothing);
  });

  testWidgets('Assinar agora abre a escolha do plano', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('Assinar agora'));
    await tester.pumpAndSettle();
    expect(find.text('ASSINATURA'), findsOneWidget);
  });

  testWidgets('sem preço do painel: card continua sem valor', (tester) async {
    adapter.onGet('/plans', (s) => s.reply(500, {}));
    await pumpPage(tester);
    expect(find.text('Assinar agora'), findsOneWidget);
    expect(find.textContaining('/mês'), findsNothing);
  });
}
