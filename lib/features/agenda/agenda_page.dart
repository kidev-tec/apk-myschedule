import '../finance/finance_api.dart';
import '../finance/payment_models.dart';
import '../finance/payment_section.dart';
import '../finance/payment_status_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:intl/intl.dart';
import '../../core/api/api_client.dart';
import '../../core/api/api_error.dart';
import '../../core/push/push_events.dart';
import '../../core/storage/local_cache.dart';
import '../../core/storage/connectivity_provider.dart';
import '../../core/storage/sync_queue.dart';
import '../../core/utils/duration_text.dart';
import '../../core/utils/phone_br.dart';
import '../../core/api/paywall_flag.dart';
import '../paywall/trial_page.dart';
import '../../core/update/update_service.dart';
import '../../theme/app_theme.dart';
import '../clients/public_link_badge.dart';
import 'via_aggregator_badge.dart';
import '../notifications/notification_bell.dart';
import 'block_time_page.dart';
import 'booking_wizard.dart' as booking show Appointment;
import 'booking_logic.dart' as booking_logic
    show buildRescheduleMessage, formatWhen, greetingName;

/// B6/DI: provider do ApiClient pra agenda — testes sobrescrevem com mock.
final agendaApiProvider = Provider<ApiClient>((ref) => ApiClient());

class AgendaPage extends ConsumerStatefulWidget {
  const AgendaPage({super.key, this.onCheckUpdate, this.onInstallUpdate});

  /// Checagem de update (injetável; testes passam noop ou uma versão fake).
  final Future<UpdateInfo?> Function()? onCheckUpdate;

  /// Baixa e instala (injetável nos testes).
  final Future<void> Function(UpdateInfo info)? onInstallUpdate;

  @override
  ConsumerState<AgendaPage> createState() => _AgendaPageState();
}

class _AgendaPageState extends ConsumerState<AgendaPage> {
  DateTime _focusedDay = DateTime.now();
  List<Appointment> _appointments = [];
  bool _loading = true;
  // B6: visão corrente — dia (default), semana ou mês (via bottom sheet)
  _AgendaView _view = _AgendaView.dia;
  // Exibição dos agendamentos: lista (padrão) ou grade de 2 colunas.
  _AgendaLayout _layout = _AgendaLayout.lista;
  // Visão semana: dias recolhidos pelo usuário (aberto por padrão).
  final Set<DateTime> _collapsedDays = {};

  final ValueNotifier<bool> _updateBanner = ValueNotifier(false);
  UpdateInfo? _updateInfo;
  bool _downloading = false;
  DateTime? _offlineSync;

  Future<void> _checkUpdate() async {
    final info = await (widget.onCheckUpdate ?? UpdateService.check)();
    if (info == null || !mounted || UpdateService.dismissed) return;
    _updateInfo = info;
    _updateBanner.value = true;
  }

  /// X da faixa: esconde até o app ser aberto de novo.
  void _dismissUpdate() {
    UpdateService.dismissed = true;
    _updateBanner.value = false;
  }

