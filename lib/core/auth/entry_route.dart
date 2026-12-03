import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../api/api_client.dart';
import '../storage/onboarding_store.dart';
import 'trial_info.dart';

/// Rota de entrada de quem acabou de logar (gate da SPEC §4).
///
/// Estende o `resolveOnboardingComplete`: o mesmo `GET /me` decide também
/// o destino do paywall — `incomplete` (ou status desconhecido) cai no
/// `/paywall` ANTES do onboarding (ADR-1). `pilot`/`active`/`canceled`/
/// `past_due` seguem o fluxo normal (pilot nunca vê paywall, RF-F5;
/// canceled/past_due ficam em leitura + banner, RF-F8).
///
/// Conta em degustação vê uma vez o aviso dos 7 dias (`/trial`). Degustação
/// vencida chega da API como `incomplete` e cai no `/paywall`.
///
/// Fallback offline = flag local de onboarding (como hoje): sem consultar
/// o server não há como saber o status — não tranca o usuário offline.
const _knownStatuses = {'active', 'pilot', 'canceled', 'past_due'};

Future<String> resolveEntryRoute(ApiClient api) async {
  bool onboardingDone;
  try {
    final me = await api.dio.get('/me');
    TrialInfo.update(me.data);
    final status = me.data['subscription_status'] as String?;
    final server = me.data['onboarding_complete'] as bool?;
    if (server != null) {
      if (server) await OnboardingStore.markComplete();
      onboardingDone = server;
    } else {
      onboardingDone = await OnboardingStore.isComplete();
    }
    if (status == null || !_knownStatuses.contains(status.toLowerCase())) {
      // fail-closed: só rota o que o server confirmou que pode escrever
      return '/paywall';
    }
    if (TrialInfo.endsAt.value != null &&
        !await TrialInfo.noticeSeen(me.data)) {
      return '/trial';
    }
  } on DioException catch (e) {
    debugPrint('[router] fallback na flag local: ${e.type}');
    onboardingDone = await OnboardingStore.isComplete();
  } catch (e) {
    debugPrint('[router] fallback na flag local: $e');
    onboardingDone = await OnboardingStore.isComplete();
  }
  return onboardingDone ? '/agenda' : '/onboarding';
}
