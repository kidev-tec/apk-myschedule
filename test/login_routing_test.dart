// F-R1 (review t_f86afc50): o login da página (email E Google) tem que
// rotear pelo gate do paywall — resolveEntryRoute (SPEC §4) — igual ao
// redirect do router no main.dart. `incomplete` cai no /paywall ANTES do
// onboarding (ADR-1); pilot nunca vê paywall (RF-F5).
//
// O AuthState autenticado precisa de um `User` real (User._ é privado), daí
// o FirebaseAuthPlatform fake só pra `FirebaseAuth.instance.currentUser`
// devolver o wrapper — o login em si é feito pelo controller fake.

import 'package:firebase_auth/firebase_auth.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';

import 'package:minha_agenda/core/api/api_client.dart';
import 'package:minha_agenda/core/auth/auth_controller.dart';
import 'package:minha_agenda/features/auth/login_page.dart';

ApiClient _client(DioAdapter adapter) => ApiClient(
    adapter: adapter,
    // sem Firebase nos testes do gate (evita channel pigeon do auth)
    idToken: ({bool forceRefresh = false}) async => null);

/// Controller que só interessa o ESTADO autenticado: o login em si
/// (Firebase/Google) não é o que se testa aqui, e sim o roteamento pós-login.
class _RoutingAuthController extends AuthController {
  _RoutingAuthController(AuthState initial) : super.forTest(initial: initial);

  @override
  Future<void> signInWithEmail(String email, String password) async {}

  @override
  Future<void> signInWithGoogle() async {}

  @override
  Future<void> syncWithBackend() async {}
}

class _FakeMultiFactor extends MultiFactorPlatform {
  _FakeMultiFactor(super.auth);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _TestUserPlatform extends UserPlatform {
  _TestUserPlatform(FirebaseAuthPlatform auth)
      : super(
          auth,
          _FakeMultiFactor(auth),
          PigeonUserDetails(
            userInfo: PigeonUserInfo(
              uid: 'test-uid',
              email: 'a@b.com',
              isAnonymous: false,
              isEmailVerified: true,
            ),
            providerData: const [],
          ),
        );

  @override
  Future<String?> getIdToken(bool forceRefresh) async => 'tok';

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Platform mínima: `currentUser` devolve um user pra `User._` público.
class _FakeAuthPlatform extends FirebaseAuthPlatform {
  UserPlatform? _user;

  void signInUser() => _user ??= _TestUserPlatform(this);

  @override
  UserPlatform? get currentUser => _user;

  @override
  FirebaseAuthPlatform delegateFor({required FirebaseApp app}) => this;

  @override
  FirebaseAuthPlatform setInitialValues({
    PigeonUserDetails? currentUser,
    String? languageCode,
  }) =>
      this;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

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

  @override
  List<FirebaseAppPlatform> get apps => _apps.values.toList();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    FirebasePlatform.instance = _FakeFirebasePlatform();
    await Firebase.initializeApp();
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    FirebaseAuthPlatform.instance = _FakeAuthPlatform()..signInUser();
  });

  /// User autenticado de verdade (via currentUser do platform fake).
  AuthState authenticated() =>
      AuthState(user: FirebaseAuth.instance.currentUser, idToken: 'tok');

  GoRouter router(ApiClient api) => GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', builder: (_, __) => LoginPage(api: api)),
          GoRoute(
              path: '/paywall',
              builder: (_, __) => const Scaffold(body: Text('MARK-PAYWALL'))),
          GoRoute(
              path: '/onboarding',
              builder: (_, __) =>
                  const Scaffold(body: Text('MARK-ONBOARDING'))),
          GoRoute(
              path: '/agenda',
              builder: (_, __) => const Scaffold(body: Text('MARK-AGENDA'))),
        ],
      );

  DioAdapter meAdapter() =>
      DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));

  Future<void> pump(WidgetTester tester, ApiClient api) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        authControllerProvider
            .overrideWith((ref) => _RoutingAuthController(authenticated())),
      ],
      child: MaterialApp.router(routerConfig: router(api)),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> loginWithEmail(WidgetTester tester) async {
    await tester.enterText(find.widgetWithText(TextField, 'E-mail'), 'a@b.com');
    await tester.enterText(
        find.widgetWithText(TextField, 'Senha'), 'segredo123');
    await tester.ensureVisible(find.text('Entrar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Entrar'));
    await tester.pumpAndSettle();
  }

  group('F-R1: login email roteia pelo gate (SPEC §4)', () {
    testWidgets(
        'incomplete → /paywall ANTES do onboarding (não vai pro setup grátis)',
        (tester) async {
      final adapter = meAdapter();
      final api = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'incomplete',
                'onboarding_complete': false,
              }));
      await pump(tester, api);

      await loginWithEmail(tester);

      expect(find.text('MARK-PAYWALL'), findsOneWidget);
      expect(find.text('MARK-ONBOARDING'), findsNothing);
    });

    testWidgets('pilot → nunca vê o paywall, segue o fluxo normal (RF-F5)',
        (tester) async {
      final adapter = meAdapter();
      final api = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'pilot',
                'onboarding_complete': false,
              }));
      await pump(tester, api);

      await loginWithEmail(tester);

      expect(find.text('MARK-PAYWALL'), findsNothing);
      expect(find.text('MARK-ONBOARDING'), findsOneWidget);
    });
  });

  group('F-R1: login Google roteia pelo gate (SPEC §4)', () {
    testWidgets('incomplete → /paywall (mesma regra do email)', (tester) async {
      final adapter = meAdapter();
      final api = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'incomplete',
                'onboarding_complete': false,
              }));
      await pump(tester, api);

      await tester.ensureVisible(find.text('Continuar com Google'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continuar com Google'));
      await tester.pumpAndSettle();

      expect(find.text('MARK-PAYWALL'), findsOneWidget);
      expect(find.text('MARK-ONBOARDING'), findsNothing);
    });

    testWidgets('pilot → /agenda com onboarding completo (RF-F5)',
        (tester) async {
      final adapter = meAdapter();
      final api = _client(adapter);
      adapter.onGet(
          '/me',
          (s) => s.reply(200, {
                'subscription_status': 'pilot',
                'onboarding_complete': true,
              }));
      await pump(tester, api);

      await tester.ensureVisible(find.text('Continuar com Google'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continuar com Google'));
      await tester.pumpAndSettle();

      expect(find.text('MARK-PAYWALL'), findsNothing);
      expect(find.text('MARK-AGENDA'), findsOneWidget);
    });
  });
}
