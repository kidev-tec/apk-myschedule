// Banner de assinatura da agenda (SPEC-retencao RF-R8 / AC10).
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:minha_agenda/core/api/api_client.dart';
import 'package:minha_agenda/features/agenda/widgets/trial_banner.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _FakeLauncher extends UrlLauncherPlatform {
  final List<(String, PreferredLaunchMode)> calls = [];
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    calls.add((url, options.mode));
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final _FakeLauncher launcher = _FakeLauncher();
  final now = DateTime(2026, 12, 4, 12);

  late DioAdapter adapter;
  late ApiClient api;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    launcher.calls.clear();
    adapter = DioAdapter(dio: Dio(BaseOptions(baseUrl: 'http://mock.local')));
    api = ApiClient(
        adapter: adapter,
        idToken: ({bool forceRefresh = false}) async => 'tok');
  });

  /// Registra /me e /billing/subscription com literais inline (padrão da
  /// casa: nunca closure sobre variável mutável) e bombeia o banner.
  /// [widgetKey] força estado NOVO entre iterações do mesmo teste.
  Future<void> pumpWith(
    WidgetTester tester, {
    Map<String, dynamic> meResp = const {},
    Map<String, dynamic> subResp = const {},
    Key? widgetKey,
  }) async {
    adapter.onGet('/me', (s) => s.reply(200, meResp));
    adapter.onGet('/billing/subscription', (s) => s.reply(200, subResp));
    UrlLauncherPlatform.instance = launcher;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body:
                SubscriptionBanner(key: widgetKey, api: api, now: () => now))));
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> meOf(String status, {DateTime? trialEnd}) => {
        'id': 'u1',
        'subscription_status': status,
        if (trialEnd != null) 'trial_ends_at': trialEnd.toIso8601String(),
      };

  group('visibilidade (AC10)', () {
    testWidgets('pilot com 5 dias: oculto', (tester) async {
      await pumpWith(tester,
          meResp: meOf('pilot', trialEnd: now.add(const Duration(days: 5))));
      expect(find.byKey(const Key('retention-subscribe')), findsNothing);
    });

    testWidgets('pilot com 3 dias: visível', (tester) async {
      await pumpWith(tester,
          meResp: meOf('pilot', trialEnd: now.add(const Duration(days: 3))));
      expect(find.text('Seu teste termina em 3 dia(s)'), findsOneWidget);
      expect(find.byKey(const Key('retention-subscribe')), findsOneWidget);
    });

    testWidgets('pilot vencido (incomplete efetivo): visível', (tester) async {
      await pumpWith(tester,
          meResp:
              meOf('pilot', trialEnd: now.subtract(const Duration(days: 1))));
      expect(find.text('Seu teste terminou'), findsOneWidget);
    });

    testWidgets('incomplete e past_due: visíveis; active/canceled: oculto',
        (tester) async {
      final cases = [
        ('incomplete', true),
        ('past_due', true),
        ('active', false),
        ('canceled', false),
      ];
      for (var i = 0; i < cases.length; i++) {
        final (status, visible) = cases[i];
        await pumpWith(tester, meResp: meOf(status), widgetKey: ValueKey(i));
        expect(find.byKey(const Key('retention-subscribe')),
            visible ? findsOneWidget : findsNothing,
            reason: status);
      }
    });

    testWidgets('/me falhou: oculto (sem dado, sem banner)', (tester) async {
      adapter.onGet('/me', (s) => s.reply(500, {'error': 'boom'}));
      adapter.onGet('/billing/subscription',
          (s) => s.reply(200, const <String, dynamic>{}));
      UrlLauncherPlatform.instance = launcher;
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: SubscriptionBanner(api: api, now: () => now))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('retention-subscribe')), findsNothing);
    });
  });

  group('tap assinar (AC10)', () {
    testWidgets('usa subscription_url do contrato §5', (tester) async {
      await pumpWith(tester, meResp: meOf('incomplete'), subResp: {
        'status': 'incomplete',
        'subscription_url': 'https://agenva.app.br/assinatura?x'
      });
      await tester.tap(find.byKey(const Key('retention-subscribe')));
      await tester.pumpAndSettle();
      expect(launcher.calls, [
        (
          'https://agenva.app.br/assinatura?x',
          PreferredLaunchMode.externalApplication
        )
      ]);
    });

    testWidgets('sem subscription_url: fallback do site', (tester) async {
      await pumpWith(tester, meResp: meOf('past_due'));
      await tester.tap(find.byKey(const Key('retention-subscribe')));
      await tester.pumpAndSettle();
      expect(launcher.calls, [
        (
          'https://agenva.app.br/assinatura',
          PreferredLaunchMode.externalApplication
        )
      ]);
    });
  });

  group('lembrar depois (AC10)', () {
    testWidgets('esconde 24h (chave retention_banner_dismissed_at)',
        (tester) async {
      await pumpWith(tester,
          meResp: meOf('pilot', trialEnd: now.add(const Duration(days: 2))));
      await tester.tap(find.byKey(const Key('retention-dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('retention-subscribe')), findsNothing);

      // re-pump (estado novo): continua escondido dentro de 24h
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SubscriptionBanner(
                  key: const ValueKey('re'), api: api, now: () => now))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('retention-subscribe')), findsNothing);

      // depois de 24h+1min: volta
      FlutterSecureStorage.setMockInitialValues({
        'retention_banner_dismissed_at':
            now.subtract(const Duration(hours: 25)).toIso8601String(),
      });
      final later = now.add(const Duration(hours: 24, minutes: 1));
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SubscriptionBanner(
                  key: const ValueKey('later'), api: api, now: () => later))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('retention-subscribe')), findsOneWidget);
    });
  });
}
