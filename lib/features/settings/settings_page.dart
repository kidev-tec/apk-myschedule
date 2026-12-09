import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'push_init_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:dio/dio.dart';
import 'package:share_plus/share_plus.dart';
import 'account_kind_card.dart';
import 'logo_service.dart';
import '../../core/api/plan_notice.dart';
import '../../core/auth/trial_info.dart';
import '../../core/api/api_client.dart';
import '../../core/api/api_config.dart';
import '../../core/segment/segment_preset.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/storage/onboarding_store.dart';
import '../../theme/app_theme.dart';
import 'gcal_service.dart';
import '../agenda/booking_logic.dart' show bufferOptionsMin, bufferLabel;
import 'legal_links.dart';

class SettingsPage extends ConsumerStatefulWidget {
  final ApiClient? api; // DI pra testes (mesma padrão do client_form)
  final PushInitService? push; // DI pra testes
  /// RF-S3: destino do JSON exportado. Padrão = arquivo temporário +
  /// share sheet nativo. Injetável em teste (IO real não roda no FakeAsync).
  final Future<void> Function(String body)? exportSink;
  const SettingsPage({super.key, this.api, this.push, this.exportSink});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  Map<String, dynamic>? _me;
  bool _meError = false; // B2: /me falhou → tela de retry, não card fantasma
  String? _slug;
  bool? _gcalConnected; // null = verificando
  bool _gcalBusy = false;
  bool _logoBusy = false;
  bool _exportBusy = false; // RF-S3: bloqueia double-tap na exportação
  final _gcal = GCalService();
  final _logoService = LogoService();

  /// Avatar com a logo atual (se houver) ou ícone padrão.
  Widget _logoLeading() {
    final logoUrl = _me?['logo_url'] as String?;
    if (logoUrl != null && logoUrl.isNotEmpty) {
      return CircleAvatar(
        backgroundColor: AppColors.primaryOf(context),
        backgroundImage: NetworkImage(LogoService.absoluteUrl(logoUrl)),
      );
    }
    return Icon(Icons.storefront, color: AppColors.primaryOf(context));
  }