  Future<void> _doUpdate() async {
    final info = _updateInfo;
    if (info == null || _downloading) return;
    setState(() => _downloading = true);
    try {
      await (widget.onInstallUpdate ?? UpdateService.downloadAndInstall)(info);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e is UpdateException
                ? e.message
                : 'Não foi possível atualizar agora. Tente de novo em instantes.'),
            backgroundColor: AppColors.error));
      }
    }
    if (mounted) setState(() => _downloading = false);
  }

  @override
  void initState() {
    super.initState();
    // Cliente agendou pelo link (push) → recarrega a agenda aberta.
    PushEvents.instance.agendaChanged.addListener(_onPushAgendaChanged);
    // Tocou na notificação do sistema (também se foi o toque que abriu o app).
    PushEvents.instance.opened.addListener(_onPushOpened);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onPushOpened());
    _checkUpdate();
    _loadAppointments();
    // Offline fase 2: voltou a rede → replay da fila de escritas.
    _connRemove =
        ref.read(connectivityProvider.notifier).addListener(_onOnline);
  }

  void Function()? _connRemove;
  bool _syncing = false;

  @override
  void dispose() {
    _connRemove?.call();
    PushEvents.instance.agendaChanged.removeListener(_onPushAgendaChanged);
    PushEvents.instance.opened.removeListener(_onPushOpened);
    super.dispose();
  }

  void _onOnline(bool online) {
    if (!online || _syncing) return;
    _syncing = true;
    final queue = ref.read(syncQueueProvider.notifier);
    if (queue.count == 0) {
      _syncing = false;
      return;
    }
    queue.replay(ref.read(agendaApiProvider).dio).then((failures) {
      if (!mounted) return;
      if (failures.isEmpty) {
        if (queue.count == 0) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Agendamentos offline sincronizados!'),
              backgroundColor: Colors.green));
          _loadAppointments();
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                '${failures.length} agendamento(s) não sincronizaram: ${failures.first.error}'),
            backgroundColor: AppColors.error));
        _loadAppointments();
      }
    }).whenComplete(() => _syncing = false);
  }

  void _onPushAgendaChanged() {
    if (mounted) _loadAppointments();
  }

  /// Abre a tela da notificação tocada e a marca como lida (como na central).
  void _onPushOpened() {
    if (!mounted) return;
    final data = PushEvents.instance.takeOpened();
    if (data == null) return;
    final id = data['notification_id'];
    if (id is String) {
      ref.read(agendaApiProvider).dio.post('/notifications/$id/read').then((_) {
        PushEvents.instance.notificationsChanged.value++;
      }, onError: (Object _) {});
    }
    final target = PushTarget.from(data);
    if (target == null) return;
    final router = GoRouter.of(context);
    // pode estar em outra tela: volta para a agenda antes
    router.go('/agenda');
    if (target.waitlistDate != null) {
      router.push('/waitlist?date=${target.waitlistDate}');
    } else if (target.openLinks) {
      router.push('/links');
    } else if (target.openSubscription) {
      router.push('/subscription');
    } else {
      _openTarget(target);
    }
  }

  /// Só a carga mais recente vale: uma resposta atrasada de outra janela não
  /// pode sobrescrever o dia que está na tela.
  int _loadSeq = 0;
  Future<void> _latestLoad = Future.value();

  Future<void> _loadAppointments() => _latestLoad = _fetchAppointments();

  /// Espera a carga mais recente, mesmo que outra comece durante a espera.
  Future<void> _settleLoads() async {
    Future<void> seen;
    do {
      seen = _latestLoad;
      await seen;
    } while (!identical(seen, _latestLoad));
  }

  Future<void> _fetchAppointments() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    try {
      final api = ref.read(agendaApiProvider);
      // B6: janela conforme a visão — dia = 1 dia; semana = dom..sáb da semana
      // do dia focado; mês = dia 1 até o dia 1 do mês seguinte.
      final windowStart = _windowStart();
      final end = switch (_view) {
        _AgendaView.mes => DateTime(windowStart.year, windowStart.month + 1, 1),
        _AgendaView.semana => windowStart.add(const Duration(days: 7)),
        _AgendaView.dia => windowStart.add(const Duration(days: 1)),
      };
      final resp = await api.dio.get('/appointments', queryParameters: {
        'from': windowStart.toUtc().toIso8601String(),
        'to': end.toUtc().toIso8601String(),
      });
      if (seq != _loadSeq) return;
      final list = resp.data is List
          ? resp.data as List
          : (resp.data as Map<String, dynamic>)['appointments'] as List? ?? [];
      _appointments = list
          .map((j) => Appointment.fromJson(j as Map<String, dynamic>))
          .toList();
      // Offline-first: cacheia a janela carregada (chave = visão+dia focado).
      try {
        await LocalCache.putBoxByDay(list, _cacheKeyForWindow());
      } catch (_) {
        // cache é best-effort
      }
    } catch (e) {
      if (seq != _loadSeq) return;
      debugPrint('[agenda] falha ao carregar (tentando cache offline): $e');
      // Offline-first: sem rede, serve a última janela cacheada desse dia.
      try {
        final cached = LocalCache.getListByDay(_cacheKeyForWindow());
        _appointments = cached
            .map((j) => Appointment.fromJson(j as Map<String, dynamic>))
            .toList();
        _offlineSync = LocalCache.lastSync(_cacheKeyForWindow());
      } catch (_) {
        _offlineSync = null;
      }
    }
    if (mounted && seq == _loadSeq) setState(() => _loading = false);
  }

  /// Início da janela visível: dia focado, domingo da semana ou dia 1 do mês.
  DateTime _windowStart() {
    final start = switch (_view) {
      _AgendaView.semana =>
        _focusedDay.subtract(Duration(days: _focusedDay.weekday % 7)),
      _AgendaView.mes => DateTime(_focusedDay.year, _focusedDay.month, 1),
      _AgendaView.dia => _focusedDay,
    };
    return DateTime(start.year, start.month, start.day);
  }

  /// Chave de cache da janela visível (dia/semana/mês do dia focado).
  String _cacheKeyForWindow() {
    final start = _windowStart();
    return 'appointments_${_view.name}_${start.year}-${start.month}-${start.day}';
  }

  /// Setas do rodapé: andam um mês, uma semana ou um dia, conforme a visão.
  void _shiftWindow(int delta) => setState(() {
        _focusedDay = switch (_view) {
          _AgendaView.mes =>
            DateTime(_focusedDay.year, _focusedDay.month + delta, 1),
          _AgendaView.semana => DateTime(
              _focusedDay.year, _focusedDay.month, _focusedDay.day + 7 * delta),
          _AgendaView.dia => _focusedDay.add(Duration(days: delta)),
        };
        // Semana nova começa com todos os dias abertos.
        _collapsedDays.clear();
        _loadAppointments();
      });

  void _today() => setState(() {
        _focusedDay = DateTime.now();
        _loadAppointments();
      });

  bool get _isToday {
    final now = DateTime.now();
    final sameMonth =
        _focusedDay.year == now.year && _focusedDay.month == now.month;
    // No mês, "hoje" = estar no mês corrente.
    return _view == _AgendaView.mes
        ? sameMonth
        : sameMonth && _focusedDay.day == now.day;
  }

  /// B6: alterna dia/semana/mês preservando a data em foco.
  void _switchView(_AgendaView v) {
    setState(() => _view = v);
    _loadAppointments();
  }

  /// Mês: tocar num dia abre a visão dia daquela data.
  /// Abre as notificações; tocar numa de agendamento volta com ele.
  Future<void> _openNotifications() async {
    final target = await context.push<PushTarget>('/notifications');
    if (target != null && mounted) await _openTarget(target);
  }

  /// Vai para o dia do agendamento e abre os detalhes dele.
  Future<void> _openTarget(PushTarget target) async {
    _openDay(target.day!);
    // chegou outro push no meio? A lista só vale depois da carga mais recente.
    await _settleLoads();
    final id = target.appointmentId;
    if (id == null || !mounted) return;
    final found = _appointments.where((a) => a.id == id);
    if (found.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Esse agendamento não está mais na agenda.')));
      return;
    }
    await _showDetails(found.first);
  }

  Future<void> _openDay(DateTime day) {
    setState(() {
      _view = _AgendaView.dia;
      _focusedDay = day;
    });
    return _loadAppointments();
  }

  @override
  Widget build(BuildContext context) {
    final dateFmt = DateFormat('EEEE, d \'de\' MMMM', 'pt_BR');
    final timeFmt = DateFormat('HH:mm', 'pt_BR');

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text('AGENVA', style: Theme.of(context).textTheme.titleLarge),
            Text(
              dateFmt.format(_focusedDay).capitalize(),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(fontWeight: FontWeight.w400),
            ),
          ],
        ),
        actions: [
          // "Hoje" só aparece quando estás deslocado do dia corrente —
          // em hoje seria um 3º caminho redundante (1 ação dominante por tela).
          if (!_isToday)
            IconButton(
              icon: const Icon(Icons.today),
              tooltip: 'Hoje',
              onPressed: _today,
            ),
          // B6: botão de mês no AppBar removido — redundante com o seletor
          // Dia/Semana/Mês (feedback Rafael 18/09). O "Mês" do seletor abre
          // o mesmo bottom sheet.
          // central de notificações (bolinha = não lidas)
          NotificationBell(
            api: ref.read(agendaApiProvider),
            onOpen: _openNotifications,
          ),
          IconButton(
            key: const Key('open-finance'),
            icon: const Icon(Icons.account_balance_wallet_outlined),
            tooltip: 'Finanças',
            // ao voltar, recarrega: pode ter recebido algo na área
            onPressed: () async {
              await context.push('/finance');
              if (mounted) await _loadAppointments();
            },
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Configurações',
            onPressed: () => context.push('/settings'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // Banner de atualização (updater): nova versão disponível
                ValueListenableBuilder<bool>(
                  valueListenable: _updateBanner,
                  builder: (_, show, __) => !show
                      ? const SizedBox.shrink()
                      : Material(
                          color: Colors.deepOrange,
                          child: SafeArea(
                            top: false,
                            child: ListTile(
                              dense: true,
                              leading: const Icon(Icons.system_update,
                                  color: Colors.white),
                              title: const Text('Nova versão disponível',
                                  style: TextStyle(
                                      color: Colors.white, fontSize: 14)),
                              trailing: _downloading
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2, color: Colors.white))
                                  : Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        TextButton(
                                          key: const Key('update-install'),
                                          onPressed: _doUpdate,
                                          child: const Text('Atualizar',
                                              style: TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.bold)),
                                        ),
                                        IconButton(
                                          key: const Key('update-dismiss'),
                                          tooltip: 'Fechar',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.close,
                                              color: Colors.white, size: 20),
                                          onPressed: _dismissUpdate,
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                ),
                const TrialBanner(),
                // Banner de paywall (RF-14): aparece quando a API devolve 402
                ValueListenableBuilder<String?>(
                  valueListenable: PaywallFlag.lastMessage,
                  builder: (_, msg, __) => msg == null
                      ? const SizedBox.shrink()
                      : Material(
                          color: AppColors.error,
                          child: SafeArea(
                            top: false,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 10),
                              child: Row(
                                children: [
                                  const Icon(Icons.lock_outline,
                                      color: Colors.white, size: 20),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(msg,
                                        style: const TextStyle(
                                            color: Colors.white, fontSize: 13)),
                                  ),
                                  TextButton(
                                    style: TextButton.styleFrom(
                                        foregroundColor: Colors.white),
                                    onPressed: () =>
                                        context.push('/subscription'),
                                    child: const Text('Ver planos'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : Column(
                          children: [
                            // Offline-first: banner quando servindo do cache
                            if (_offlineSync != null)
                              Material(
                                color: Colors.amber.shade700,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 6),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.cloud_off,
                                          color: Colors.white, size: 18),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'Modo offline — dados de '
                                          '${DateFormat('HH:mm').format(_offlineSync!)}',
                                          style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 13),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            // B6: seletor Dia / Semana / Mês (foco preservado)
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                              child: SegmentedButton<_AgendaView>(
                                segments: const [
                                  ButtonSegment(
                                      value: _AgendaView.dia,
                                      label: Text('Dia')),
                                  ButtonSegment(
                                      value: _AgendaView.semana,
                                      label: Text('Semana')),
                                  ButtonSegment(
                                      value: _AgendaView.mes,
                                      label: Text('Mês')),
                                ],
                                selected: {_view},
                                onSelectionChanged: (sel) =>
                                    _switchView(sel.first),
                              ),
                            ),
                            const SizedBox(height: 8),
                            // Ações no topo (antes eram FABs sobre a lista):
                            // marcar horário + bloquear horário (RF-A01).
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                              child: Wrap(
                                // compacto: botão + 4 ícones numa linha até
                                // em 360dp; Wrap só quebra em telas menores
                                spacing: 4,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  FilledButton.icon(
                                    onPressed: _openBooking,
                                    icon: const Icon(Icons.add, size: 18),
                                    label: const Text('Marcar horário'),
                                    style: FilledButton.styleFrom(
                                      backgroundColor:
                                          AppColors.primaryOf(context),
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 10),
                                      minimumSize: const Size(0, 40),
                                      textStyle: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                  IconButton.filledTonal(
                                    onPressed: _showBlockSheet,
                                    tooltip: 'Bloquear horário',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(Icons.lock_outline),
                                  ),
                                  // Lista/grade não se aplicam ao mês.
                                  if (_view != _AgendaView.mes) ...[
                                    if (_view == _AgendaView.semana &&
                                        _appointments.isNotEmpty)
                                      _buildCollapseAllButton(),
                                    _buildLayoutToggle(_AgendaLayout.lista,
                                        Icons.view_agenda_outlined, 'Lista'),
                                    _buildLayoutToggle(_AgendaLayout.grade,
                                        Icons.grid_view_outlined, 'Grade'),
                                  ],
                                ],
                              ),
                            ),
                            // Dia: semáforo de status numa linha própria,
                            // abaixo dos botões (alinhado à direita)
                            if (_view == _AgendaView.dia &&
                                _appointments.isNotEmpty)
                              Padding(
                                key: const Key('day-semaphore'),
                                padding:
                                    const EdgeInsets.fromLTRB(16, 6, 16, 0),
                                child: Align(
                                  alignment: Alignment.centerRight,
                                  child: _buildStatusSemaphore(_appointments),
                                ),
                              ),
                            const SizedBox(height: 8),
                            Expanded(
                              child: _view == _AgendaView.mes
                                  ? _MonthGrid(
                                      month: _windowStart(),
                                      appointments: _appointments,
                                      onDayTap: _openDay,
                                    )
                                  : _appointments.isEmpty
                                      ? _buildEmptyState(context)
                                      : _view == _AgendaView.semana
                                          ? _buildWeekList(timeFmt)
                                          : _layout == _AgendaLayout.grade
                                              ? _buildGrid(
                                                  _appointments, timeFmt)
                                              : ListView.builder(
                                                  padding:
                                                      const EdgeInsets.all(16),
                                                  itemCount:
                                                      _appointments.length,
                                                  itemBuilder: (_, i) =>
                                                      _buildAppointmentCard(
                                                          _appointments[i],
                                                          timeFmt),
                                                ),
                            ),
                          ],
                        ),
                ),
              ],
            ),
      bottomNavigationBar: _buildDayNavigator(),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    // B6: mensagem de vazio contextual por visão
    final title = _view == _AgendaView.semana
        ? 'Nada agendado para a semana'
        : 'Nada agendado para hoje';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.event_available,
                size: 80, color: AppColors.midOf(context)),
            const SizedBox(height: 16),
            Text(
              title,
              style: Theme.of(context).textTheme.headlineMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Toque em "Marcar horário" para começar',
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: AppColors.neutral),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAppointmentCard(Appointment a, DateFormat timeFmt) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: Container(
          key: Key('hora-${a.id}'),
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: _timeBackground(a),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Center(
            child: Text(
              timeFmt.format(a.startsAt),
              style: Theme.of(context)
                  .textTheme
                  .labelLarge
                  ?.copyWith(color: _timeForeground(a)),
            ),
          ),
        ),
        // ícone 🌐 ao lado do nome: cliente se cadastrou pelo link (toque
        // mostra a explicação)
        title: Row(children: [
          Flexible(
            child: Text(
                a.isBlock ? (a.canceledReason ?? 'Bloqueado') : a.clientName,
                style: Theme.of(context).textTheme.titleMedium),
          ),
          if (a.clientFromPublicLink) ...[
            const SizedBox(width: 6),
            const PublicLinkBadge(),
          ],
        ]),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text.rich(
                a.isBlock
                    ? TextSpan(text: '🔒 Bloqueado • ${_statusLabel(a.status)}')
                    : _statusSubtitle(a),
                style: a.isBlock
                    ? const TextStyle(fontStyle: FontStyle.italic)
                    : null),
            // veio pelo link de um estabelecimento (módulo agregador)
            if (a.aggregatorName != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: ViaAggregatorBadge(a.aggregatorName!,
                    key: Key('via-${a.id}')),
              ),
            // situação do pagamento (módulo de finanças)
            if (!a.isBlock && a.paymentStatus != PaymentStatus.none)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child:
                    PaymentStatusChip(a.paymentStatus, key: Key('pay-${a.id}')),
              ),
            // observações do prestador (privadas)
            if (a.notes != null && a.notes!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.sticky_note_2_outlined,
                        size: 14, color: AppColors.midOf(context)),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(a.notes!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(fontStyle: FontStyle.italic)),
                    ),
                  ],
                ),
              ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!a.isBlock) _buildDetailsButton(a),
            _buildActionsMenu(a) ?? const SizedBox(width: 48),
          ],
        ),
      ),
    );
  }

  /// Menu "⋮" de ações do agendamento (compartilhado entre lista e grade).
  /// Remarcado não tem menu: é histórico — o agendamento novo já existe e
  /// remarcar de novo criaria um duplicado.
  /// "Ver bloqueio": dia, horário, duração e motivo. Devolve true se o
  /// prestador tocou em "Liberar horário" (só pra bloqueio futuro).
  Future<bool?> _showBlockDetails(Appointment a) {
    final theme = Theme.of(context);
    final dia = DateFormat("EEEE, d 'de' MMMM", 'pt_BR').format(a.startsAt);
    final hm = DateFormat('HH:mm', 'pt_BR');
    final motivo = (a.canceledReason ?? '').trim();
    Widget row(IconData icon, String label, String value, {Key? key}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: AppColors.primaryOf(context)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: AppColors.neutral)),
                    Text(value, key: key, style: theme.textTheme.bodyLarge),
                  ],
                ),
              ),
            ],
          ),
        );
    return showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        // rolável: em tela pequena o painel não estoura
        child: SingleChildScrollView(
            child: Padding(
          key: const Key('block-details'),
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                const Text('🔒 ', style: TextStyle(fontSize: 20)),
                Text('Bloqueio', style: theme.textTheme.titleLarge),
              ]),
              const SizedBox(height: 8),
              row(Icons.event, 'Dia',
                  '${dia[0].toUpperCase()}${dia.substring(1)}'),
              row(
                  Icons.schedule,
                  'Horário',
                  '${hm.format(a.startsAt)} às ${hm.format(a.endsAt)} '
                      '(${humanDuration(a.endsAt.difference(a.startsAt).inMinutes)})',
                  key: const Key('block-details-time')),
              row(Icons.notes, 'Motivo',
                  motivo.isEmpty ? 'Sem motivo informado' : motivo,
                  key: const Key('block-details-reason')),
              if (_isPast(a))
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Esse horário já passou.',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: AppColors.neutral)),
                ),
              const SizedBox(height: 12),
              if (!_isPast(a))
                OutlinedButton.icon(
                  key: const Key('block-details-release'),
                  onPressed: () => Navigator.pop(ctx, true),
                  icon: const Icon(Icons.lock_open),
                  label: const Text('Liberar horário'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Fechar'),
              ),
            ],
          ),
        )),
      ),
    );
  }

  Widget? _buildActionsMenu(Appointment a) {
    if (_statusKind(a) == _StatusKind.remarcado) return null;
    return a.isBlock
        ? PopupMenuButton<String>(
            onSelected: (v) => _handleAppointmentAction(v, a),
            itemBuilder: (_) => [
              const PopupMenuItem(
                  value: 'view_block', child: Text('Ver bloqueio')),
              // Horário já passou: nada a liberar.
              if (!_isPast(a))
                const PopupMenuItem(
                    value: 'cancel', child: Text('Liberar horário')),
            ],
          )
        : PopupMenuButton<String>(
            onSelected: (v) => _handleAppointmentAction(v, a),
            itemBuilder: (_) => [
              // Confirmar só faz sentido antes do horário (API recusa depois).
              if (a.status == 'pending' && !_isPast(a)) ...[
                const PopupMenuItem(value: 'confirm', child: Text('Confirmar')),
                const PopupMenuItem(
                    value: 'askConfirm',
                    child: Text('Pedir confirmação no WhatsApp')),
              ],
              // Remarcar e Cancelar valem para qualquer agendamento (passado
              // remarcado vira cancelado "remarcado" + novo confirmado).
              const PopupMenuItem(value: 'edit', child: Text('Remarcar')),
              // Concluir: só até hoje (dia futuro não aconteceu ainda).
              if (_isOnOrBeforeToday(a) &&
                  a.status != 'done' &&
                  a.status != 'canceled')
                const PopupMenuItem(value: 'done', child: Text('Concluir')),
              if (a.status != 'canceled')
                const PopupMenuItem(value: 'cancel', child: Text('Cancelar')),
            ],
          );
  }

  /// Abre o painel de detalhes; ícone preenchido quando há observação.
  /// [compact]: versão menor pro cartão da grade (pouca largura).
  Widget _buildDetailsButton(Appointment a, {bool compact = false}) {
    final hasNotes = a.notes != null && a.notes!.isNotEmpty;
    return IconButton(
      tooltip: 'Detalhes e observações',
      visualDensity: VisualDensity.compact,
      iconSize: compact ? 20 : null,
      padding: compact ? EdgeInsets.zero : null,
      constraints:
          compact ? const BoxConstraints.tightFor(width: 32, height: 32) : null,
      color: hasNotes ? AppColors.primaryOf(context) : AppColors.midOf(context),
      icon: Icon(hasNotes ? Icons.sticky_note_2 : Icons.sticky_note_2_outlined),
      onPressed: () => _showDetails(a),
    );
  }

  /// Painel com os dados do agendamento e as observações (privadas do
  /// prestador), com edição da observação no próprio painel.
  Future<void> _showDetails(Appointment a) async {
    var paymentsChanged = false;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AppointmentDetailsSheet(
        appointment: a,
        statusLabel: _displayStatus(a),
        onSave: (notes) => ref
            .read(agendaApiProvider)
            .dio
            .patch('/appointments/${a.id}', data: {'notes': notes}),
        loadClientNotes: a.clientId == null
            ? null
            : () async {
                final r = await ref
                    .read(agendaApiProvider)
                    .dio
                    .get('/clients/${a.clientId}');
                return (r.data as Map<String, dynamic>)['notes'] as String?;
              },
        payments: a.isBlock
            ? null
            : PaymentSection(
                appointmentId: a.id,
                api: ref.read(financeApiProvider),
                onChanged: () => paymentsChanged = true,
              ),
      ),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Observação salva')));
      await _loadAppointments();
    } else if (paymentsChanged && mounted) {
      await _loadAppointments();
    }
  }

  /// Botão do alternador lista/grade; destacado quando é o layout atual.
  Widget _buildLayoutToggle(_AgendaLayout layout, IconData icon, String label) {
    final selected = _layout == layout;
    return IconButton(
      visualDensity: VisualDensity.compact,
      onPressed: () => setState(() => _layout = layout),
      tooltip: label,
      isSelected: selected,
      icon: Icon(icon),
      style: IconButton.styleFrom(
        backgroundColor: selected ? AppColors.softOf(context) : null,
        foregroundColor:
            selected ? AppColors.primaryOf(context) : AppColors.neutral,
      ),
    );
  }

  /// Grade de 2 colunas. [embedded] = dentro da lista da semana (sem
  /// scroll próprio; quem rola é a lista de dias).
  Widget _buildGrid(List<Appointment> items, DateFormat timeFmt,
      {bool embedded = false}) {
    return GridView.builder(
      padding: embedded ? EdgeInsets.zero : const EdgeInsets.all(16),
      shrinkWrap: embedded,
      physics: embedded ? const NeverScrollableScrollPhysics() : null,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        // linha extra da marca "via {Estabelecimento}" quando algum
        // agendamento veio pelo link de um estabelecimento
        mainAxisExtent: items.any((a) => a.aggregatorName != null) ? 144 : 124,
      ),
      itemCount: items.length,
      itemBuilder: (_, i) => _buildAppointmentTile(items[i], timeFmt),
    );
  }

  /// Card compacto da grade: horário + menu no topo, cliente e serviço abaixo.
  Widget _buildAppointmentTile(Appointment a, DateFormat timeFmt) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 0, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // horário encolhe se faltar espaço (cartão estreito da grade)
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Container(
                      key: Key('hora-${a.id}'),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: _timeBackground(a),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        timeFmt.format(a.startsAt),
                        style: theme.textTheme.labelLarge
                            ?.copyWith(color: _timeForeground(a)),
                      ),
                    ),
                  ),
                ),
                const Spacer(),
                if (!a.isBlock) _buildDetailsButton(a, compact: true),
                // sem menu (remarcado): mantém a altura da linha
                _buildActionsMenu(a) ?? const SizedBox(height: 48),
              ],
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              // nome + ícone 🌐 (cadastro pelo link), como na lista; o
              // nome corta com "…" e o ícone fica sempre visível
              child: Row(children: [
                Flexible(
                  child: Text(
                    a.isBlock
                        ? (a.canceledReason ?? 'Bloqueado')
                        : a.clientName,
                    style: theme.textTheme.titleSmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (a.clientFromPublicLink) ...[
                  const SizedBox(width: 4),
                  const PublicLinkBadge(),
                ],
              ]),
            ),
            const SizedBox(height: 2),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text.rich(
                a.isBlock
                    ? TextSpan(text: '🔒 ${_statusLabel(a.status)}')
                    : _statusSubtitle(a),
                style: theme.textTheme.bodySmall
                    ?.copyWith(fontStyle: a.isBlock ? FontStyle.italic : null),
                // com a marca "via", o status fica em 1 linha (altura fixa)
                maxLines: a.aggregatorName != null ? 1 : 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (a.aggregatorName != null)
              Padding(
                padding: const EdgeInsets.only(right: 12, top: 2),
                child: ViaAggregatorBadge(a.aggregatorName!,
                    key: Key('via-${a.id}')),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDayNavigator() {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton.filled(
              onPressed: () => _shiftWindow(-1),
              icon: const Icon(Icons.chevron_left),
              style: IconButton.styleFrom(
                  backgroundColor: AppColors.softOf(context),
                  foregroundColor: AppColors.primaryOf(context)),
            ),
            if (_view == _AgendaView.semana)
              Expanded(child: _buildWeekStrip())
            else if (_view == _AgendaView.dia)
              // Dia: tocar na data abre o seletor de dias do mês.
              // Flexible+FittedBox: "Quarta-feira, 30/10" encolhe em 360dp.
              Flexible(
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: TextButton.icon(
                        onPressed: _pickDayOfMonth,
                        iconAlignment: IconAlignment.end,
                        icon: const Icon(Icons.arrow_drop_down),
                        // "Sexta-feira, 30/10": nome do dia antes da data
                        label: Text(
                            DateFormat("EEEE, dd/MM", 'pt_BR')
                                .format(_focusedDay)
                                .capitalize(),
                            key: const Key('day-footer-label')),
                        style: TextButton.styleFrom(
                          foregroundColor:
                              Theme.of(context).textTheme.titleMedium?.color,
                          textStyle: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      )))
            else
              Text(
                _view == _AgendaView.mes
                    ? DateFormat("MMMM 'de' yyyy", 'pt_BR')
                        .format(_focusedDay)
                        .capitalize()
                    : DateFormat('dd/MM').format(_focusedDay),
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            IconButton.filled(
              onPressed: () => _shiftWindow(1),
              icon: const Icon(Icons.chevron_right),
              style: IconButton.styleFrom(
                  backgroundColor: AppColors.softOf(context),
                  foregroundColor: AppColors.primaryOf(context)),
            ),
          ],
        ),
      ),
    );
  }

  /// Abre o wizard de agendamento e, ao voltar, recarrega a lista. Se o
  /// wizard devolver o agendamento criado, foca no dia dele pra que apareça.
  Future<void> _openBooking() async {
    final created = await context.push<booking.Appointment?>('/agenda/booking');
    if (!mounted) return;
    if (created != null) {
      final day = created.startsAt.toLocal();
      setState(() {
        _focusedDay = day;
        _collapsedDays.remove(DateTime(day.year, day.month, day.day));
      });
    }
    _loadAppointments();
  }

  /// Visão dia: popup acima do rodapé com os dias do mês em foco.
  Future<void> _pickDayOfMonth() async {
    final picked = await showDialog<DateTime>(
      context: context,
      builder: (_) => Dialog(
        alignment: Alignment.bottomCenter,
        insetPadding: const EdgeInsets.fromLTRB(16, 24, 16, 72),
        child: _DayOfMonthPicker(
          month: DateTime(_focusedDay.year, _focusedDay.month, 1),
          selectedDay: _focusedDay,
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() => _focusedDay = picked);
      _loadAppointments();
    }
  }

  /// Rodapé da semana: os 7 dias (dom..sáb) da semana em foco; o dia em
  /// foco aparece como "dd/MM" destacado. Tocar num dia foca nele e deixa
  /// só ele aberto na lista da semana.
  Widget _buildWeekStrip() {
    final theme = Theme.of(context);
    final start = _windowStart();
    final focus =
        DateTime(_focusedDay.year, _focusedDay.month, _focusedDay.day);
    return Row(
      key: const Key('week-strip'),
      children: List.generate(7, (i) {
        final day = start.add(Duration(days: i));
        final selected = day == focus;
        return Expanded(
          flex: selected ? 2 : 1,
          child: InkWell(
            key: Key('week-strip-${DateFormat('yyyy-MM-dd').format(day)}'),
            onTap: () => _focusWeekDay(day),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 40,
              margin: const EdgeInsets.symmetric(horizontal: 1),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected ? AppColors.softOf(context) : null,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                selected ? DateFormat('dd/MM').format(day) : '${day.day}',
                maxLines: 1,
                style: (selected
                        ? theme.textTheme.titleMedium
                        : theme.textTheme.bodyMedium)
                    ?.copyWith(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? AppColors.primaryOf(context) : null,
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  /// B6: lista da semana — agrupa por dia com cabeçalho ("segunda, 15"),
  /// dias do mais recente para o mais antigo; horário crescente dentro do dia.
  Widget _buildWeekList(DateFormat timeFmt) {
    final dayFmt = DateFormat('EEEE, d', 'pt_BR');
    final byDay = <DateTime, List<Appointment>>{};
    for (final a in _appointments) {
      final d = DateTime(a.startsAt.year, a.startsAt.month, a.startsAt.day);
      (byDay[d] ??= []).add(a);
    }
    final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: days.length,
      itemBuilder: (_, i) {
        final day = days[i];
        final items = byDay[day]!
          ..sort((a, b) => a.startsAt.compareTo(b.startsAt));
        final collapsed = _collapsedDays.contains(day);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Cabeçalho do dia: toque (ou seta) recolhe/mostra os agendamentos.
            InkWell(
              onTap: () => _toggleDay(day),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 4),
                child: Row(
                  children: [
                    Text(
                      dayFmt.format(day).capitalize(),
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    IconButton(
                      onPressed: () => _toggleDay(day),
                      tooltip: collapsed ? 'Mostrar' : 'Recolher',
                      visualDensity: VisualDensity.compact,
                      color: AppColors.primaryOf(context),
                      icon: Icon(
                          collapsed ? Icons.expand_more : Icons.expand_less),
                    ),
                    const Spacer(),
                    _buildStatusSemaphore(items),
                  ],
                ),
              ),
            ),
            if (!collapsed && _layout == _AgendaLayout.grade)
              _buildGrid(items, timeFmt, embedded: true)
            else if (!collapsed)
              ...items.map((a) => _buildAppointmentCard(a, timeFmt)),
          ],
        );
      },
    );
  }

  /// Semana: foca [day] e recolhe os demais dias (mesma janela, sem refetch).
  void _focusWeekDay(DateTime day) {
    final start = _windowStart();
    setState(() {
      _focusedDay = day;
      _collapsedDays
        ..clear()
        ..addAll(List.generate(7, (i) => start.add(Duration(days: i)))
            .where((d) => d != day));
    });
  }

  /// Dias da semana que têm agendamento (os que aparecem na lista).
  Set<DateTime> get _weekDaysWithAppointments => _appointments
      .map((a) => DateTime(a.startsAt.year, a.startsAt.month, a.startsAt.day))
      .toSet();

  /// Semana: se algum dia está aberto recolhe todos; senão expande todos.
  Widget _buildCollapseAllButton() {
    final allCollapsed = _collapsedDays.containsAll(_weekDaysWithAppointments);
    return IconButton(
      visualDensity: VisualDensity.compact,
      onPressed: () => setState(() {
        if (allCollapsed) {
          _collapsedDays.clear();
        } else {
          _collapsedDays.addAll(_weekDaysWithAppointments);
        }
      }),
      tooltip: allCollapsed ? 'Expandir todos' : 'Recolher todos',
      icon: Icon(allCollapsed ? Icons.unfold_more : Icons.unfold_less),
      color: AppColors.neutral,
    );
  }

  void _toggleDay(DateTime day) {
    setState(() {
      if (!_collapsedDays.remove(day)) {
        _collapsedDays.add(day);
      }
    });
  }

  /// Classificação visual do status. Remarcar cancela a linha original com
  /// motivo "remarcado" (API B5) — ela aparece como remarcada, não cancelada.
  _StatusKind _statusKind(Appointment a) {
    if (a.isBlock) return _StatusKind.outro;
    if (a.status == 'done') return _StatusKind.concluido;
    if (a.status == 'confirmed') return _StatusKind.confirmado;
    if (a.status == 'canceled') {
      return a.canceledReason == 'remarcado'
          ? _StatusKind.remarcado
          : _StatusKind.cancelado;
    }
    return _StatusKind.outro;
  }

  static Color? _statusColor(_StatusKind k) => switch (k) {
        _StatusKind.concluido => AppColors.agenvaBlue,
        _StatusKind.confirmado => AppColors.success,
        _StatusKind.cancelado => AppColors.error,
        _StatusKind.remarcado => AppColors.rescheduled,
        _StatusKind.outro => null,
      };

  /// Fundo do horário na cor do status (demais status: tom do tema).
  Color _timeBackground(Appointment a) =>
      _statusColor(_statusKind(a))?.withValues(alpha: 0.18) ??
      AppColors.softOf(context);

  Color _timeForeground(Appointment a) =>
      _statusColor(_statusKind(a)) ?? AppColors.primaryOf(context);

  /// "Serviço • Status"; concluído leva um check azul antes do status.
  InlineSpan _statusSubtitle(Appointment a) => TextSpan(
        text: '${a.serviceName} • ',
        children: [
          if (_statusKind(a) == _StatusKind.concluido)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 3),
                child: Icon(Icons.check_circle,
                    key: Key('check-concluido-${a.id}'),
                    size: 15,
                    color: AppColors.agenvaBlue),
              ),
            ),
          TextSpan(text: _displayStatus(a)),
        ],
      );

  String _displayStatus(Appointment a) =>
      _statusKind(a) == _StatusKind.remarcado
          ? 'Cancelado/Remarcado'
          : _statusLabel(a.status);

  /// Semáforo do dia: bolinhas azul/verde/vermelha/roxa com a quantidade
  /// de concluídos, confirmados, cancelados e remarcados (só as que têm 1+).
  Widget _buildStatusSemaphore(List<Appointment> items) {
    final counts = <_StatusKind, int>{};
    for (final a in items) {
      final k = _statusKind(a);
      if (k != _StatusKind.outro) counts[k] = (counts[k] ?? 0) + 1;
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final k in const [
          _StatusKind.concluido,
          _StatusKind.confirmado,
          _StatusKind.cancelado,
          _StatusKind.remarcado,
        ])
          if ((counts[k] ?? 0) > 0)
            Tooltip(
              message: switch (k) {
                _StatusKind.concluido => 'Concluídos',
                _StatusKind.confirmado => 'Confirmados',
                _StatusKind.cancelado => 'Cancelados',
                _ => 'Remarcados',
              },
              child: Container(
                key: Key('semaforo-${k.name}'),
                width: 22,
                height: 22,
                margin: const EdgeInsets.only(left: 6),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _statusColor(k),
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${counts[k]}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
      ],
    );
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'pending':
        return 'Pendente';
      case 'confirmed':
        return 'Confirmado';
      case 'done':
        return 'Concluído';
      case 'canceled':
        return 'Cancelado';
      case 'noshow':
        return 'Não compareceu';
      default:
        return status;
    }
  }

  /// Agendamento cujo horário já passou: sem cancelar/concluir/pedir
  /// confirmação (decisão de produto 21/09 — ação só com antecedência).
  /// Verbo em PT-BR da ação do menu (os valores internos são em inglês).
  static String _actionLabel(String action) => switch (action) {
        'cancel' => 'cancelar',
        'done' => 'concluir',
        'confirm' => 'confirmar',
        'edit' => 'remarcar',
        _ => 'fazer isso',
      };

  bool _isPast(Appointment a) => a.startsAt.isBefore(DateTime.now());

  /// Como chamar o cliente nas mensagens de WhatsApp (apelido ou nome).
  String _greeting(Appointment a) =>
      booking_logic.greetingName(a.clientName, a.clientNickname);

  /// Agendamento de hoje ou de um dia anterior (fuso do aparelho).
  bool _isOnOrBeforeToday(Appointment a) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(a.startsAt.year, a.startsAt.month, a.startsAt.day);
    return !day.isAfter(today);
  }

  /// Ao cancelar, abre o WhatsApp do cliente com mensagem pronta.
  /// O cliente não tem app — WhatsApp é o canal onde ele já está.
  Future<void> _notifyCancelOnWhatsapp(Appointment a) async {
    final when = booking_logic.formatWhen(a.startsAt);
    final msg = Uri.encodeComponent(
        'Olá, ${_greeting(a)}! Precisei remanejar seu horário de $when. '
        'Fale comigo para combinarmos outro horário! 🙂');
    final phone = ensureDdi55(a.clientPhone);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Avisar o cliente?'),
        content: Text(
            'Vamos abrir seu WhatsApp com uma mensagem pronta para ${a.clientName} avisando do cancelamento de $when.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Não precisa')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Abrir WhatsApp')),
        ],
      ),
    );
    if (ok == true) {
      await launchUrl(Uri.parse('https://wa.me/$phone?text=$msg'),
          mode: LaunchMode.externalApplication);
    }
  }

  /// RF-B01: pede confirmação do cliente — abre o WhatsApp com mensagem pronta
  /// contendo data/hora + link pessoal de confirmação (token HMAC do agendamento).
  Future<void> _askConfirmationOnWhatsapp(Appointment a) async {
    final when = booking_logic.formatWhen(a.startsAt);
    final link = await _confirmationLink(a);
    final msg = Uri.encodeComponent(
        'Olá, ${_greeting(a)}! Confirmando seu horário de $when. '
        'Pode confirmar sua presença aqui? $link 🙂');
    final phone = ensureDdi55(a.clientPhone);
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Pedir confirmação?'),
        content: Text(
            'Vamos abrir seu WhatsApp com uma mensagem para ${a.clientName} confirmar se vem em $when.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Agora não')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Abrir WhatsApp')),
        ],
      ),
    );
    if (ok == true) {
      await launchUrl(Uri.parse('https://wa.me/$phone?text=$msg'),
          mode: LaunchMode.externalApplication);
    }
  }

  /// Link público de confirmação: /p/<slug>/confirm/<id>?token=HMAC.
  /// O slug/token são gerados pela API no endpoint dedicado (RF-B01).
  Future<String> _confirmationLink(Appointment a) async {
    try {
      final api = ref.read(agendaApiProvider);
      final res = await api.dio.get('/appointments/${a.id}/confirm-link');
      return (res.data as Map<String, dynamic>)['link'] as String? ?? '';
    } catch (_) {
      return '';
    }
  }

  /// RF-C01: após remarcar, oferece avisar o cliente com a NOVA data/hora.
  /// B-remarque: recebe o appointment NOVO do wizard (resposta do PATCH) —
  /// sem GET /appointments/:id (endpoint inexistente na API).
  Future<void> _notifyRescheduledOnWhatsapp(
      Appointment a, booking.Appointment? novo) async {
    final whenText = booking_logic
        .buildRescheduleMessage(_greeting(a), novo)
        .replaceFirst('Olá, ${_greeting(a)}! ', '');
    if (!mounted) return;
    final msg = Uri.encodeComponent(
        booking_logic.buildRescheduleMessage(_greeting(a), novo));
    final phone = ensureDdi55(a.clientPhone);
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Avisar o cliente?'),
        content: Text(
            'Vamos abrir seu WhatsApp com uma mensagem para ${a.clientName} com o novo horário ($whenText).'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Não precisa')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Abrir WhatsApp')),
        ],
      ),
    );
    if (ok == true) {
      await launchUrl(Uri.parse('https://wa.me/$phone?text=$msg'),
          mode: LaunchMode.externalApplication);
    }
  }

  /// RF-A01..A03: sheet de bloqueio de horário. Cria appointment
  /// source='block' ocupando o intervalo escolhido do dia focado.
  /// RF-A: tela própria de bloqueio — mostra o dia (expediente,
  /// agendamentos, bloqueios) e só deixa escolher o que está livre.
  Future<void> _showBlockSheet() async {
    final api = ref.read(agendaApiProvider);
    final created = await Navigator.of(context).push<int>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => BlockTimePage(api: api, initialDate: _focusedDay),
    ));
    if (!mounted || created == null || created == 0) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(created == 1
            ? 'Horário bloqueado 🔒'
            : '$created horários bloqueados 🔒')));
    await _loadAppointments();
  }

  Future<void> _handleAppointmentAction(String action, Appointment a) async {
    if (action == 'view_block') {
      final liberar = await _showBlockDetails(a);
      if (liberar == true && mounted) {
        await _handleAppointmentAction('cancel', a);
      }
      return;
    }
    final api = ref.read(agendaApiProvider);
    try {
      switch (action) {
        case 'cancel':
          await api.dio
              .patch('/appointments/${a.id}', data: {'status': 'canceled'});
          // fora da caixa: avisa o cliente pelo WhatsApp que ele já tem
          if (mounted && a.clientPhone.isNotEmpty && !a.isBlock) {
            await _notifyCancelOnWhatsapp(a);
          }
          break;
        case 'done':
          await api.dio
              .patch('/appointments/${a.id}', data: {'status': 'done'});
          break;
        case 'confirm':
          await api.dio
              .patch('/appointments/${a.id}', data: {'status': 'confirmed'});
          break;
        case 'askConfirm':
          await _askConfirmationOnWhatsapp(a);
          return;
        case 'edit':
          // remarcar: abre o wizard reaproveitando cliente+serviço
          if (!mounted) return;
          // B3: converte pro model do wizard (classes distintas)
          final target = booking.Appointment(
            id: a.id,
            startsAt: a.startsAt,
            endsAt: a.endsAt,
            status: a.status,
            clientId: a.clientId,
            serviceId: a.serviceId,
            notes: a.notes,
            // folga original (antes ia 0 e a remarcação perdia a folga)
            bufferMin: a.bufferMin,
            // serviço pode ter sido excluído: o wizard usa estes dados
            serviceName: a.serviceName,
            servicePriceCents: a.servicePriceCents,
            // cliente pode estar arquivado (fora de GET /clients)
            clientName: a.clientName,
            clientPhone: a.clientPhone,
          );
          final changed = await context.push<booking.Appointment?>(
              '/agenda/booking',
              extra: {'reschedule': target});
          if (!mounted) {
            return;
          }
          await _loadAppointments();
          if (!mounted) {
            return;
          }
          if (changed != null) {
            // RF-C01: remarcou — oferece avisar o cliente no WhatsApp.
            // B-remarque: `changed` é a NOVA linha (id novo da API);
            // null = retorno sem agendamento (cancelamento/offline).
            if (mounted && a.clientPhone.isNotEmpty) {
              await _notifyRescheduledOnWhatsapp(a, changed);
            }
          }
          return;
      }
      if (mounted) await _loadAppointments();
    } catch (e) {
      debugPrint('[agenda] falha em $action: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text('Não consegui ${_actionLabel(action)}: ${humanError(e)}'),
            backgroundColor: AppColors.error));
      }
    }
  }
}

