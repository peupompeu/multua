import 'package:flutter_test/flutter_test.dart';
import 'package:multua/screens/absorb_dialogs.dart';

void main() {
  const frase = 'Oi, tudo bem? Sou eu, falando do meu jeito de sempre.';

  test('ignora acento, pontuação e maiúsculas', () {
    expect(phraseWords('Água, É já!'), ['agua', 'e', 'ja']);
  });

  test('conta as palavras ditas da esquerda para a direita', () {
    expect(spokenWords(frase, ''), 0);
    expect(spokenWords(frase, 'oi tudo bem'), 3);
    expect(
      spokenWords(frase, 'Oi tudo bem sou eu falando do meu jeito de sempre'),
      11,
    );
  });

  test('tolera palavra engolida ou trocada', () {
    expect(spokenWords(frase, 'oi tudo bem sou falando do meu'), 8);
    expect(spokenWords(frase, 'oi todo bem'), 3);
  });

  test('não salta para longe nem volta', () {
    expect(spokenWords(frase, 'sempre'), 0);
    expect(spokenWords(frase, 'oi tudo bem oi'), 3);
  });

  test('algarismos do reconhecimento valem como palavra', () {
    expect(spokenWords('O número é nove, oito, sete.', 'O número é 9 8 7'), 6);
  });
}