  /// Abre o seletor, valida e envia a logo. Mensagens sempre humanas.
  Future<void> _pickAndUploadLogo() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 1024,
      maxHeight: 1024,
      imageQuality: 85,
    );
    if (picked == null) return;
    final mime = picked.mimeType ??
        (picked.name.toLowerCase().endsWith('.png')
            ? 'image/png'
            : 'image/jpeg');
    setState(() => _logoBusy = true);
    try {
      final result = await _logoService.upload(File(picked.path), mime);
      if (!mounted) return;
      if (result.logoUrl != null) {
        await _loadMe();
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Logo atualizada!')));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                result.errorMessage ?? 'Não foi possível. Tente novamente')));
      }
    } finally {
      if (mounted) setState(() => _logoBusy = false);
    }
  }

  /// Link público do negócio. Em dev usa o host da API; o path /p/<slug> é
  /// servido pela própria API (RF-07).
  String? get _publicUrl {
    if (_slug == null) return null;
    final base = ApiConfig.baseUrl.replaceAll(RegExp(r'/v1/?$'), '');
    return '$base/p/$_slug';
  }

  @override
  void initState() {
    super.initState();
    _loadMe();
    _loadGCalStatus();
  }

  Future<void> _loadGCalStatus() async {
    final connected = await _gcal.isConnected();
    if (!mounted) return;
    setState(() => _gcalConnected = connected);
  }

  /// Conecta (abre consent Google) ou desconecta, com diálogo de confirmação
  /// no disconnect — leigo não pode cortar a integração sem entender o efeito.
  Future<void> _toggleGCal() async {
    if (_gcalConnected == true) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Desconectar o Google Calendar?'),
          content: const Text(
              'Os agendamentos novos não vão mais aparecer na sua agenda Google. '
              'Os que já entraram, continuam lá.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Manter conectado')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Desconectar')),
          ],
        ),
      );
      if (confirm != true) return;
    }
    setState(() => _gcalBusy = true);
    try {
      if (_gcalConnected == true) {
        await _gcal.disconnect();
        if (!mounted) return;
        setState(() => _gcalConnected = false);
      } else {
        final ok = await _gcal.startConnect();
        if (!mounted) return;
        if (!ok) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content:
                  Text('Não foi possível abrir o navegador. Tente novamente')));
        }
        // Ao voltar do browser, o usuário reabre Configurações e o status
        // recarrega (initState). Refresh leve ao retomar:
        _loadGCalStatus();
      }
    } catch (e) {
      debugPrint('[settings] gcal toggle: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Erro na conexão. Tente novamente')));
      }
    } finally {
      if (mounted) setState(() => _gcalBusy = false);
    }
  }

  Future<void> _loadMe() async {
    try {
      final api = widget.api ?? ApiClient();
      final resp = await api.dio.get('/me');
      if (!mounted) return;
      setState(() {
        _me = Map<String, dynamic>.from(resp.data);
        _slug = resp.data['slug'] as String?;
        _meError = false;
      });
    } catch (e) {
      debugPrint('[settings] erro: $e');
      if (mounted) setState(() => _meError = true);
    }
  }

  /// B8: share NATIVO (Android sheet / iOS share sheet) — o link chega no
  /// WhatsApp, Telegram, Instagram etc. sem copiar/colar (decisão Rafael).
  Future<void> _sharePublicLink() async {
    if (_publicUrl == null) return;
    // cópia de segurança junto (usuário leigo às vezes quer colar depois)
    await Clipboard.setData(ClipboardData(text: _publicUrl!));
    await SharePlus.instance.share(
      ShareParams(
          text: 'Agende comigo: $_publicUrl', subject: 'Agendamento online'),
    );
  }

  int get _bufferMin => _me?['buffer_min'] as int? ?? 0;

  /// RF-S3 (SPEC-seguranca-lgpd): exportação dos dados do titular.
  /// GET /v1/me/export → JSON indentado em arquivo temporário → share
  /// sheet nativo (o usuário escolhe salvar/enviar). GET = leitura,
  /// isento de paywall; API limita 1/hora por business.
  Future<void> _exportData() async {
    setState(() => _exportBusy = true);
    try {
      final api = widget.api ?? ApiClient();
      final resp = await api.dio.get('/me/export');
      final body = const JsonEncoder.withIndent('  ').convert(resp.data);
      await (widget.exportSink ?? _exportToFileAndShare)(body);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Seus dados foram exportados')),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      final msg = e.response?.data is Map
          ? (e.response!.data['error'] as String? ??
              'Não foi possível exportar agora. Tente de novo.')
          : 'Não foi possível exportar agora. Tente de novo.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppColors.error),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Não foi possível exportar agora. Tente de novo.'),
            backgroundColor: AppColors.error),
      );
    } finally {
      if (mounted) setState(() => _exportBusy = false);
    }
  }

  /// Produção: JSON em arquivo temporário + share sheet nativo (o usuário
  /// escolhe salvar ou enviar). Injetável como exportSink em testes.
  Future<void> _exportToFileAndShare(String body) async {
    final dir = await getTemporaryDirectory();
    final ts = DateTime.now().toIso8601String().replaceAll(':', '-');
    final file = File('${dir.path}/agenva-meus-dados-$ts.json');
    await file.writeAsString(body);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path)],
        text: 'Seus dados AGENVA (LGPD art. 18, II)',
      ),
    );
  }

  /// Intervalo padrão entre atendimentos (folga depois de cada um). Dá pra
  /// trocar por agendamento no wizard; aqui é o valor que já vem marcado.
  Future<void> _pickBuffer() async {
    final chosen = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Intervalo entre atendimentos'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
                'Tempo livre depois de cada atendimento, antes do próximo '
                'cliente (limpeza, preparo). Vale também para o link público.'),
          ),
          for (final m in bufferOptionsMin)
            SimpleDialogOption(
              key: Key('buffer-option-$m'),
              onPressed: () => Navigator.pop(ctx, m),
              child: Row(
                children: [
                  Icon(
                      m == _bufferMin
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: AppColors.primaryOf(ctx)),
                  const SizedBox(width: 12),
                  Text(bufferLabel(m)),
                ],
              ),
            ),
        ],
      ),
    );
    if (chosen == null || chosen == _bufferMin || !mounted) return;
    try {
      final api = widget.api ?? ApiClient();
      await api.dio.patch('/me', data: {'buffer_min': chosen});
      if (!mounted) return;
      setState(() => _me = {...?_me, 'buffer_min': chosen});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Intervalo entre atendimentos: ${bufferLabel(chosen)}'),
          backgroundColor: Colors.green));
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final msg =
          data is Map<String, dynamic> ? data['error'] as String? : null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              msg ?? 'Não foi possível salvar o intervalo. Tente novamente.'),
          backgroundColor: AppColors.error));
    }
  }

  String? get _subscriptionStatus => _me?['subscription_status'] as String?;

  /// Fim da degustação; null = não está em teste.
  DateTime? get _trialEnd => TrialInfo.endOf(_me);

  /// Piloto antigo nunca paga (RF-F5): não há plano para mostrar.
  bool get _hasPlan => _subscriptionStatus != 'pilot' || _trialEnd != null;

  Future<void> _openSubscription() async {
    await context.push('/subscription');
    if (mounted) _loadMe();
  }

  bool get _retentionOptIn => _me?['retention_opt_in'] == true;
  bool _retentionBusy = false;

  /// E-mails de novidades (SPEC-retencao RF-R8): PATCH /me parcial;
  /// erro → mensagem humana; sucesso → /me recarregado.
  Future<void> _toggleRetentionEmails(bool value) async {
    if (_retentionBusy) return;
    setState(() {
      _retentionBusy = true;
      _me = {...?_me, 'retention_opt_in': value};
    });
    try {
      final api = widget.api ?? ApiClient();
      await api.dio.patch('/me', data: {'retention_opt_in': value});
      await _loadMe();
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final msg =
          data is Map<String, dynamic> ? data['error'] as String? : null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(msg ?? 'Não foi possível salvar. Tente novamente.'),
          backgroundColor: AppColors.error));
      await _loadMe();
    } finally {
      if (mounted) setState(() => _retentionBusy = false);
    }
  }

  String get _subscriptionLabel {
    switch (_subscriptionStatus) {
      case 'active':
        return 'Plano ativo';
      case 'pilot':
        final end = _trialEnd;
        return end == null
            ? 'Acesso liberado — grupo piloto' // CP-6
            : TrialInfo.remaining(end);
      case 'canceled':
        return 'Plano cancelado';
      case 'past_due':
        return 'Plano vencido';
      default: // incomplete ou desconhecido (fail-closed); sem convite a comprar
        return PlanNotice.noPlan;
    }
  }

  Color get _subscriptionColor {
    switch (_subscriptionStatus) {
      case 'active':
      case 'pilot':
        return Colors.green;
      default:
        return AppColors.error;
    }
  }

  Future<void> _signOut() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Sair da conta?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Sair')),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    // Pega antes do await: a saída termina mesmo se a tela fechar durante a
    // desvinculação (ref e context não valem depois do dispose).
    final auth = ref.read(authControllerProvider.notifier);
    final router = GoRouter.of(context);
    // antes de sair: a API só desvincula com a sessão ativa
    await (widget.push ?? PushInitService()).unregisterCurrentToken();
    await auth.signOut();
    router.go('/login');
  }

  /// Exclusão de conta com confirmação dupla: 1º diálogo explica e pede
  /// "EXCLUIR" digitado; a chamada apaga dados (Postgres) + auth (Firebase).
  Future<void> _deleteAccount() async {
    final controller = TextEditingController();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Excluir sua conta?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Isso apaga PERMANENTEMENTE seu perfil, seus serviços, '
              'seus clientes e todo o seu histórico de agendamentos. '
              'Não tem como desfazer.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Digite EXCLUIR para confirmar',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () {
              if (controller.text.trim().toUpperCase() == 'EXCLUIR') {
                Navigator.pop(dialogContext, true);
              }
            },
            child: const Text('Excluir conta'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    final auth = ref.read(authControllerProvider.notifier);
    await auth.deleteAccount();
    if (!mounted) return;
    final error = ref.read(authControllerProvider).error;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error), backgroundColor: AppColors.error),
      );
      return;
    }
    // sucesso: onboarding precisa rodar de novo numa conta futura
    await OnboardingStore.reset();
    if (mounted) context.go('/login');
  }

  /// Inicial do avatar — tolerante a nome/email vazios ou whitespace.
  /// ('' ?? fallback NÃO cai no fallback pois '' não é null; ''[0] estoura
  /// RangeError: Valid value range is empty: 0 — o crash que víamos.)
  String _initial(dynamic user) {
    final raw = (user?.displayName ?? '').trim().isNotEmpty
        ? user!.displayName!.trim()
        : (user?.email ?? '').trim();
    return raw.isNotEmpty ? raw[0].toUpperCase() : 'U';
  }

  /// B2: skeleton com a mesma pegada dos cards reais (Card+ListTile com
  /// placeholders cinzas) — a troca skeleton→conteúdo não desloca o layout,
  /// acabando com a tela "pulando" em duas ondas.
  Widget _skeletonTile() => Card(
        child: ListTile(
          key: const Key('settings-skeleton'),
          leading: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: Theme.of(context).disabledColor.withValues(alpha: 0.3),
              shape: BoxShape.circle,
            ),
          ),
          title: Container(
            height: 14,
            decoration: BoxDecoration(
              color: Theme.of(context).disabledColor.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          subtitle: Container(
            height: 10,
            margin: const EdgeInsets.only(top: 6),
            decoration: BoxDecoration(
              color: Theme.of(context).disabledColor.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    final loading = _me == null && !_meError;

    return Scaffold(
      appBar: AppBar(title: const Text('Configurações')),
      body: ListView(
        // padding explícito em ListView SOBRESCREVE o MediaQuery.padding —
        // por isso os últimos itens ficavam atrás da barra de gestos mesmo
        // com o builder global. Somo o bottom real aqui.
        padding: EdgeInsets.fromLTRB(
            16, 16, 16, 16 + MediaQuery.of(context).padding.bottom),
        children: [
          // B2: /me falhou → um card de retry humano, nada de cards fantasmas.
          if (_meError)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.cloud_off),
                        SizedBox(width: 12),
                        Expanded(
                          child: Text(
                              'Não foi possível carregar suas configurações'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _loadMe,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Tentar de novo'),
                    ),
                  ],
                ),
              ),
            ),
          // B2: carregando → skeleton espelhando os cards reais (sem cascata)
          if (loading) ...[
            _skeletonTile(),
            _skeletonTile(),
            _skeletonTile(),
            _skeletonTile(),
            _skeletonTile(),
          ],
          // Assinatura (RF-14): só a situação. O app das lojas não vende o
          // plano nem leva para pagar fora (Apple/Google); isso é no site.
          if (_me != null)
            Card(
              child: ListTile(
                leading:
                    Icon(Icons.workspace_premium, color: _subscriptionColor),
                title: Text(_subscriptionLabel),
                subtitle: Text(_me?['name'] as String? ?? ''),
                onTap: _hasPlan ? _openSubscription : null,
                trailing: _hasPlan ? const Icon(Icons.chevron_right) : null,
              ),
            ),
          // E-mails de novidades (SPEC-retencao): opt-in LGPD do owner.
          if (_me != null)
            Card(
              child: SwitchListTile(
                key: const Key('retention-emails-switch'),
                secondary: Icon(Icons.mail_outline,
                    color: AppColors.primaryOf(context)),
                title: const Text('E-mails de novidades'),
                subtitle:
                    const Text('Novidades e lembretes da AGENVA no seu e-mail'),
                value: _retentionOptIn,
                onChanged: _retentionBusy ? null : _toggleRetentionEmails,
              ),
            ),
          const SizedBox(height: 8),

          // Segmento do negócio — definido no onboarding, VINCULADO à conta
          // (produto: não troca depois de configurado; serviços/tema se apoiam nele)
          if (_me != null)
            Card(
              child: ListTile(
                leading: Icon(
                    SegmentPreset.byId(
                            _me?['business_type'] as String? ?? 'beauty')
                        .icon,
                    color: AppColors.primaryOf(context)),
                title: const Text('Segmento'),
                subtitle: Text(SegmentPreset.byId(
                        _me?['business_type'] as String? ?? 'beauty')
                    .label),
              ),
            ),
          const SizedBox(height: 8),

          // Tema e identidade visual: cor do app (paleta) — por cima do segmento
          if (_me != null)
            Card(
              child: ListTile(
                leading: Icon(Icons.palette_outlined,
                    color: AppColors.primaryOf(context)),
                title: const Text('Tema e identidade visual'),
                subtitle: const Text('Escolher a cor do app'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/theme'),
              ),
            ),
          const SizedBox(height: 8),

          // Logo do estabelecimento (upload próprio, servido pela API)
          if (_me != null)
            Card(
              child: ListTile(
                leading: _logoLeading(),
                title: const Text('Logo do estabelecimento'),
                subtitle: const Text('Aparece no seu link de agendamento'),
                trailing: _logoBusy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.chevron_right),
                onTap: _logoBusy ? null : _pickAndUploadLogo,
              ),
            ),
          const SizedBox(height: 8),

          if (_me != null)
            Card(
              child: ListTile(
                leading: Icon(Icons.business_center,
                    color: AppColors.primaryOf(context)),
                title: const Text('Editar meu negócio'),
                subtitle: const Text('Nome, segmento e endereço'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/edit-business'),
              ),
            ),
          const SizedBox(height: 8),

// Meu negócio (RF-02): gerenciar serviços a qualquer momento —
          // não só no onboarding. O onboarding define o segmento; aqui o
          // prestador mantém o catálogo (criar, editar preço/duração, arquivar).
          if (_me != null)
            Card(
              child: ListTile(
                leading: Icon(Icons.miscellaneous_services,
                    color: AppColors.primaryOf(context)),
                title: const Text('Meus serviços'),
                subtitle:
                    const Text('Adicionar, editar preço e duração, arquivar'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/services'),
              ),
            ),
          const SizedBox(height: 8),

          // Módulo de finanças: recebimentos e contas a receber
          if (_me != null)
            Card(
              child: ListTile(
                key: const Key('settings-finance'),
                leading: Icon(Icons.account_balance_wallet_outlined,
                    color: AppColors.primaryOf(context)),
                title: const Text('Finanças'),
                subtitle: const Text('A receber e recebimentos avulsos'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/finance'),
              ),
            ),
          const SizedBox(height: 8),

          // Cadastro de clientes: lista, criar e editar (dados completos,
          // endereço com busca de CEP e informações privadas).
          if (_me != null)
            Card(
              child: ListTile(
                leading: Icon(Icons.people_outline,
                    color: AppColors.primaryOf(context)),
                title: const Text('Meus clientes'),
                subtitle: const Text('Cadastrar, editar dados e informações'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/clients'),
              ),
            ),
          const SizedBox(height: 8),

          if (_me != null)
            Card(
              child: ListTile(
                leading: Icon(Icons.block, color: AppColors.primaryOf(context)),
                title: const Text('Bloqueios de agenda'),
                subtitle: const Text('Almoço, feriado, férias'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/time-offs'),
              ),
            ),
          const SizedBox(height: 8),
          if (_me != null)
            Card(
              child: ListTile(
                leading: Icon(Icons.hourglass_top,
                    color: AppColors.primaryOf(context)),
                title: const Text('Lista de espera'),
                subtitle: const Text('Clientes esperando vaga'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/waitlist'),
              ),
            ),
          const SizedBox(height: 8),
          if (_me != null)
            Card(
              child: ListTile(
                leading:
                    Icon(Icons.schedule, color: AppColors.primaryOf(context)),
                title: const Text('Horário de funcionamento'),
                subtitle: const Text('Dias e horários de atendimento'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/working-hours'),
              ),
            ),
          const SizedBox(height: 8),
          if (_me != null)
            Card(
              child: ListTile(
                key: const Key('settings-buffer'),
                leading:
                    Icon(Icons.more_time, color: AppColors.primaryOf(context)),
                title: const Text('Intervalo entre atendimentos'),
                subtitle: Text(_bufferMin == 0
                    ? 'Sem intervalo — um cliente logo após o outro'
                    : '${bufferLabel(_bufferMin)} livres depois de cada atendimento'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _pickBuffer,
              ),
            ),
          const SizedBox(height: 8),

          // Google Calendar (RF-08): espelha agendamentos confirmados na
          // agenda do profissional — lembretes herdados do Calendar dele.
          if (_me != null)
            Card(
              child: ListTile(
                leading: Icon(Icons.event_available,
                    color: _gcalConnected == true
                        ? Colors.green
                        : AppColors.primaryOf(context)),
                title: const Text('Google Calendar'),
                subtitle: Text(_gcalConnected == null
                    ? 'Verificando…'
                    : _gcalConnected == true
                        ? 'Conectado — agendamentos confirmados vão para a sua agenda'
                        : 'Conecte para ver os agendamentos na sua agenda Google'),
                trailing: _gcalBusy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(_gcalConnected == true
                        ? Icons.link_off
                        : Icons.chevron_right),
                onTap: _gcalBusy ? null : _toggleGCal,
              ),
            ),
          const SizedBox(height: 8),

          // Tipo da conta e códigos (módulo agregador, API 0026)
          if (_me != null)
            AccountKindCard(me: _me!, api: widget.api, onChanged: _loadMe),
          // Link público de agendamento (RF-07)
          if (_me != null && _publicUrl != null)
            Card(
              child: ListTile(
                leading:
                    Icon(Icons.public, color: AppColors.primaryOf(context)),
                title: const Text('Seu link de agendamento'),
                subtitle: Text(
                  _publicUrl!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.share),
                  tooltip: 'Compartilhar link',
                  onPressed: _sharePublicLink,
                ),
              ),
            ),
          const SizedBox(height: 8),

          // Account section
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: CircleAvatar(
                    backgroundColor: AppColors.primaryOf(context),
                    child: Text(_initial(auth.user),
                        style: const TextStyle(color: Colors.white)),
                  ),
                  title: Text(
                    auth.user?.displayName ?? 'Usuário',
                  ),
                  subtitle: Text(auth.user?.email ?? ''),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.logout, color: AppColors.error),
                  title: const Text('Sair da conta',
                      style: TextStyle(color: AppColors.error)),
                  onTap: _signOut,
                ),
                const Divider(height: 1),
                // Exportar dados (LGPD art. 18, II): baixa tudo que temos do
                // titular (GET /v1/me/export) e abre o share sheet nativo.
                ListTile(
                  leading: const Icon(Icons.file_download_outlined),
                  title: const Text('Exportar meus dados',
                      style: TextStyle(fontSize: 13)),
                  subtitle: _exportBusy
                      ? const Text('Preparando arquivo…',
                          style: TextStyle(fontSize: 11))
                      : null,
                  enabled: !_exportBusy,
                  onTap: _exportBusy ? null : _exportData,
                ),
                const Divider(height: 1),
                // Excluir conta (LGPD art. 18, VI): discreta mas acessível.
                // Confirmação dupla com dígito de "EXCLUIR" — retenção honesta.
                ListTile(
                  leading:
                      const Icon(Icons.delete_forever, color: AppColors.error),
                  title: const Text('Excluir minha conta',
                      style: TextStyle(color: AppColors.error, fontSize: 13)),
                  onTap: _deleteAccount,
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // App info
          Text('App', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Card(
            child: Column(
              children: [
                ListTile(
                  leading: Icon(Icons.info_outline),
                  title: Text('Versão'),
                  subtitle: Text('2.2.1'),
                ),
                LegalLinks(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
