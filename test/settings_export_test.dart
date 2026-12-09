// RF-S3 (SPEC-seguranca-lgpd v1.0.0) — botão "Exportar meus dados" na tela de
// configurações: baixa GET /v1/me/export, serializa JSON e entrega ao sink
// (produção: arquivo temporário + share sheet nativo; IO real não roda no
// FakeAsync do widget test, por isso o sink é injetável).

import 'dart:async';
import 'dart:convert';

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
import 'package:minha_agenda/features/settings/device_token_service.dart';
import 'package:minha_agenda/features/settings/push_init_service.dart';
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

class _FakeAuth extends AuthController {
  _FakeAuth() : super.forTest();
}

Future<void> _pumpSettings(
  WidgetTester tester,
  DioAdapter adapter, {
  Future<void> Function(String body)? exportSink,
}) async {
  final push = PushInitService(
      tokens: DeviceTokenService(dio: adapter.dio),
      readToken: () => Completer<String?>().future);
  final auth = _FakeAuth();
  final router = GoRouter(initialLocation: '/s', routes: [
    GoRoute(
        path: '/s',
        builder: (_, __) => SettingsPage(
            api: ApiClient(adapter: adapter),
            push: push,
            exportSink: exportSink)),
    GoRoute(
        path: '/login',
        builder: (_, __) => const Scaffold(body: Text('LOGIN'))),
  ]);
  await tester.pumpWidget(ProviderScope(
    overrides: [authControllerProvider.overrideWith((ref) => auth)],
    child: MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('pt', 'BR')],
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    FirebasePlatform.instance = _FakeFirebasePlatform();
    await Firebase.initializeApp();
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('exporta: GET /me/export → JSON no sink + feedback de sucesso',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final adapter =
        DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
    var exportCalls = 0;
    String? captured;
    adapter.onGet(
        '/me',
        (s) => s.reply(200, {
              'name': 'Studio',
              'business_type': 'beauty',
              'subscription_status': 'active',
              'email': 'x@t.com',
            }));
    adapter.onGet('/me/export', (s) {
      exportCalls++;
      return s.reply(200, {
        'exported_at': '2026-12-08T12:00:00Z',
        'business': [
          {'id': 'biz-1', 'name': 'Studio'}
        ],
        'clients': [
          {'id': 'cli-1', 'name': 'Ana'}
        ],
      });
    });

    await _pumpSettings(tester, adapter,
        exportSink: (body) async => captured = body);
    await tester.ensureVisible(find.text('Exportar meus dados'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Exportar meus dados'));
    await tester.pumpAndSettle();

    expect(exportCalls, 1);
    expect(captured, isNotNull, reason: 'JSON nunca chegou ao sink');
    final json = jsonDecode(captured!) as Map<String, dynamic>;
    expect(json['business'][0]['id'], 'biz-1');
    expect(json['clients'][0]['name'], 'Ana');
    expect(json['exported_at'], '2026-12-08T12:00:00Z');
    // feedback de sucesso
    expect(find.text('Seus dados foram exportados'), findsOneWidget);
  });

  testWidgets('limite 1/hora (429): mostra a mensagem da API', (tester) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    var sinkHits = 0;
    final adapter =
        DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
    adapter.onGet(
        '/me',
        (s) => s.reply(200, {
              'name': 'Studio',
              'business_type': 'beauty',
              'subscription_status': 'active',
              'email': 'x@t.com',
            }));
    adapter.onGet(
        '/me/export',
        (s) => s.reply(429, {
              'error':
                  'Exportação disponível 1 vez por hora. Tente novamente mais tarde.',
            }));

    await _pumpSettings(tester, adapter,
        exportSink: (body) async => sinkHits++);
    await tester.ensureVisible(find.text('Exportar meus dados'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Exportar meus dados'));
    await tester.pumpAndSettle();

    expect(
        find.text(
            'Exportação disponível 1 vez por hora. Tente novamente mais tarde.'),
        findsOneWidget);
    expect(sinkHits, 0);
    expect(find.text('Seus dados foram exportados'), findsNothing);
  });
}
