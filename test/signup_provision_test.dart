// Cadastro/login com o router de verdade: a sessão fica pronta ANTES de a
// LoginPage terminar (o router a descarta). Até a 2.1.1 isso pulava o
// /auth/sync e a conta ficava em "usuário não sincronizado".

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
import 'package:minha_agenda/core/api/api_client.dart';
import 'package:minha_agenda/core/auth/auth_controller.dart';
import 'package:minha_agenda/features/paywall/paywall_page.dart';
import 'package:minha_agenda/main.dart';
import 'package:minha_agenda/core/auth/entry_route.dart';
import 'package:minha_agenda/core/auth/trial_info.dart';

ApiClient _client(HttpClientAdapter adapter) => ApiClient(
    adapter: adapter, idToken: ({bool forceRefresh = false}) async => null);

/// API sem a conta: /me dá 404 até o /auth/sync passar.
class _Api implements HttpClientAdapter {
  _Api({this.syncStatus = 201, this.trialEndsAt});
  final String? trialEndsAt;
  final int syncStatus;
  final calls = <String>[];
  bool exists = false;

  @override
  Future<ResponseBody> fetch(RequestOptions o, _, __) async {
    calls.add('${o.method} ${o.path}');
    if (o.path == '/auth/sync') {
      exists = syncStatus == 201;
      return _json(syncStatus, '{}');
    }
    return exists
        ? _json(
            200,
            '{"id":"b1","subscription_status":"${trialEndsAt == null ? 'incomplete' : 'pilot'}",'
            '"trial_ends_at":${trialEndsAt == null ? null : '"$trialEndsAt"'},'
            '"onboarding_complete":false}')
        : _json(404, '{"error":"Usuário não encontrado"}');
  }

  ResponseBody _json(int status, String body) =>
      ResponseBody.fromString(body, status, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      });

  @override
  void close({bool force = false}) {}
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

class _RaceAuth extends AuthController {
  _RaceAuth() : super.forTest(initial: const AuthState());

  void _authenticate() => state =
      AuthState(user: FirebaseAuth.instance.currentUser, idToken: 'tok');

  /// Listener autentica com o cadastro ainda na rede.
  @override
  Future<void> createAccount(String email, String password,
      {String? name}) async {
    await Future.delayed(const Duration(milliseconds: 300));
    _authenticate();
    await Future.delayed(const Duration(milliseconds: 900));
  }

  /// A credencial volta antes de o listener buscar o token.
  @override
  Future<void> signInWithEmail(String email, String password) async {
    await Future.delayed(const Duration(milliseconds: 300));
    Future.delayed(const Duration(milliseconds: 200), _authenticate);
  }

  @override
  Future<void> signInWithGoogle() => signInWithEmail('', '');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    FirebasePlatform.instance = _FakeFirebasePlatform();
    await Firebase.initializeApp();
  });

  setUp(
      () => FirebaseAuthPlatform.instance = _FakeAuthPlatform()..signInUser());

  Future<void> enter(WidgetTester tester, _Api api, String how) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        authControllerProvider.overrideWith((ref) => _RaceAuth()),
        entryApiProvider.overrideWithValue(_client(api)),
      ],
      child: Consumer(
          builder: (_, ref, __) =>
              MaterialApp.router(routerConfig: ref.watch(routerProvider))),
    ));
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pump();
    }

    if (how == 'Google') {
      await tap(find.text('Continuar com Google'));
    } else {
      if (how == 'Criar conta') {
        await tap(find.text('Criar conta'));
      }
      await tester.enterText(
          find.widgetWithText(TextField, 'E-mail'), 'a@b.com');
      await tester.enterText(
          find.widgetWithText(TextField, 'Senha'), 'segredo123');
      await tap(find.text(how).first);
    }
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  for (final flag in ['true', null]) {
    for (final how in ['Criar conta', 'Entrar', 'Google']) {
      testWidgets('$how (flag do aparelho: $flag) cria a conta → paywall',
          (tester) async {
        FlutterSecureStorage.setMockInitialValues(
            {if (flag != null) 'onboarding_complete': flag});
        final api = _Api();
        await enter(tester, api, how);
        expect(api.calls, contains('POST /auth/sync'));
        expect(find.byType(PaywallPage), findsOneWidget);
      });
    }
  }

  testWidgets('sync falhou: nunca abre a agenda pela flag de outra conta',
      (tester) async {
    FlutterSecureStorage.setMockInitialValues({'onboarding_complete': 'true'});
    for (final status in [404, 500]) {
      expect(
          await tester.runAsync(
              () => resolveEntryRoute(_client(_Api(syncStatus: status)))),
          '/paywall');
    }
  });

  testWidgets('conta recém-criada com degustação → aviso dos 7 dias',
      (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final api = _Api(
        trialEndsAt:
            DateTime.now().add(const Duration(days: 7)).toIso8601String());
    expect(
        await tester.runAsync(() => resolveEntryRoute(_client(api))), '/trial');
    expect(api.calls, ['GET /me', 'POST /auth/sync', 'GET /me']);
    TrialInfo.endsAt.value = null;
  });

  for (final (status, body, message) in [
    (
      503,
      '{"error":"Não cancelamos sua assinatura."}',
      'Não cancelamos sua assinatura.'
    ),
    (500, '{}', 'Algo deu errado no servidor. Tente novamente.'),
  ]) {
    testWidgets('excluir conta com erro $status mostra o motivo',
        (tester) async {
      final auth = AuthController.forTest(api: _client(_FailApi(status, body)));
      final container = ProviderContainer(overrides: [
        authControllerProvider.overrideWith((ref) => auth),
      ]);
      addTearDown(container.dispose);
      container.read(authControllerProvider);
      await tester.runAsync(auth.deleteAccount);
      expect(container.read(authControllerProvider).error, message);
      expect(container.read(authControllerProvider).isLoading, isFalse);
    });
  }
}

class _FailApi implements HttpClientAdapter {
  _FailApi(this.status, this.body);
  final int status;
  final String body;

  @override
  Future<ResponseBody> fetch(RequestOptions o, _, __) async =>
      ResponseBody.fromString(body, status, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType]
      });

  @override
  void close({bool force = false}) {}
}
