import 'package:flutter_test/flutter_test.dart';
import 'package:multua/screens/live_call_screen.dart';

void main() {
  test('solta cada frase assim que ela termina', () {
    final s = SentenceSplitter();
    expect(s.push('Oi, tudo bem? Eu tô'), ['Oi, tudo bem?']);
    expect(s.push(' bem também. E você'), ['Eu tô bem também.']);
    expect(s.flush(), 'E você');
    expect(s.flush(), isNull);
  });

  test('não corta frase curta demais nem abreviação no começo', () {
    final s = SentenceSplitter();
    expect(s.push('Sr. Pedro chegou agora há pouco. '), [
      'Sr. Pedro chegou agora há pouco.',
    ]);
  });

  test('frase longa sem ponto corta na vírgula', () {
    final s = SentenceSplitter();
    final out = s.push(
      'Então, eu estava pensando no projeto inteiro desde ontem à noite, '
      'e acho que a gente devia mudar a ordem das coisas porque do jeito que está '
      'fica difícil entregar tudo até sexta',
    );
    expect(out, hasLength(1));
    expect(out.first.endsWith(','), isTrue);
  });
}