class Appointment {
  final String id;
  final String clientName;
  final String clientPhone;
  final String serviceName;
  final DateTime startsAt;
  final DateTime endsAt;
  final String status;
  // RF-A: 'app' | 'public_link' | 'block' — block = bloqueio de horário
  final String source;
  // RF-A02: motivo do bloqueio (mesma coluna de canceled_reason)
  final String? canceledReason;

  /// Observações do prestador (privadas).
  final String? notes;

  /// Como o cliente prefere ser chamado (mensagens de WhatsApp).
  final String? clientNickname;
  // B3: FKs pro modo remarcar (wizard pré-preenche cliente/serviço)
  final String? clientId;
  final String? serviceId;

  /// Preço do serviço (pro resumo da remarcação, mesmo se ele foi excluído).
  final int servicePriceCents;

  /// Folga depois do atendimento (min) — remarcar preserva.
  final int bufferMin;

  /// 'public_link' = o cliente se cadastrou no agendamento online.
  final String clientOrigin;
  bool get clientFromPublicLink => clientOrigin == 'public_link';

  /// Estabelecimento por cujo link o cliente marcou (null = link próprio).
  final String? aggregatorName;

  /// Finanças (API 0027): valor cobrado neste atendimento e situação.
  final int priceCents;
  final int paidCents;
  final int balanceCents;
  final PaymentStatus paymentStatus;

