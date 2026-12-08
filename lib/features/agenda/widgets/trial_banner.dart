import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/api/api_client.dart';

/// Banner de assinatura no topo da agenda (SPEC-retencao RF-R8).
///
/// Visível quando a degustação está acabando (`pilot` com ≤3 dias, inclusive
/// vencida) ou o plano está sem acesso (`incomplete`/`past_due`). Botão
/// "Assinar no site" abre a URL do site em navegador externo (o APK é
/// distribuição direta, fora de lojas — CTA permitido, ADR-R8).
class SubscriptionBanner extends StatefulWidget {
  const SubscriptionBanner({super.key, this.api, this.now});

  /// DI pra testes; null = client global.
  final ApiClient? api;

  /// Relógio trocável nos testes.
  final DateTime Function()? now;

  @override
  State<SubscriptionBanner> createState() => _SubscriptionBannerState();
}

class _SubscriptionBannerState extends State<SubscriptionBanner> {
  static const _dismissedKey = 'retention_banner_dismissed_at';
  static const _storage = FlutterSecureStorage();
  static const fallbackUrl = 'https://agenva.app.br/assinatura';

  String? _status;
  DateTime? _trialEnd;
  String _url = fallbackUrl;
  bool _dismissed = false;

  ApiClient get _api => widget.api ?? ApiClient();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await _checkDismissed();
    if (!mounted) return;
    try {
      final me = await _api.dio.get('/me');
      _applyMe(me.data is Map ? Map<String, dynamic>.from(me.data) : null);
      try {
        final sub = await _api.dio.get('/billing/subscription');
        final url = sub.data is Map ? sub.data['subscription_url'] : null;
        if (url is String && url.isNotEmpty) _url = url;
      } catch (_) {
        // sem URL nova: segue o fallback
      }
    } catch (_) {
      // sem rede: banner não aparece (sem dados frescos não dá pra decidir)
      if (mounted) _applyMe(null);
    }
    if (mounted) setState(() {});
  }

  void _applyMe(Map<String, dynamic>? me) {
    _status = me?['subscription_status'] as String?;
    final raw = me?['trial_ends_at'];
    _trialEnd = raw is String ? DateTime.tryParse(raw) : null;
  }

  /// "Lembrar depois" vale 24h (SPEC RF-R8).
  /// ponytail: FlutterSecureStorage (padrão TrialInfo) em vez de Hive —
  /// mesmo comportamento/chave; trocar por box se precisar de mais prefs.
  Future<void> _checkDismissed() async {
    try {
      final raw = await _storage.read(key: _dismissedKey);
      final at = raw == null ? null : DateTime.tryParse(raw);
      if (at != null &&
          (widget.now ?? DateTime.now)().difference(at) <
              const Duration(hours: 24)) {
        _dismissed = true;
      }
    } catch (_) {
      // sem armazenamento: o banner reaparece (não prende a pessoa no aviso)
    }
  }

  Future<void> _dismiss() async {
    setState(() => _dismissed = true);
    try {
      await _storage.write(
          key: _dismissedKey,
          value: (widget.now ?? DateTime.now)().toIso8601String());
    } catch (_) {
      // volta na próxima abertura
    }
  }

  bool get _visible {
    if (_dismissed || _status == null) return false;
    if (_status == 'incomplete' || _status == 'past_due') return true;
    if (_status == 'pilot') {
      final end = _trialEnd;
      if (end == null) return false; // piloto antigo: não vence
      return _daysLeft(end) <= 3; // ≤3 dias OU vencida (negativo)
    }
    return false;
  }

  int _daysLeft(DateTime end) {
    final left = end.difference((widget.now ?? DateTime.now)());
    return (left.inMinutes / Duration.minutesPerDay).ceil();
  }

  String get _title {
    if (_status == 'pilot') {
      final days = _daysLeft(_trialEnd!);
      return days < 0
          ? 'Seu teste terminou'
          : 'Seu teste termina em ${days.clamp(1, 3)} dia(s)';
    }
    return _status == 'past_due' ? 'Plano vencido' : 'Sem plano ativo';
  }

  Future<void> _subscribe() async {
    try {
      await launchUrl(Uri.parse(_url), mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Não foi possível abrir o navegador.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    // Mesma pegada do banner laranja de update da agenda.
    return Material(
      color: Colors.deepOrange,
      child: SafeArea(
        top: false,
        child: ListTile(
          dense: true,
          leading: const Icon(Icons.workspace_premium, color: Colors.white),
          title: Text(_title,
              style: const TextStyle(color: Colors.white, fontSize: 14)),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                key: const Key('retention-subscribe'),
                onPressed: _subscribe,
                child: const Text('Assinar no site',
                    style: TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold)),
              ),
              TextButton(
                key: const Key('retention-dismiss'),
                onPressed: _dismiss,
                child: const Text('Lembrar depois',
                    style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
