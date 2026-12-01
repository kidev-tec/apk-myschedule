import 'package:flutter/services.dart';

import 'cpf.dart';

/// Máscara de dígitos: mantém só números (até [maxDigits]) e formata com
/// [format] — ex.: CEP 00000-000, CPF 000.000.000-00. Cursor vai pro fim.
class DigitsMaskFormatter extends TextInputFormatter {
  final int maxDigits;
  final String Function(String digits) format;
  DigitsMaskFormatter(this.maxDigits, this.format);

  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    var d = onlyDigits(newValue.text);
    if (d.length > maxDigits) d = d.substring(0, maxDigits);
    final t = format(d);
    return TextEditingValue(
        text: t, selection: TextSelection.collapsed(offset: t.length));
  }
}

String _withSeparators(String d, Map<int, String> at) {
  final b = StringBuffer();
  for (var i = 0; i < d.length; i++) {
    final sep = at[i];
    if (sep != null) b.write(sep);
    b.write(d[i]);
  }
  return b.toString();
}

/// "17012000" → "17012-000" (parcial enquanto digita).
String maskCep(String d) => _withSeparators(d, {5: '-'});

/// "52998224725" → "529.982.247-25" (parcial enquanto digita).
String maskCpf(String d) => _withSeparators(d, {3: '.', 6: '.', 9: '-'});

/// "11222333000181" → "11.222.333/0001-81" (parcial enquanto digita).
String maskCnpj(String d) =>
    _withSeparators(d, {2: '.', 5: '.', 8: '/', 12: '-'});

/// Até 11 dígitos formata como CPF; a partir do 12º, como CNPJ.
String maskCpfCnpj(String d) => d.length <= 11 ? maskCpf(d) : maskCnpj(d);

/// "10051990" → "10/05/1990" (parcial enquanto digita).
String maskDate(String d) => _withSeparators(d, {2: '/', 4: '/'});