  bool get isBlock => source == 'block';

  Appointment({
    required this.id,
    required this.clientName,
    required this.clientPhone,
    required this.serviceName,
    required this.startsAt,
    required this.endsAt,
    required this.status,
    this.source = 'app',
    this.canceledReason,
    this.notes,
    this.clientNickname,
    this.clientId,
    this.serviceId,
    this.servicePriceCents = 0,
    this.bufferMin = 0,
    this.clientOrigin = 'app',
    this.aggregatorName,
    this.priceCents = 0,
    this.paidCents = 0,
    this.balanceCents = 0,
    this.paymentStatus = PaymentStatus.none,
  });

  factory Appointment.fromJson(Map<String, dynamic> j) => Appointment(
        id: j['id'],
        clientName: j['client_name'] ?? j['clientName'] ?? '',
        clientPhone: j['client_phone'] ?? j['clientPhone'] ?? '',
        serviceName: j['service_name'] ?? j['serviceName'] ?? '',
        startsAt: DateTime.parse(j['starts_at'] ?? j['startsAt']).toLocal(),
        endsAt: DateTime.parse(j['ends_at'] ?? j['endsAt']).toLocal(),
        status: j['status'] ?? 'pending',
        source: j['source'] ?? 'app',
        canceledReason: j['canceled_reason'] ?? j['canceledReason'],
        notes: j['notes'] as String?,
        clientNickname: j['client_nickname'] as String?,
        clientId: j['client_id'] ?? j['clientId'],
        serviceId: j['service_id'] ?? j['serviceId'],
        servicePriceCents: (j['service_price_cents'] ?? 0) as int,
        bufferMin: (j['buffer_min'] ?? j['bufferMin'] ?? 0) as int,
        clientOrigin: j['client_origin'] as String? ?? 'app',
        aggregatorName: j['aggregator_name'] as String?,
        // API sem o módulo de finanças: cai no preço de tabela, sem situação
        priceCents: (j['price_cents'] ?? j['service_price_cents'] ?? 0) as int,
        paidCents: (j['paid_cents'] ?? 0) as int,
        balanceCents: (j['balance_cents'] ??
            j['price_cents'] ??
            j['service_price_cents'] ??
            0) as int,
        paymentStatus: PaymentStatus.fromApi(j['payment_status'] as String?),
      );
}

