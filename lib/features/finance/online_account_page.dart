import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_error.dart';
import '../../core/cep/cep_service.dart';
import '../../core/utils/cpf.dart';
import '../../core/utils/input_masks.dart';
import '../../core/utils/phone_br.dart';
import '../../core/widgets/home_action.dart';
import '../../theme/app_theme.dart';
import 'finance_api.dart';
import 'money.dart';
import 'online_models.dart';

/// Recebimento online (F5-11, RF-F13): ativa a subconta Asaas do negócio e
/// mostra a situação (em análise, aprovada, recusada).
class OnlineAccountPage extends ConsumerStatefulWidget {
  /// Busca de CEP (injetável nos testes).
  final CepService? cepService;
  const OnlineAccountPage({super.key, this.cepService});

  @override
  ConsumerState<OnlineAccountPage> createState() => _OnlineAccountPageState();
}

class _OnlineAccountPageState extends ConsumerState<OnlineAccountPage> {
  late Future<OnlineAccount> _future = _load();

  Future<OnlineAccount> _load() => ref.read(financeApiProvider).onlineAccount();

  Future<void> _disconnect() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Desconectar sua conta Asaas?'),
        content: const Text(
          'O Agenva apaga a chave guardada e para de gerar links de cobrança. '
          'Cobranças já enviadas continuam valendo no Asaas.\n\n'
          'Para revogar de vez, apague também a chave "Agenva" no Asaas, em '
          'Integrações → Chaves de API.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Voltar')),
          FilledButton(
            key: const Key('online-disconnect-confirm'),
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Desconectar'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(financeApiProvider).disconnectOnline();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
            const SnackBar(content: Text('Conta Asaas desconectada')));
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(humanError(e))));
      }
    }
  }

  void _reload() {
    setState(() {
      // erro tratado pelo FutureBuilder; .ignore() evita o aviso de erro
      // "não tratado" entre o setState e o próximo build
      _future = _load()..ignore();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Recebimento online'),
        actions: const [HomeAction()],
      ),
      body: FutureBuilder<OnlineAccount>(
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(humanError(snap.error!),
                    style: const TextStyle(color: AppColors.error)),
                TextButton(
                    onPressed: _reload, child: const Text('Tentar de novo')),
              ]),
            );
          }
          final a = snap.data!;
          if (!a.available) {
            return const _Message(
              key: Key('online-unavailable'),
              icon: Icons.schedule,
              title: 'Em breve',
              text: 'O recebimento online ainda não está disponível. '
                  'Enquanto isso, registre os pagamentos pelo botão Receber.',
            );
          }
          return switch (a.status) {
            'pending' => _Message(
                key: const Key('online-pending'),
                icon: Icons.hourglass_top,
                title: 'Cadastro em análise no Asaas',
                text: 'Enviamos um e-mail do Asaas para você criar a senha e '
                    'mandar os documentos (identidade e selfie). Assim que for '
                    'aprovado, o botão "Cobrar pelo link" aparece nos '
                    'agendamentos.',
                action: TextButton.icon(
                  key: const Key('online-refresh'),
                  onPressed: _reload,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Verificar de novo'),
                ),
              ),
            'approved' => _Message(
                key: const Key('online-approved'),
                icon: Icons.check_circle,
                color: AppColors.success,
                title: a.isConnected
                    ? 'Sua conta Asaas está conectada'
                    : 'Recebimento online ativo',
                text: 'Abra um agendamento e toque em "Cobrar pelo link". O '
                    'cliente paga por Pix, cartão ou boleto, o dinheiro cai na '
                    'sua conta Asaas e o pagamento entra sozinho no Agenva.',
                action: a.isConnected
                    ? OutlinedButton.icon(
                        key: const Key('online-disconnect'),
                        onPressed: _disconnect,
                        icon: const Icon(Icons.link_off),
                        label: const Text('Desconectar conta Asaas'),
                      )
                    : null,
              ),
            'rejected' => const _Message(
                key: Key('online-rejected'),
                icon: Icons.error_outline,
                color: AppColors.error,
                title: 'Cadastro não aprovado',
                text: 'O Asaas não aprovou o cadastro. Veja o e-mail que eles '
                    'enviaram com o motivo ou fale com o suporte do Agenva.',
              ),
            _ => _Start(
                onDone: _reload,
                api: ref.read(financeApiProvider),
                cep: widget.cepService ?? CepService(),
              ),
          };
        },
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final IconData icon;
  final String title;
  final String text;
  final Color? color;
  final Widget? action;
  const _Message({
    super.key,
    required this.icon,
    required this.title,
    required this.text,
    this.color,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(padding: const EdgeInsets.all(24), children: [
      Icon(icon, size: 56, color: color ?? AppColors.primaryOf(context)),
      const SizedBox(height: 12),
      Text(title,
          textAlign: TextAlign.center, style: theme.textTheme.titleLarge),
      const SizedBox(height: 8),
      Text(text, textAlign: TextAlign.center, style: theme.textTheme.bodyLarge),
      if (action != null) ...[const SizedBox(height: 16), action!],
    ]);
  }
}

