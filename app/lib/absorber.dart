import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'models.dart';
import 'native/native.dart';

/// Faz o aprendizado passivo acontecer no Mac: de tempos em tempos lê o que a
/// pessoa enviou no WhatsApp e no Mensagens, procura fotos novas dela e grava as
/// ligações que ela escolheu gravar. A pessoa não precisa abrir a tela de treino.
class Absorber extends ChangeNotifier {
  Absorber(this.api);
  final Api api;

  static const every = Duration(minutes: 20);
  static const callChunk = Duration(seconds: 60);

  AbsorbState? state;
  final Set<String> busy = {};
  final Map<String, String> notes = {};
  Timer? _timer;

  bool calling = false;
  int callChunks = 0;
  VoiceRecorder? _callRec;
  Timer? _chunkTimer;

  void start() {
    _timer?.cancel();
    _timer = Timer.periodic(every, (_) => passive());
    Future.delayed(const Duration(seconds: 4), passive);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _chunkTimer?.cancel();
    _callRec?.dispose();
    super.dispose();
  }

  Future<AbsorbState?> refresh() async {
    try {
      state = await api.sources();
      notifyListeners();
    } on Object {
      // Sem rede: tenta de novo na próxima rodada.
    }
    return state;
  }

  bool enabled(String id) => state?.byId(id)?.enabled ?? false;

  /// Uma rodada silenciosa com tudo que está ligado e roda no Mac.
  Future<void> passive() async {
    if (!nativeMac || !api.isLoggedIn) return;
    await refresh();
    for (final id in ['whatsapp_mac', 'imessage_mac']) {
      if (enabled(id)) await syncMessages(id);
    }
    // Fotos no máximo uma vez por dia: conferir rostos acorda a GPU na nuvem, e cada
    // partida custa ~2 min carregando mais até 15 min ociosa.
    const photosKey = 'absorb.photos.lastPassive';
    final last = api.prefs.getInt(photosKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (enabled('photos') &&
        (state?.byId('face_scan')?.media ?? 0) > 0 &&
        now - last > const Duration(hours: 24).inMilliseconds) {
      await api.prefs.setInt(photosKey, now);
      await scanPhotos(pages: 2);
    }
  }

  void _note(String id, String text) {
    notes[id] = text;
    notifyListeners();
  }

  /// Lê as mensagens enviadas desde a última leitura e manda em lotes.
  Future<int> syncMessages(String id) async {
    if (!busy.add(id)) return 0;
    notifyListeners();
    final key = 'absorb.cursor.$id';
    var added = 0;
    try {
      while (true) {
        final cursor = api.prefs.getInt(key) ?? 0;
        final batch = id == 'whatsapp_mac'
            ? await readWhatsApp(cursor)
            : await readIMessage(cursor);
        for (var i = 0; i < batch.items.length; i += 500) {
          final end = i + 500 > batch.items.length
              ? batch.items.length
              : i + 500;
          added += await api.importItems(id, batch.items.sublist(i, end));
        }
        await api.prefs.setInt(key, batch.cursor);
        if (batch.items.length < 2000 || batch.cursor == cursor) break;
      }
      _note(id, added == 0 ? 'Nada novo' : '+$added agora');
    } on NativeUnavailable catch (e) {
      _note(id, e.message);
    } on ApiException catch (e) {
      _note(id, e.message);
    } finally {
      busy.remove(id);
      await refresh();
    }
    return added;
  }

  /// Procura a pessoa nas fotos, das mais novas para as mais antigas. Cada foto é
  /// vista uma vez só; as que não são dela são descartadas no servidor.
  Future<int> scanPhotos({int pages = 4}) async {
    const id = 'photos';
    if (!busy.add(id)) return 0;
    notifyListeners();
    var kept = 0;
    try {
      if (!await requestPhotos()) {
        throw NativeUnavailable('libere o acesso às Fotos para o Multua');
      }
      final seen = (api.prefs.getStringList('absorb.photos.seen') ?? [])
          .toSet();
      var checked = 0;
      for (var page = 0; page < 40 && checked < pages * 32; page++) {
        final thumbs = await photoBatch(page);
        if (thumbs.isEmpty) break;
        final fresh = thumbs.where((t) => !seen.contains(t.id)).toList();
        if (fresh.isEmpty) continue;
        final r = await api.facePhotos([for (final t in fresh) (t.id, t.jpeg)]);
        kept += (r['kept'] ?? 0) as int;
        checked += fresh.length;
        seen.addAll(fresh.map((t) => t.id));
        _note(id, 'Vi $checked fotos, você está em $kept');
      }
      final list = seen.toList();
      await api.prefs.setStringList(
        'absorb.photos.seen',
        list.length > 5000 ? list.sublist(list.length - 5000) : list,
      );
      if (checked == 0) _note(id, 'Nenhuma foto nova');
    } on NativeUnavailable catch (e) {
      _note(id, e.message);
    } on ApiException catch (e) {
      _note(id, e.message);
    } finally {
      busy.remove(id);
      await refresh();
    }
    return kept;
  }

  /// Liga a gravação de ligação: grava o microfone em trechos de um minuto e manda
  /// cada trecho para transcrição. Só a voz de quem está no Mac é captada.
  Future<void> startCall() async {
    if (calling) return;
    final rec = VoiceRecorder();
    try {
      await rec.start();
    } on NativeUnavailable catch (e) {
      _note('calls', e.message);
      return;
    }
    _callRec = rec;
    calling = true;
    callChunks = 0;
    notifyListeners();
    _chunkTimer = Timer.periodic(callChunk, (_) => _rollChunk());
  }

  Future<void> _rollChunk() async {
    final rec = _callRec;
    if (rec == null) return;
    final audio = await rec.stop();
    if (calling) await rec.start();
    if (audio != null) unawaited(_sendChunk(audio));
  }

  Future<void> _sendChunk(Uint8List audio) async {
    try {
      final r = await api.uploadVoice('calls', audio);
      if (r['kept'] == true) callChunks++;
      notifyListeners();
    } on ApiException catch (e) {
      _note('calls', e.message);
    }
  }

  Future<void> stopCall() async {
    if (!calling) return;
    calling = false;
    _chunkTimer?.cancel();
    final rec = _callRec;
    _callRec = null;
    notifyListeners();
    final audio = await rec?.stop();
    await rec?.dispose();
    if (audio != null) await _sendChunk(audio);
    _note(
      'calls',
      callChunks == 0 ? 'Nada aproveitável' : '${callChunks}min aproveitados',
    );
    await refresh();
  }
}