/// Calendário mensal em bottom sheet: dias com eventos têm bolinha na cor
/// primária; tocar num dia fecha e navega a agenda diária pra ele.
/// Visão mês: calendário ocupando a tela, com os agendamentos de cada dia
/// listados dentro da célula (nome do cliente, em ordem de horário).
class _MonthGrid extends StatelessWidget {
  final DateTime month;
  final List<Appointment> appointments;
  final ValueChanged<DateTime> onDayTap;

  const _MonthGrid({
    required this.month,
    required this.appointments,
    required this.onDayTap,
  });

  static const _weekdays = [
    'DOM.',
    'SEG.',
    'TER.',
    'QUA.',
    'QUI.',
    'SEX.',
    'SÁB.'
  ];
  static const _minCellHeight = 96.0;
  static const _dayNumberHeight = 30.0;
  static const _chipHeight = 16.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final byDay = <DateTime, List<Appointment>>{};
    for (final a in appointments) {
      final d = DateTime(a.startsAt.year, a.startsAt.month, a.startsAt.day);
      (byDay[d] ??= []).add(a);
    }
    for (final list in byDay.values) {
      list.sort((a, b) => a.startsAt.compareTo(b.startsAt));
    }
    final firstWeekday = month.weekday % 7; // domingo = 0
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final rows = (firstWeekday + daysInMonth + 6) ~/ 7;