/// Primeiro passo: criar uma conta Asaas nova ou conectar a que já existe.
class _Start extends StatefulWidget {
  final FinanceApi api;
  final VoidCallback onDone;
  final CepService cep;
  const _Start({required this.api, required this.onDone, required this.cep});

  @override
  State<_Start> createState() => _StartState();
}

enum _Path { choose, create, connect }

class _StartState extends State<_Start> {
  _Path _path = _Path.choose;

  void _go(_Path p) => setState(() => _path = p);

  @override
  Widget build(BuildContext context) {
    switch (_path) {
      case _Path.create:
        return _ActivateForm(
            api: widget.api,
            onDone: widget.onDone,
            cep: widget.cep,
            onBack: () => _go(_Path.choose));
      case _Path.connect:
        return _ConnectForm(
            api: widget.api,
            onDone: widget.onDone,
            onBack: () => _go(_Path.choose));
      case _Path.choose:
        final theme = Theme.of(context);
        return ListView(
          key: const Key('online-choose'),
          padding: const EdgeInsets.all(16),
          children: [
            Text('Receba por Pix, cartão ou boleto',
                style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text(
              'O cliente paga pelo link e o pagamento entra sozinho no Agenva. '
              'O dinheiro cai numa conta Asaas em seu nome.',
            ),
            const SizedBox(height: 16),
            Card(
              child: ListTile(
                key: const Key('online-choose-create'),
                leading: const Icon(Icons.person_add_alt),
                title: const Text('Criar minha conta Asaas'),
                subtitle: const Text(
                    'Ainda não tenho conta. O Agenva abre uma para mim.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _go(_Path.create),
              ),
            ),
            Card(
              child: ListTile(
                key: const Key('online-choose-connect'),
                leading: const Icon(Icons.link),
                title: const Text('Já tenho conta no Asaas'),
                subtitle: const Text(
                    'Conectar a conta que eu já uso, com uma chave de API.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _go(_Path.connect),
              ),
            ),
          ],
        );
    }
  }
}

/// Conectar a conta Asaas que o profissional já tem: passo a passo para
/// gerar a chave de API com o nome "Agenva" (identificável e revogável).
class _ConnectForm extends StatefulWidget {
  final FinanceApi api;
  final VoidCallback onDone;
  final VoidCallback onBack;
  const _ConnectForm(
      {required this.api, required this.onDone, required this.onBack});

  @override
  State<_ConnectForm> createState() => _ConnectFormState();
}

class _ConnectFormState extends State<_ConnectForm> {
  final _key = TextEditingController();
  bool _hidden = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _key.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.api.connectOnline(_key.text);
      if (mounted) widget.onDone();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = humanError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget step(String n, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CircleAvatar(radius: 12, child: Text(n)),
            const SizedBox(width: 10),
            Expanded(child: Text(text)),
          ]),
        );
    return ListView(
      key: const Key('online-connect'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
              onPressed: widget.onBack,
              icon: const Icon(Icons.arrow_back),
              label: const Text('Voltar')),
        ),
        Text('Conectar minha conta Asaas', style: theme.textTheme.titleMedium),
        const SizedBox(height: 12),
        step(
            '1',
            'Entre na sua conta em asaas.com pelo computador (a chave não '
                'é gerada pelo app do Asaas).'),
        step('2', 'Vá em Integrações → Chaves de API.'),
        step(
            '3',
            'Gere uma nova chave com o nome "Agenva". Assim você sabe que '
                'ela é do Agenva e pode apagá-la quando quiser.'),
        step(
            '4', 'Copie a chave (o Asaas mostra uma única vez) e cole abaixo.'),
        const SizedBox(height: 8),
        TextField(
          key: const Key('online-api-key'),
          controller: _key,
          obscureText: _hidden,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: 'Chave de API "Agenva"',
            suffixIcon: IconButton(
              tooltip: _hidden ? 'Mostrar' : 'Esconder',
              icon: Icon(_hidden ? Icons.visibility : Icons.visibility_off),
              onPressed: () => setState(() => _hidden = !_hidden),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.softOf(context),
            borderRadius: BorderRadius.circular(8),
          ),
          child: const Text(
            'Essa chave dá acesso à sua conta Asaas. O Agenva guarda a chave '
            'cifrada, nunca mostra de volta e usa só para criar cobranças e '
            'acompanhar os pagamentos. Você pode desconectar aqui no app ou '
            'apagar a chave "Agenva" no Asaas a qualquer momento.',
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_error!,
                key: const Key('online-connect-error'),
                style: const TextStyle(color: AppColors.error)),
          ),
        const SizedBox(height: 16),
        FilledButton(
          key: const Key('online-connect-submit'),
          onPressed: _saving || _key.text.trim().isEmpty ? null : _connect,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Conectar conta'),
        ),
      ],
    );
  }
}

