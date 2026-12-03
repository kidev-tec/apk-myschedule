import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Degustação da conta logada (GET /me). null = não está em degustação.
class TrialInfo {
  TrialInfo._();

  static final ValueNotifier<DateTime?> endsAt = ValueNotifier(null);

  static void update(Object? me) => endsAt.value = endOf(me);

  /// Fim da degustação no /me: só conta 'pilot' com data (piloto antigo não
  /// tem data e não vence).
  static DateTime? endOf(Object? me) {
    if (me is! Map || me['subscription_status'] != 'pilot') return null;
    final raw = me['trial_ends_at'];
    return raw is String ? DateTime.tryParse(raw) : null;
  }

  static String remaining(DateTime end, {DateTime? now}) {
    final left = end.difference(now ?? DateTime.now());
    final days = (left.inMinutes / Duration.minutesPerDay).ceil();
    return days <= 1
        ? 'Último dia do seu teste'
        : 'Faltam $days dias do seu teste';
  }

  /// Quanto falta para o texto de [remaining] mudar; null = não muda mais.
  static Duration? untilNextChange(DateTime end, {DateTime? now}) {
    final left = end.difference(now ?? DateTime.now());
    final days = (left.inMinutes / Duration.minutesPerDay).ceil();
    if (days <= 1) return null;
    return left -
        Duration(days: days - 1, minutes: 1) +
        const Duration(seconds: 1);
  }

  static const _storage = FlutterSecureStorage();
  static String _key(Object? me) => 'trial_notice_${(me as Map)['id']}';

  /// O aviso dos 7 dias aparece uma vez por conta neste aparelho.
  static Future<bool> noticeSeen(Object? me) async {
    try {
      return await _storage.read(key: _key(me)) == 'true';
    } catch (_) {
      return true; // sem armazenamento: não prende a pessoa no aviso
    }
  }

  static Future<void> markNoticeSeen(Object? me) async {
    try {
      await _storage.write(key: _key(me), value: 'true');
    } catch (_) {
      // o aviso volta na próxima abertura
    }
  }
}