    return Column(
      children: [
        if (appointments.isEmpty)
          // Empty state do mês: texto discreto, o calendário continua visível.
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text('Nada agendado neste mês',
                style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.neutral, fontStyle: FontStyle.italic)),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: _weekdays
                .map((w) => Expanded(
                      child: Center(
                        child: Text(w,
                            style: theme.textTheme.labelSmall
                                ?.copyWith(color: AppColors.neutral)),
                      ),
                    ))
                .toList(),
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: LayoutBuilder(builder: (context, constraints) {
            final cellHeight = (constraints.maxHeight / rows) < _minCellHeight
                ? _minCellHeight
                : constraints.maxHeight / rows;
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Column(
                children: List.generate(rows, (week) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: List.generate(7, (col) {
                      final dayNum = week * 7 + col - firstWeekday + 1;
                      if (dayNum < 1 || dayNum > daysInMonth) {
                        return Expanded(child: SizedBox(height: cellHeight));
                      }
                      final day = DateTime(month.year, month.month, dayNum);
                      return Expanded(
                        child: _buildDay(
                            context, day, byDay[day] ?? const [], cellHeight),
                      );
                    }),
                  );
                }),
              ),
            );
          }),
        ),
      ],
    );
  }

  Widget _buildDay(BuildContext context, DateTime day, List<Appointment> events,
      double height) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final isToday =
        day.year == now.year && day.month == now.month && day.day == now.day;
    // Quantos nomes cabem; o excedente vira "+N".
    final fit = ((height - _dayNumberHeight - 4) / _chipHeight).floor();
    final overflow = events.length > fit;
    final shown = overflow ? events.take(fit - 1).toList() : events;

    return InkWell(
      onTap: () => onDayTap(day),
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            Container(
              width: 26,
              height: 26,
              margin: const EdgeInsets.only(top: 2, bottom: 2),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isToday ? AppColors.primaryOf(context) : null,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '${day.day}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                  color: isToday ? Colors.white : null,
                ),
              ),
            ),
            ...shown.map((a) => _buildChip(context, a)),
            if (overflow)
              Text('+${events.length - shown.length}',
                  style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 10, color: AppColors.primaryOf(context))),
          ],
        ),
      ),
    );
  }

  Widget _buildChip(BuildContext context, Appointment a) {
    final canceled = a.status == 'canceled';
    final label =
        a.isBlock ? '🔒 ${a.canceledReason ?? 'Bloqueado'}' : a.clientName;
    return Container(
      height: _chipHeight - 2,
      margin: const EdgeInsets.only(bottom: 2, left: 2, right: 2),
      padding: const EdgeInsets.symmetric(horizontal: 3),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        // softOf já é translúcida; cancelado fica num cinza neutro.
        color: canceled
            ? AppColors.neutral.withValues(alpha: 0.12)
            : AppColors.softOf(context),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 9,
          height: 1.1,
          color: canceled ? AppColors.neutral : AppColors.primaryOf(context),
          decoration: canceled ? TextDecoration.lineThrough : null,
        ),
      ),
    );
  }
}

