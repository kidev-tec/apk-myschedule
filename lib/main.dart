import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'core/auth/auth_controller.dart';
import 'core/auth/auth_gate.dart';
import 'features/auth/login_page.dart';
import 'features/auth/splash_page.dart';
import 'core/api/api_client.dart';
import 'core/storage/local_cache.dart';
import 'core/segment/segment_preset.dart';
import 'core/auth/entry_route.dart';
import 'core/api/paywall_flag.dart';
import 'core/auth/trial_info.dart';
import 'features/paywall/paywall_page.dart';
import 'features/paywall/promo_page.dart';
import 'features/paywall/subscription_page.dart';
import 'features/paywall/trial_page.dart';
import 'features/onboarding/onboarding_page.dart';
import 'features/agenda/agenda_page.dart';
import 'features/agenda/booking_wizard.dart' as booking;
import 'features/clients/clients_page.dart';
import 'features/clients/clients_ranking_page.dart';
import 'features/clients/client_form_page.dart';
import 'features/links/links_page.dart';
import 'features/notifications/notifications_page.dart';
import 'features/services/services_page.dart';
import 'features/settings/time_offs_page.dart';
import 'features/settings/waitlist_page.dart';
import 'features/finance/finance_home_page.dart';
import 'features/finance/receivables_page.dart';
import 'features/finance/cash_page.dart';
import 'features/finance/expenses_page.dart';
import 'features/finance/reports_page.dart';
import 'features/finance/cashflow_page.dart';
import 'features/finance/online_account_page.dart';
import 'features/settings/edit_business_page.dart';
import 'features/services/service_form_page.dart';
import 'features/settings/settings_page.dart';
import 'features/settings/theme_page.dart';
import 'features/settings/working_hours_page.dart';
import 'features/settings/push_init_service.dart';
import 'features/terms/terms_page.dart';
import 'core/push/promo_link.dart';
import 'core/push/push_events.dart';
import 'theme/app_theme.dart';
import 'theme/theme_palette.dart';

/// Segmento ativo do negócio (persistido; null = beauty default).
/// Messenger global: avisos de push com o app aberto (fora de qualquer tela).
final rootMessengerKey = GlobalKey<ScaffoldMessengerState>();

final segmentPresetProvider = StateProvider<SegmentPreset?>((ref) => null);

