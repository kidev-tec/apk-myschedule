import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minha_agenda/core/utils/cpf.dart';
import 'package:minha_agenda/core/utils/input_masks.dart';

String _type(TextInputFormatter f, String text) => f
    .formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: text))
    .text;

void main() {
  test('máscaras parciais enquanto digita', () {
    expect(maskCep('17012'), '17012');
    expect(maskCep('17012000'), '17012-000');
    expect(maskCpf('5299822'), '529.982.2');
    expect(maskCpf('52998224725'), '529.982.247-25');
    expect(maskCnpj('11222333000181'), '11.222.333/0001-81');
    expect(maskCpfCnpj('52998224725'), '529.982.247-25');
    expect(maskCpfCnpj('112223330001'), '11.222.333/0001');
    expect(maskDate('1005'), '10/05');
    expect(maskDate('10051990'), '10/05/1990');
  });

  test('DigitsMaskFormatter: só dígitos, limite e cursor no fim', () {
    final f = DigitsMaskFormatter(8, maskDate);
    expect(_type(f, '10/05/1990xx99'), '10/05/1990');
    expect(_type(f, 'abc'), '');
    final v = f.formatEditUpdate(
        TextEditingValue.empty, const TextEditingValue(text: '1005'));
    expect(v.selection.baseOffset, v.text.length);
  });

  test('isValidCnpj', () {
    expect(isValidCnpj('11.222.333/0001-81'), isTrue);
    expect(isValidCnpj('11222333000180'), isFalse);
    expect(isValidCnpj('11111111111111'), isFalse);
    expect(isValidCnpj('123'), isFalse);
    // dígito verificador 0 (resto < 2)
    expect(isValidCnpj('04252011000110'), isTrue);
  });
}
