// Switch "E-mails de novidades" no settings (SPEC-retencao RF-R8 / AC10):
// PATCH /me {retention_opt_in} + refetch; erro humano com revert.
import 'dart:typed_data';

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

/// Adapter que grava os bodies de PATCH p/ inspeção e repassa ao DioAdapter.
class _CaptureAdapter implements HttpClientAdapter {
  final HttpClientAdapter _inner;
  final List<Map<String, dynamic>> _patches;
  _CaptureAdapter(this._inner, this._patches);

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future? cancelFuture) async {
    if (options.method == 'PATCH' && options.path.contains('/me')) {
      _patches.add(Map<String, dynamic>.from(options.data as Map));
    }
    return _inner.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);
}

/// Dispara [onPatch] quando um PATCH passa (simula o servidor gravando).
class _FlagAdapter implements HttpClientAdapter {
  final HttpClientAdapter _inner;
  final void Function() _onPatch;
  _FlagAdapter(this._inner, this._onPatch);

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future? cancelFuture) async {
    if (options.method == 'PATCH') _onPatch();
    return _inner.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);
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
  late Map<String, dynamic> me;
  final patches = <Map<String, dynamic>>[];

  setUp(() {
    patches.clear();
    me = {
      'name': 'Studio Teste',
      'business_type': 'beauty',
      'subscription_status': 'active',
      'retention_opt_in': false,
      'email': 'x@t.com',
    };
    FlutterSecureStorage.setMockInitialValues({});
    final dio = Dio(BaseOptions(baseUrl: 'http://mock.local'));
    adapter = DioAdapter(dio: dio);
    // Captura o body do PATCH no adapter (o ApiClient cria Dio próprio)
    final capture = _CaptureAdapter(adapter.dio.httpClientAdapter, patches);
    adapter.dio.httpClientAdapter = capture;
    api = ApiClient(adapter: capture);
    // /me responde o estado corrente (mutável IN PLACE — o refetch lê o novo)
    adapter.onGet('/me', (s) => s.reply(200, me));
    adapter.onPatch('/me', (s) => s.reply(200, me), data: Matchers.any);
  });

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(_wrap(api));
    await tester.pumpAndSettle();
  }

  testWidgets('estado inicial do /me (false)', (tester) async {
    await pumpPage(tester);
    final sw = tester.widget<SwitchListTile>(
        find.byKey(const Key('retention-emails-switch')));
    expect(sw.value, isFalse);
  });

  testWidgets('ligar dispara PATCH e refetch mostra o novo valor',
      (tester) async {
    // "Servidor grava" = muta o mapa que /me serve, no momento do PATCH
    // (http_mock_adapter: handler roda no registro; o corpo serializa no
    // completion → o refetch pós-PATCH lê o valor novo do MESMO mapa).
    api.dio.httpClientAdapter = _FlagAdapter(
        api.dio.httpClientAdapter, () => me['retention_opt_in'] = true);
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('retention-emails-switch')));
    await tester.pumpAndSettle();
    expect(patches, [
      {'retention_opt_in': true}
    ]);
    final sw = tester.widget<SwitchListTile>(
        find.byKey(const Key('retention-emails-switch')));
    expect(sw.value, isTrue);
  });

  testWidgets('erro no PATCH: mensagem humana e valor revertido',
      (tester) async {
    adapter.onPatch('/me', (s) => s.reply(500, {'error': 'Falhou mesmo'}),
        data: Matchers.any);
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('retention-emails-switch')));
    await tester.pumpAndSettle();
    expect(find.text('Falhou mesmo'), findsOneWidget);
    final sw = tester.widget<SwitchListTile>(
        find.byKey(const Key('retention-emails-switch')));
    expect(sw.value, isFalse); // /me continua dizendo false
  });
}
