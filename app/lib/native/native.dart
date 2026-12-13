/// Recursos do Mac usados no aprendizado passivo: ler mensagens enviadas no
/// WhatsApp e no Mensagens, gravar o microfone, câmera e fotos. No navegador
/// tudo isso fica indisponível (o app web serve para conversar e aprovar).
library;

export 'native_stub.dart' if (dart.library.io) 'native_io.dart';
export 'types.dart';