/// Seletor compacto dos dias de um mês (popup da visão dia).
class _DayOfMonthPicker extends StatelessWidget {
  final DateTime month;
  final DateTime selectedDay;

  const _DayOfMonthPicker({required this.month, required this.selectedDay});

  static const _weekdays = ['D', 'S', 'T', 'Q', 'Q', 'S', 'S'];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final firstWeekday = month.weekday % 7; // domingo = 0
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final rows = (firstWeekday + daysInMonth + 6) ~/ 7;
    final now = DateTime.now();

    return Padding(
      key: const Key('day-picker'),
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(DateFormat("MMMM 'de' yyyy", 'pt_BR').format(month).capitalize(),
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 12),
          Row(
            children: _weekdays
                .map((w) => Expanded(
                      child: Center(
                        child: Text(w,
                            style: theme.textTheme.labelSmall
                                ?.copyWith(color: AppColors.neutral)),
                      ),
                    ))
                .toList(),
          ),
          const SizedBox(height: 4),
          ...List.generate(rows, (week) {
            return Row(
              children: List.generate(7, (col) {
                final dayNum = week * 7 + col - firstWeekday + 1;
                if (dayNum < 1 || dayNum > daysInMonth) {
                  return const Expanded(child: SizedBox(height: 40));
                }
                final day = DateTime(month.year, month.month, dayNum);
                final selected = dayNum == selectedDay.day;
                final isToday = day.year == now.year &&
                    day.month == now.month &&
                    day.day == now.day;
                return Expanded(
                  child: InkWell(
                    onTap: () => Navigator.pop(context, day),
                    borderRadius: BorderRadius.circular(20),
                    child: Container(
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: selected ? AppColors.primaryOf(context) : null,
                        border: isToday && !selected
                            ? Border.all(color: AppColors.primaryOf(context))
                            : null,
                      ),
                      child: Text(
                        '$dayNum',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected ? Colors.white : null,
                        ),
                      ),
                    ),
                  ),
                );
              }),
            );
          }),
        ],
      ),
    );
  }
}