/// Formulário de ativação (dados exigidos pelo Asaas para abrir a subconta).
class _ActivateForm extends StatefulWidget {
  final FinanceApi api;
  final VoidCallback onDone;
  final CepService cep;
  final VoidCallback onBack;
  const _ActivateForm(
      {required this.api,
      required this.onDone,
      required this.cep,
      required this.onBack});

  @override
  State<_ActivateForm> createState() => _ActivateFormState();
}

class _ActivateFormState extends State<_ActivateForm> {
  final _form = GlobalKey<FormState>();
  final _doc = TextEditingController();
  final _birth = TextEditingController();
  final _phone = TextEditingController();
  final _income = TextEditingController();
  final _cep = TextEditingController();
  final _street = TextEditingController();
  final _number = TextEditingController();
  final _complement = TextEditingController();
  final _district = TextEditingController();
  final _email = TextEditingController();
  String _companyType = 'MEI';
  bool _saving = false;
  String? _error;
  String _lastCep = '';
  bool _searchingCep = false;
  String? _cepMessage;

  static const _companyTypes = {
    'MEI': 'MEI',
    'LIMITED': 'Limitada (LTDA)',
    'INDIVIDUAL': 'Empresário individual',
    'ASSOCIATION': 'Associação',
  };

  @override
  void initState() {
    super.initState();
    _doc.addListener(() => setState(() {}));
    _cep.addListener(_lookupCep);
  }

  /// CEP completo → preenche rua e bairro (ViaCEP), sem apagar o que o
  /// usuário já digitou.
  Future<void> _lookupCep() async {
    final zip = onlyDigits(_cep.text);
    if (zip.length != 8 || zip == _lastCep) return;
    _lastCep = zip;
    setState(() {
      _searchingCep = true;
      _cepMessage = null;
    });
    try {
      final r = await widget.cep.lookup(zip);
      if (!mounted) return;
      setState(() {
        if (r == null) {
          _cepMessage = 'CEP não encontrado. Preencha o endereço.';
        } else {
          if (_street.text.trim().isEmpty) _street.text = r.street;
          if (_district.text.trim().isEmpty) _district.text = r.district;
        }
      });
    } on CepException catch (e) {
      if (mounted) setState(() => _cepMessage = e.message);
    } finally {
      if (mounted) setState(() => _searchingCep = false);
    }
  }