final routerProvider = Provider<GoRouter>((ref) {
  final authState = ref.watch(authControllerProvider);

  bool segmentLoaded = false;

  final router = GoRouter(
    // Quem já tem sessão nunca passa pelo login: espera na abertura.
    // o link que abriu o app fica em PendingPromo (o login vem antes dele)
    overridePlatformDefaultLocation: true,
    initialLocation: authState.isResolving || authState.isAuthenticated
        ? splashRoute
        : '/login',
    redirect: (context, state) async {
      final isAuthenticated = authState.isAuthenticated;
      if (!isAuthenticated && state.uri.path.startsWith(promoPrefix)) {
        PendingPromo.code = parsePromoCode(state.uri.path);
      }
      final target = authGate(
        isResolving: authState.isResolving,
        isAuthenticated: isAuthenticated,
        location: state.matchedLocation,
      );
      if (!authState.isResolving) {
        final promo = pendingPromoRoute(
          isAuthenticated: isAuthenticated,
          location: state.matchedLocation,
        );
        if (promo != null) return promo;
      }
      if (target == resolveOnboarding) {
        // Gate de entrada (SPEC §4): /me decide paywall (incomplete) ou
        // onboarding/agenda (active/pilot/canceled/past_due).
        return resolveEntryRoute(ref.read(entryApiProvider));
      }
      if (target != null) return target;

      // carrega o segmento do negócio uma vez por sessão (tema global)
      if (isAuthenticated && !segmentLoaded) {
        segmentLoaded = true;
        // fire-and-forget: tema default até chegar
        ApiClient().dio.get('/me').then((r) {
          final id = r.data['business_type'] as String?;
          debugPrint('[tema] GET /me → business_type=$id');
          if (id != null) {
            ref.read(segmentPresetProvider.notifier).state =
                SegmentPreset.byId(id);
          }
          // cor escolhida em Configurações → Tema (null = cor do segmento)
          ref.read(themeColorProvider.notifier).state =
              parseHexColor(r.data['theme_color'] as String?);
        }).catchError((_) {});
      }

      return null;
    },
    routes: [
      GoRoute(
        // GoException "no routes for location: /" (18/09): algo navega pra
        // raiz (não existe tela home). Redirect deixa o router decidir via
        // redirect() acima (login → onboarding/agenda conforme estado).
        path: '/',
        redirect: (_, __) => null,
      ),
      GoRoute(
        path: '/terms',
        builder: (_, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return TermsPage(isPrivacy: extra?['isPrivacy'] == true);
        },
      ),
      GoRoute(
        path: splashRoute,
        builder: (_, __) => const SplashPage(),
      ),
      GoRoute(
        path: '/login',
        builder: (_, __) => const LoginPage(),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (_, __) => const OnboardingPage(),
      ),
      // conta nova: aviso dos 7 dias de teste
      GoRoute(
        path: '/trial',
        builder: (_, __) => const TrialPage(),
      ),
      // degustação vencida sem assinatura
      GoRoute(
        path: '/paywall',
        builder: (_, __) => const PaywallPage(),
      ),
      GoRoute(
        path: '/promo/:code',
        builder: (_, state) => PromoPage(code: state.pathParameters['code']!),
      ),
      GoRoute(
        path: '/subscription',
        builder: (_, __) => const SubscriptionPage(),
      ),
      GoRoute(
        path: '/agenda',
        builder: (_, __) => const AgendaPage(),
        routes: [
          GoRoute(
            path: 'booking',
            builder: (_, state) => booking.BookingWizardPage(
              // B3: agenda empurra {'reschedule': Appointment} via extra
              reschedule: (state.extra as Map<String, dynamic>?)?['reschedule']
                  as booking.Appointment?,
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/clients',
        builder: (_, __) => const ClientsPage(),
        routes: [
          // ranking (antes de ':id/edit')
          GoRoute(
            path: 'ranking',
            builder: (_, __) => const ClientsRankingPage(),
          ),
          GoRoute(
            path: 'new',
            builder: (_, __) => const ClientFormPage(),
          ),
          GoRoute(
            path: ':id/edit',
            builder: (_, state) =>
                ClientFormPage(clientId: state.pathParameters['id']),
          ),
        ],
      ),
      GoRoute(
        path: '/working-hours',
        builder: (_, __) => const WorkingHoursPage(),
      ),
      GoRoute(
        path: '/time-offs',
        builder: (_, __) => const TimeOffsPage(),
      ),
      GoRoute(
        path: '/waitlist',
        builder: (_, state) => WaitlistPage(
            initialDay:
                DateTime.tryParse(state.uri.queryParameters['date'] ?? '')),
      ),
      GoRoute(
        path: '/edit-business',
        builder: (_, __) => const EditBusinessPage(),
      ),
      GoRoute(
        path: '/services',
        builder: (_, __) => const ServicesPage(),
        routes: [
          GoRoute(
            path: 'new',
            builder: (_, __) => const ServiceFormPage(),
          ),
          // kit (combo) de serviços
          GoRoute(
            path: 'new-kit',
            builder: (_, __) => const ServiceFormPage(kit: true),
          ),
          GoRoute(
            path: ':id/edit',
            builder: (_, state) =>
                ServiceFormPage(serviceId: state.pathParameters['id']),
          ),
        ],
      ),
      // módulo de finanças (api .planning/financas)
      GoRoute(
        path: '/finance',
        builder: (_, __) => const FinanceHomePage(),
        routes: [
          GoRoute(
            path: 'receivables',
            builder: (_, __) => const ReceivablesPage(),
          ),
          GoRoute(
            path: 'cash',
            builder: (_, __) => const CashPage(),
          ),
          GoRoute(
            path: 'expenses',
            builder: (_, __) => const ExpensesPage(),
          ),
          GoRoute(
            path: 'reports',
            builder: (_, __) => const ReportsPage(),
          ),
          GoRoute(
            path: 'cashflow',
            builder: (_, __) => const CashflowPage(),
          ),
          GoRoute(
            path: 'online',
            builder: (_, __) => const OnlineAccountPage(),
          ),
        ],
      ),
      // central de notificações (sino da agenda)
      GoRoute(
        path: '/notifications',
        builder: (_, __) => const NotificationsPage(),
      ),
      GoRoute(
        path: '/settings',
        builder: (_, __) => const SettingsPage(),
      ),
      // vínculos estabelecimento ↔ profissional (módulo agregador)
      GoRoute(
        path: '/links',
        builder: (_, __) => const LinksPage(),
      ),
      GoRoute(
        path: '/theme',
        builder: (_, __) => const ThemePage(),
      ),
    ],
  );

  // Degustação venceu com o app aberto: a API recusou (402) ou o app voltou
  // do segundo plano depois do prazo.
  void toPaywall() {
    if (authState.isAuthenticated) router.go('/paywall');
  }

  Future<void> checkExpired() async {
    final end = TrialInfo.endsAt.value;
    if (end == null || end.isAfter(DateTime.now())) return;
    if (await resolveEntryRoute(ApiClient()) == '/paywall') toPaywall();
  }

  PaywallFlag.mustSubscribe.addListener(toPaywall);
  final lifecycle = AppLifecycleListener(onResume: checkExpired);
  ref.onDispose(() {
    PaywallFlag.mustSubscribe.removeListener(toPaywall);
    lifecycle.dispose();
  });

  return router;
});

void main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  PendingPromo.captureInitial(binding.platformDispatcher.defaultRouteName);
  await initializeDateFormatting('pt_BR', null);

  // Initialize Firebase (manual options p/ build de debug sem google-services.json;
  // em release, substituir pelas credenciais reais do projeto)
  //
  // CRÍTICO (18/09): no Android com google-services.json o plugin faz AUTO-INIT
  // do app [DEFAULT] no arranque do processo — chamar initializeApp(options:)
  // de novo lança [core/duplicate-app] e o app morre na splash. Fix: tentar
  // pegar o app default; só inicializa com options se ele ainda não existe
  // (iOS/build sem google-services).
  try {
    await Firebase.initializeApp();
  } on FirebaseException catch (e) {
    if (e.code == 'duplicate-app' || e.code == 'no-options') {
      // auto-init já criou [DEFAULT] com as options do google-services — ok
      debugPrint('[firebase] app default já inicializado pelo plugin nativo');
    } else if (const bool.fromEnvironment('dart.product')) {
      rethrow;
    } else {
      // fallback: inicializa manual (debug sem google-services.json)
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: String.fromEnvironment('FIREBASE_API_KEY',
              defaultValue: 'AIzaSyBG9haJTEiv4r9slt2R92_0TZPMtJAlrRg'),
          appId: String.fromEnvironment('FIREBASE_APP_ID',
              defaultValue: '1:581069825659:android:5b35631cb1d25900a0e4de'),
          messagingSenderId: String.fromEnvironment('FIREBASE_SENDER_ID',
              defaultValue: '581069825659'),
          projectId: String.fromEnvironment('FIREBASE_PROJECT_ID',
              defaultValue: 'minha-agenda-6665a'),
        ),
      );
    }
  }

  // E-mails do Firebase (troca de senha, verificação) e a página do link em
  // português. Best-effort: falha aqui não impede o app de abrir.
  try {
    await FirebaseAuth.instance.setLanguageCode('pt-BR');
  } catch (e) {
    debugPrint('[firebase] idioma não definido: $e');
  }

  // Push (FCM): handler de background + registro do token na API.
  // Best-effort — falha não impede o app de abrir.
  FirebaseMessaging.onBackgroundMessage(
      PushInitService.firebaseMessagingBackgroundHandler);
  PushInitService().init(
    onForegroundMessage: (title, body) {
      debugPrint('[push:fg] $title — $body');
      showForegroundPush(rootMessengerKey, title, body);
    },
    // novo agendamento pelo link → agenda aberta recarrega
    onData: PushEvents.instance.handle,
    onOpened: PushEvents.instance.handleOpened,
  );

  // Offline-first: inicializa o cache local (best-effort — falha de storage
  // não impede o app de abrir, só perde o modo offline).
  try {
    await LocalCache.init();
  } catch (e) {
    debugPrint('[cache] init falhou (app segue online-only): $e');
  }

  runApp(const ProviderScope(child: MinhaAgendaApp()));
}

class MinhaAgendaApp extends ConsumerWidget {
  const MinhaAgendaApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);

    // Entrou na conta (login ou sessão salva): vincula o aparelho, senão o
    // primeiro login fica sem notificação até reabrir o app.
    ref.listen<bool>(authControllerProvider.select((a) => a.isAuthenticated),
        (was, isNow) {
      if (isNow && was != true) PushInitService().registerCurrentToken();
    });

    return MaterialApp.router(
      title: 'AGENVA',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: rootMessengerKey,
      // Conteúdo nunca fica atrás da barra de gestos (home/voltar) nem da
      // status bar — vale pra todas as telas que não usam SafeArea própria.
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
            padding: mq.padding.copyWith(bottom: mq.padding.bottom + 8),
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
      theme: buildAppTheme(applyThemeColor(
          ref.watch(segmentPresetProvider), ref.watch(themeColorProvider))),
      darkTheme: buildAppTheme(applyThemeColor(
              ref.watch(segmentPresetProvider), ref.watch(themeColorProvider)))
          .copyWith(brightness: Brightness.dark),
      themeMode: ThemeMode.system,
      routerConfig: router,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('pt', 'BR')],
    );
  }
}