/// Painel de detalhes do agendamento: dados + observações, com edição.
/// Widget próprio pra que o controller do texto viva enquanto o painel
/// existir (inclusive durante a animação de fechar).
class _AppointmentDetailsSheet extends StatefulWidget {
  final Appointment appointment;
  final String statusLabel;
  final Future<void> Function(String notes) onSave;

  /// Busca as informações do CLIENTE (cadastro), só quando pedidas.
  final Future<String?> Function()? loadClientNotes;

  /// Bloco "Pagamento" (módulo de finanças); null = bloqueio de horário.
  final Widget? payments;

  const _AppointmentDetailsSheet({
    required this.appointment,
    required this.statusLabel,
    required this.onSave,
    this.loadClientNotes,
    this.payments,
  });

  @override
  State<_AppointmentDetailsSheet> createState() =>
      _AppointmentDetailsSheetState();
}

class _AppointmentDetailsSheetState extends State<_AppointmentDetailsSheet> {
  late final _ctrl =
      TextEditingController(text: widget.appointment.notes ?? '');
  bool _editing = false;
  bool _saving = false;
  String? _error;

  /// Informações do cliente: escondidas até o toque no botão.
  bool _clientInfoOpen = false;
  Future<String?>? _clientNotes;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave(_ctrl.text.trim());
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Não consegui salvar: ${humanError(e)}';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.appointment;
    final theme = Theme.of(context);
    final notes = a.notes ?? '';
    Widget row(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            Icon(icon, size: 18, color: AppColors.midOf(context)),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: theme.textTheme.bodyLarge)),
          ]),
        );

    return Padding(
      key: const Key('details-sheet'),
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(a.clientName, style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            row(Icons.event, booking_logic.formatWhen(a.startsAt)),
            row(Icons.miscellaneous_services, a.serviceName),
            row(Icons.info_outline, widget.statusLabel),
            if (a.aggregatorName != null)
              row(Icons.groups_outlined,
                  'Agendado pelo link de ${a.aggregatorName}'),
            if (a.clientPhone.isNotEmpty)
              row(Icons.phone, phoneForDisplay(a.clientPhone)),
            if (widget.loadClientNotes != null) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('details-client-info'),
                  onPressed: () => setState(() {
                    _clientInfoOpen = !_clientInfoOpen;
                    _clientNotes ??= widget.loadClientNotes!();
                  }),
                  icon: Icon(_clientInfoOpen
                      ? Icons.expand_less
                      : Icons.person_search_outlined),
                  label: Text(_clientInfoOpen
                      ? 'Ocultar informações do cliente'
                      : 'Ver informações do cliente'),
                ),
              ),
              if (_clientInfoOpen)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.softOf(context),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: FutureBuilder<String?>(
                    future: _clientNotes,
                    builder: (_, snap) {
                      if (snap.connectionState != ConnectionState.done) {
                        return const Center(
                            child: SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2)));
                      }
                      if (snap.hasError) {
                        return Text(
                            'Não consegui carregar: ${humanError(snap.error!)}',
                            style: const TextStyle(color: AppColors.error));
                      }
                      final info = snap.data ?? '';
                      return Text(
                        info.isEmpty
                            ? 'Nenhuma informação cadastrada para este cliente'
                            : info,
                        style: info.isEmpty
                            ? theme.textTheme.bodyMedium
                                ?.copyWith(color: AppColors.neutral)
                            : theme.textTheme.bodyLarge,
                      );
                    },
                  ),
                ),
            ],
            if (widget.payments != null) ...[
              const Divider(height: 24),
              widget.payments!,
            ],
            const Divider(height: 24),
            Row(children: [
              Expanded(
                child: Text('Detalhes / Observações do atendimento',
                    style: theme.textTheme.titleSmall),
              ),
              if (!_editing)
                TextButton.icon(
                  key: const Key('details-edit'),
                  onPressed: () => setState(() => _editing = true),
                  icon: const Icon(Icons.edit, size: 18),
                  label: const Text('Editar'),
                ),
            ]),
            const SizedBox(height: 4),
            if (!_editing)
              Text(
                notes.isEmpty ? 'Sem observações' : notes,
                style: notes.isEmpty
                    ? theme.textTheme.bodyMedium
                        ?.copyWith(color: AppColors.neutral)
                    : theme.textTheme.bodyLarge,
              )
            else ...[
              TextField(
                key: const Key('details-notes-field'),
                controller: _ctrl,
                autofocus: true,
                minLines: 2,
                maxLines: 5,
                maxLength: 1000,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                    helperText: 'Só você vê — o cliente não recebe.'),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(_error!,
                      style: const TextStyle(color: AppColors.error)),
                ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _saving
                        ? null
                        : () => setState(() {
                              _editing = false;
                              _ctrl.text = notes;
                            }),
                    child: const Text('Cancelar'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const Key('details-save'),
                    onPressed: _saving ? null : _save,
                    child: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Salvar'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// B6: visões da agenda (dia, semana e mês).
enum _AgendaView { dia, semana, mes }

enum _AgendaLayout { lista, grade }

enum _StatusKind { concluido, confirmado, cancelado, remarcado, outro }

extension StringExtension on String {
  String capitalize() =>
      isEmpty ? this : '${this[0].toUpperCase()}${substring(1)}';
}