  @override
  void dispose() {
    for (final c in [
      _doc,
      _birth,
      _phone,
      _income,
      _cep,
      _street,
      _number,
      _complement,
      _district,
      _email
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  static String _digits(String v) => v.replaceAll(RegExp(r'\D'), '');
  bool get _isCnpj => _digits(_doc.text).length > 11;

  /// "dd/mm/aaaa" → "aaaa-mm-dd"; inválida → null.
  static String? _isoDate(String v) {
    final m = RegExp(r'^(\d{2})/(\d{2})/(\d{4})$').firstMatch(v.trim());
    if (m == null) return null;
    final d = DateTime.tryParse('${m[3]}-${m[2]}-${m[1]}');
    if (d == null || d.day != int.parse(m[1]!)) return null;
    return '${m[3]}-${m[2]}-${m[1]}';
  }

  String? _required(String? v) =>
      (v == null || v.trim().isEmpty) ? 'Obrigatório' : null;

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.api.activateOnline(OnlineActivation(
        cpfCnpj: _digits(_doc.text),
        birthDate: _isCnpj ? null : _isoDate(_birth.text),
        companyType: _isCnpj ? _companyType : null,
        mobilePhone: _digits(_phone.text),
        incomeCents: parseMoney(_income.text) ?? 0,
        postalCode: _digits(_cep.text),
        address: _street.text.trim(),
        addressNumber: _number.text.trim(),
        complement: _complement.text,
        province: _district.text.trim(),
        email: _email.text,
      ));
      if (mounted) widget.onDone();
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = humanError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    InputDecoration dec(String label, {String? hint}) =>
        InputDecoration(labelText: label, hintText: hint);
    // SingleChildScrollView (não ListView): campos fora da tela continuam
    // construídos e são validados pelo Form
    return Form(
      key: _form,
      child: SingleChildScrollView(
        key: const Key('online-form'),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                  key: const Key('online-back'),
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back),
                  label: const Text('Voltar')),
            ),
            Text('Criar minha conta Asaas', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text(
              'Vamos abrir uma conta Asaas em seu nome. O dinheiro das cobranças '
              'cai nessa conta, e o Asaas vai pedir seus documentos por e-mail. '
              'Os dados abaixo vão só para o Asaas.',
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const Key('online-doc'),
              controller: _doc,
              keyboardType: TextInputType.number,
              inputFormatters: [DigitsMaskFormatter(14, maskCpfCnpj)],
              decoration: dec('CPF ou CNPJ'),
              validator: (v) {
                final d = _digits(v ?? '');
                final ok = d.length == 11 ? isValidCpf(d) : isValidCnpj(d);
                return ok ? null : 'CPF ou CNPJ inválido';
              },
            ),
            if (_isCnpj)
              DropdownButtonFormField<String>(
                key: const Key('online-company-type'),
                initialValue: _companyType,
                decoration: dec('Tipo de empresa'),
                items: [
                  for (final e in _companyTypes.entries)
                    DropdownMenuItem(value: e.key, child: Text(e.value)),
                ],
                onChanged: (v) => setState(() => _companyType = v ?? 'MEI'),
              )
            else
              TextFormField(
                key: const Key('online-birth'),
                controller: _birth,
                keyboardType: TextInputType.number,
                inputFormatters: [DigitsMaskFormatter(8, maskDate)],
                decoration: dec('Data de nascimento', hint: 'dd/mm/aaaa'),
                validator: (v) =>
                    _isoDate(v ?? '') == null ? 'Data inválida' : null,
              ),
            TextFormField(
              key: const Key('online-phone'),
              controller: _phone,
              keyboardType: TextInputType.phone,
              inputFormatters: [PhoneBrInputFormatter()],
              decoration: dec('Celular com DDD', hint: '(11) 98765-4321'),
              validator: (v) {
                final n = _digits(v ?? '').length;
                return n == 10 || n == 11 ? null : 'Celular inválido';
              },
            ),
            TextFormField(
              key: const Key('online-email'),
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'E-mail da conta Asaas (opcional)',
                helperText:
                    'Em branco, usamos o e-mail do seu login. Se ele já '
                    'tiver conta no Asaas, informe outro.',
                helperMaxLines: 2,
              ),
              validator: (v) {
                final t = (v ?? '').trim();
                if (t.isEmpty) return null;
                return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(t)
                    ? null
                    : 'E-mail inválido';
              },
            ),
            TextFormField(
              key: const Key('online-income'),
              controller: _income,
              keyboardType: TextInputType.number,
              inputFormatters: [CentsInputFormatter()],
              decoration: const InputDecoration(
                  labelText: 'Faturamento mensal aproximado',
                  prefixText: 'R\$ '),
              validator: (v) => (parseMoney(v ?? '') ?? 0) > 0
                  ? null
                  : 'Informe o faturamento',
            ),
            TextFormField(
              key: const Key('online-cep'),
              controller: _cep,
              keyboardType: TextInputType.number,
              inputFormatters: [DigitsMaskFormatter(8, maskCep)],
              decoration: InputDecoration(
                labelText: 'CEP',
                helperText: _cepMessage,
                suffixIcon: _searchingCep
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : null,
              ),
              validator: (v) =>
                  _digits(v ?? '').length == 8 ? null : 'CEP inválido',
            ),
            TextFormField(
              key: const Key('online-street'),
              controller: _street,
              decoration: dec('Rua'),
              validator: _required,
            ),
            Row(children: [
              Expanded(
                child: TextFormField(
                  key: const Key('online-number'),
                  controller: _number,
                  decoration: dec('Número'),
                  validator: _required,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: TextFormField(
                  key: const Key('online-complement'),
                  controller: _complement,
                  decoration: dec('Complemento (opcional)'),
                ),
              ),
            ]),
            TextFormField(
              key: const Key('online-district'),
              controller: _district,
              decoration: dec('Bairro'),
              validator: _required,
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!,
                    key: const Key('online-error'),
                    style: const TextStyle(color: AppColors.error)),
              ),
            const SizedBox(height: 20),
            FilledButton(
              key: const Key('online-submit'),
              onPressed: _saving ? null : _submit,
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Ativar recebimento online'),
            ),
          ],
        ),
      ),
    );
  }
}
