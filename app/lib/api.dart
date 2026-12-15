import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'sse.dart';

bool _isLocalUrl(String url) =>
    RegExp(r'^https?://(localhost|127\.0\.0\.1|10\.0\.2\.2)(:|/|$)')
        .hasMatch(url);

/// URL da API. Defina com --dart-define=API_URL=... (no emulador Android use http://10.0.2.2:8787).
const _apiUrlDefine = String.fromEnvironment(
  'API_URL',
  defaultValue: 'http://localhost:8787',
);

/// URL da API na nuvem (--dart-define=CLOUD_API_URL=https://...). Um API_URL
/// remoto também vale como nuvem, para builds antigos.
const _cloudDefine = String.fromEnvironment('CLOUD_API_URL');

/// Onde o Multua roda: tudo neste Mac (API, modelos e dados locais) ou na nuvem.
enum RunWhere { mac, cloud }

/// A escolha de onde rodar. No Mac a pessoa escolhe; no iPhone (e na web) é
/// sempre a nuvem. Cada lado tem a sua conta, porque os dados ficam lá.
class Where {
  Where._();
  static const _key = 'multua_where';
  static SharedPreferences? _prefs;

  static String get localUrl =>
      _isLocalUrl(_apiUrlDefine) ? _apiUrlDefine : 'http://localhost:8787';
  static String get cloudUrl => _cloudDefine.isNotEmpty
      ? _cloudDefine
      : (_isLocalUrl(_apiUrlDefine) ? '' : _apiUrlDefine);

  /// Este aparelho roda o Multua sozinho (só o Mac tem modelos e API locais).
  static bool get macCapable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  /// Dá para escolher: é um Mac e há uma nuvem configurada.
  static bool get canChoose => macCapable && cloudUrl.isNotEmpty;

  static RunWhere get current {
    if (!macCapable) return cloudUrl.isEmpty ? RunWhere.mac : RunWhere.cloud;
    if (cloudUrl.isEmpty) return RunWhere.mac;
    final v = _prefs?.getString(_key);
    if (v == 'cloud') return RunWhere.cloud;
    if (v == 'mac') return RunWhere.mac;
    // Sem escolha ainda: o padrão do build (API_URL remoto = nuvem).
    return _isLocalUrl(_apiUrlDefine) ? RunWhere.mac : RunWhere.cloud;
  }

  static Future<void> set(RunWhere w) async => _prefs?.setString(_key, w.name);
}

/// URL da API em uso agora (muda quando a pessoa troca Mac e nuvem).
String get apiUrl =>
    Where.current == RunWhere.cloud ? Where.cloudUrl : Where.localUrl;

/// Falando com a API na nuvem: texto, transcrição e voz vêm da GPU de lá, e o
/// modelo de texto do Mac fica desligado.
bool get apiInCloud => Where.current == RunWhere.cloud;

class ApiException implements Exception {
  ApiException(this.status, this.message, [this.reasons = const []]);
  final int status;
  final String message;
  final List<String> reasons;
  @override
  String toString() =>
      reasons.isEmpty ? message : '$message: ${reasons.join(', ')}';
}

/// Evento da resposta do clone em streaming.
sealed class ChatStreamEvent {}

class ChatDelta extends ChatStreamEvent {
  ChatDelta(this.text);
  final String text;
}

class ChatDone extends ChatStreamEvent {}

class ChatError extends ChatStreamEvent {
  ChatError(this.message);
  final String message;
}

class Api {
  Api._(this._prefs);

  /// A sessão de cada lado fica guardada à parte: trocar não apaga a outra.
  static String get _tokenKey =>
      apiInCloud && Where.macCapable ? 'multua_token_cloud' : 'multua_token';

  final SharedPreferences _prefs;
  final http.Client _http = http.Client();

  static Future<Api> create() async {
    final prefs = await SharedPreferences.getInstance();
    Where._prefs = prefs;
    return Api._(prefs);
  }

  String? get token => _prefs.getString(_tokenKey);
  bool get isLoggedIn => token != null;

  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (token != null) 'Authorization': 'Bearer $token',
  };

  Future<dynamic> _send(String method, String path, [Object? body]) async {
    final req = http.Request(method, Uri.parse('$apiUrl$path'))
      ..headers.addAll(_headers);
    if (body != null) req.body = jsonEncode(body);
    final res = await http.Response.fromStream(await _http.send(req));
    final data = res.body.isEmpty
        ? null
        : jsonDecode(utf8.decode(res.bodyBytes));
    if (res.statusCode >= 400) {
      final err = (data is Map ? data['error'] : null) as Map?;
      throw ApiException(
        res.statusCode,
        err?['message'] ?? 'erro ${res.statusCode}',
        List<String>.from(err?['reasons'] ?? const []),
      );
    }
    return data;
  }

  // Conta
  Future<User> signup(String name, String email, String password) => _auth(
    '/auth/signup',
    {'name': name, 'email': email, 'password': password},
  );
  Future<User> login(String email, String password) =>
      _auth('/auth/login', {'email': email, 'password': password});

  /// Pede o código de recuperação por email. Responde igual exista a conta ou não.
  Future<void> forgotPassword(String email) =>
      _send('POST', '/auth/password/forgot', {'email': email});

  /// Troca a senha com o código do email e já entra (as outras sessões caem).
  Future<User> resetPassword(String email, String code, String password) =>
      _auth('/auth/password/reset', {
        'email': email,
        'code': code,
        'password': password,
      });

  Future<User> _auth(String path, Map<String, String> body) async {
    final r = await _send('POST', path, body);
    await _prefs.setString(_tokenKey, r['token']);
    return User.fromJson(r['user']);
  }

  Future<void> logout() async {
    try {
      await _send('POST', '/auth/logout');
    } catch (_) {}
    await _prefs.remove(_tokenKey);
  }

  Future<User> me() async => User.fromJson(await _send('GET', '/me'));

  /// Acorda a GPU da voz em segundo plano. Só ao abrir telas com voz: cada partida
  /// custa ~2 min carregando e até 15 min ociosa.
  Future<void> warm() async {
    try {
      await _send('POST', '/warm');
    } catch (_) {}
  }

  // Clone
  Future<CloneProfile?> myClone() async {
    final r = await _send('GET', '/clone');
    return r == null ? null : CloneProfile.fromJson(r);
  }

  Future<CloneProfile> createClone(
    String displayName,
    String bio,
    Map<String, String> questionnaire,
  ) async => CloneProfile.fromJson(
    await _send('POST', '/clone', {
      'display_name': displayName,
      'bio': bio,
      'questionnaire': questionnaire,
    }),
  );

  // Conversa de apresentação (onboarding por voz)
  Future<Map<String, dynamic>> interviewStart({
    String? displayName,
    bool privacy = false,
  }) async => await _send('POST', '/clone/interview/start', {
    'accept': true,
    'privacy': privacy,
    'display_name': ?displayName,
  });
  Future<Map<String, dynamic>> interviewTurn(
    List<Map<String, String>> history, {
    String? transcript,
    Uint8List? audio,
  }) async => await _send('POST', '/clone/interview/turn', {
    'history': history,
    'transcript': ?transcript,
    if (audio != null) 'audio_b64': base64Encode(audio),
    if (audio != null) 'mime': 'audio/wav',
  });

  /// Voz neural do Multua (Kokoro pt-BR), em WAV.
  Future<Uint8List> speak(String text, {String voice = 'pf_dora'}) async {
    final res = await _http
        .post(
          Uri.parse('$apiUrl/speak'),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode({'text': text, 'voice': voice}),
        )
        // A GPU da voz escala a zero: a partida a frio leva até ~50 s.
        .timeout(const Duration(seconds: 70));
    if (res.statusCode >= 400) {
      throw ApiException(res.statusCode, 'voz indisponível');
    }
    return res.bodyBytes;
  }

  /// Transcreve um trecho de fala com o Whisper (no Mac, local).
  Future<String> transcribe(Uint8List wav) async =>
      ((await _send('POST', '/speech/transcribe', {
            'audio_b64': base64Encode(wav),
          })) as Map)['text']
          as String? ??
      '';

  /// Uma fala da pessoa numa ligação: o texto vira amostra de fala e o áudio,
  /// amostra de voz (fonte "Ligações").
  /// Com a voz de outra pessoa (`voice`), nada entra no treino do clone.
  Future<void> liveTurn(String transcript, Uint8List? audio, {String? voice}) =>
      _send('POST', '/clone/live/turn', {
        'transcript': transcript,
        'audio_b64': ?(audio == null ? null : base64Encode(audio)),
        'voice': ?voice,
      });

  /// Uma frase na voz clonada, em PCM 16 bits mono que chega em pedaços enquanto
  /// a voz é gerada. Erros (sem amostra, identidade, consentimento) viram ApiException.
  /// `voice`: id da voz de outra pessoa (com consentimento); sem ele, a sua.
  Future<({int rate, Stream<Uint8List> chunks})> liveStream(
    String text, {
    String? voice,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final req = http.Request('POST', Uri.parse('$apiUrl/clone/live/stream'))
      ..headers.addAll({..._headers, 'Content-Type': 'application/json'})
      ..body = jsonEncode({'text': text, 'voice': ?voice});
    final res = await _http.send(req).timeout(timeout);
    if (res.statusCode >= 400) {
      throw ApiException(
        res.statusCode,
        _errorMessage(
          await res.stream.bytesToString(),
          'sua voz não respondeu',
        ),
      );
    }
    final rate = int.tryParse(res.headers['x-sample-rate'] ?? '') ?? 24000;
    return (rate: rate, chunks: res.stream.map(Uint8List.fromList));
  }

  static String _errorMessage(String body, String fallback) {
    try {
      final e = (jsonDecode(body) as Map)['error'] as Map;
      final reasons = (e['reasons'] as List?)?.cast<String>();
      return reasons != null && reasons.isNotEmpty
          ? reasons.join('; ')
          : e['message'] as String? ?? fallback;
    } catch (_) {
      return fallback;
    }
  }

  /// Uma frase na voz clonada da pessoa (conversa ao vivo). Devolve WAV.
  Future<Uint8List> liveSay(String text, {String? voice}) async {
    final res = await _http
        .post(
          Uri.parse('$apiUrl/clone/live/say'),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode({'text': text, 'voice': ?voice}),
        )
        .timeout(const Duration(seconds: 40));
    if (res.statusCode >= 400) {
      throw ApiException(
        res.statusCode,
        _errorMessage(res.body, 'sua voz não respondeu'),
      );
    }
    return res.bodyBytes;
  }

  Future<CloneProfile> interviewFinish(
    List<Map<String, String>> history,
  ) async => CloneProfile.fromJson(
    await _send('POST', '/clone/interview/finish', {'history': history}),
  );

  Future<List<Sample>> samples() async =>
      (await _send('GET', '/clone/samples') as List)
          .map((j) => Sample.fromJson(j))
          .toList();
  Future<void> addSample(String content, {String source = 'manual'}) =>
      _send('POST', '/clone/samples', {'content': content, 'source': source});
  Future<void> deleteSample(String id) => _send('DELETE', '/clone/samples/$id');

  /// Apaga o clone e tudo o que ele aprendeu. A conta fica.
  Future<void> deleteClone() => _send('DELETE', '/clone');
  Future<CloneProfile> train() async =>
      CloneProfile.fromJson(await _send('POST', '/clone/train'));

  // Conversas
  Future<List<Conversation>> conversations() async =>
      (await _send('GET', '/clone/conversations') as List)
          .map((j) => Conversation.fromJson(j))
          .toList();
  Future<Conversation> newConversation() async =>
      Conversation.fromJson(await _send('POST', '/clone/conversations', {}));
  Future<List<ChatMessage>> messages(String conversationId) async =>
      (await _send('GET', '/conversations/$conversationId/messages') as List)
          .map((j) => ChatMessage.fromJson(j))
          .toList();

  Stream<ChatStreamEvent> sendMessage(
    String conversationId,
    String content,
  ) async* {
    final req =
        http.Request(
            'POST',
            Uri.parse('$apiUrl/conversations/$conversationId/messages'),
          )
          ..headers.addAll(_headers)
          ..body = jsonEncode({'content': content});
    final res = await _http.send(req);
    if (res.statusCode >= 400) {
      final body = await res.stream.bytesToString();
      final err = (jsonDecode(body) as Map?)?['error'] as Map?;
      yield ChatError(err?['message'] ?? 'erro ${res.statusCode}');
      return;
    }
    final parser = SseParser();
    await for (final chunk in res.stream.transform(utf8.decoder)) {
      for (final ev in parser.push(chunk)) {
        final data = ev.data.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(ev.data) as Map<String, dynamic>;
        switch (ev.event) {
          case 'delta':
            yield ChatDelta(data['text'] as String);
          case 'done':
            yield ChatDone();
          case 'error':
            yield ChatError(
              data['message'] as String? ?? 'falha ao gerar resposta',
            );
        }
      }
    }
  }

  // Consentimento, identidade e mídia
  Future<void> acceptPrivacy() => _send('POST', '/clone/privacy');
  Future<Map<String, dynamic>> consents() async =>
      await _send('GET', '/clone/consents');
  Future<void> grantConsent(String modality, String termsVersion) => _send(
    'POST',
    '/clone/consents',
    {'modality': modality, 'terms_version': termsVersion, 'accept': true},
  );
  Future<void> revokeConsent(String modality) =>
      _send('DELETE', '/clone/consents/$modality');
  Future<void> requestVerification(Map<String, dynamic> evidence) =>
      _send('POST', '/me/identity-verification', {'evidence': evidence});
  Future<Map<String, dynamic>> generateMedia(
    String modality,
    String prompt, {
    Map<String, dynamic>? options,
    String? voiceProfileId,
  }) async => await _send('POST', '/clone/media', {
    'modality': modality,
    'prompt': prompt,
    'options': ?options,
    'voice_profile_id': ?voiceProfileId,
  });

  // Canais
  Future<List<Channel>> channels() async =>
      (await _send('GET', '/channels') as List)
          .map((j) => Channel.fromJson(j))
          .toList();
  Future<List<Integration>> integrations() async =>
      (await _send('GET', '/clone/integrations') as List)
          .map((j) => Integration.fromJson(j))
          .toList();
  Future<void> connectChannel(String channel) =>
      _send('POST', '/clone/integrations', {'channel': channel});
  Future<void> setReplyMode(String integrationId, String mode) => _send(
    'PATCH',
    '/clone/integrations/$integrationId',
    {'reply_mode': mode},
  );

  Future<void> disconnect(String integrationId) =>
      _send('DELETE', '/clone/integrations/$integrationId');
  Future<int?> syncNow(String integrationId) async =>
      ((await _send('POST', '/clone/integrations/$integrationId/sync'))
              as Map)['new_messages']
          as int?;

  /// URL de autorização OAuth do canal (abrir no navegador).
  Future<String> authorizeUrl(String channel) async =>
      (await _send('GET', '/clone/connect/$channel'))['url'] as String;
  Future<String> connectWhatsApp(String phoneNumberId, String token) async =>
      (await _send('POST', '/clone/integrations/whatsapp/credentials', {
            'phone_number_id': phoneNumberId,
            'access_token': token,
          }))['number']
          as String? ??
      '';

  // Aprovações
  Future<List<Draft>> drafts({String? status = 'pending'}) async =>
      (await _send(
        'GET',
        '/clone/drafts${status == null ? '' : '?status=$status'}',
      ) as List).map((j) => Draft.fromJson(j)).toList();
  Future<void> approveDraft(String id, {String? content}) =>
      _send('POST', '/clone/drafts/$id/approve', {'content': ?content});
  Future<void> discardDraft(String id) =>
      _send('POST', '/clone/drafts/$id/discard');

  // Estúdio
  Future<List<MediaJob>> mediaJobs() async =>
      (await _send('GET', '/clone/media') as List)
          .map((j) => MediaJob.fromJson(j))
          .toList();
  Future<Uint8List> mediaFile(String id) async {
    final res = await _http.get(
      Uri.parse('$apiUrl/clone/media/$id/file'),
      headers: _headers,
    );
    if (res.statusCode >= 400) {
      throw ApiException(res.statusCode, 'arquivo indisponível');
    }
    return res.bodyBytes;
  }

  Future<List<MediaReference>> references() async =>
      (await _send('GET', '/clone/references') as List)
          .map((j) => MediaReference.fromJson(j))
          .toList();
  Future<MediaReference> addReference(
    String kind,
    String mime,
    Uint8List data, {
    String? transcript,
    String? sampleKind,
  }) async => MediaReference.fromJson(
    await _send('POST', '/clone/references', {
      'kind': kind,
      'mime': mime,
      'data_b64': base64Encode(data),
      'transcript': ?transcript,
      'sample_kind': ?sampleKind,
    }),
  );

  /// true: usar na voz clonada; false: nunca usar; null: o app escolhe.
  Future<void> chooseReference(String id, bool? use) =>
      _send('PATCH', '/clone/references/$id', {'use': use});

  /// Separa a voz da pessoa da de quem estava junto nos trechos ainda não vistos.
  Future<Map<String, dynamic>> sortVoices() async =>
      (await _send('POST', '/clone/voice/sort') as Map).cast<String, dynamic>();
  Future<Uint8List> referenceData(String id) async {
    final res = await _http.get(
      Uri.parse('$apiUrl/clone/references/$id/data'),
      headers: _headers,
    );
    if (res.statusCode >= 400) {
      throw ApiException(res.statusCode, 'arquivo indisponível');
    }
    return res.bodyBytes;
  }

  Future<void> deleteReference(String id) =>
      _send('DELETE', '/clone/references/$id');

  // Aprendizado passivo
  Future<AbsorbState> sources() async =>
      AbsorbState.fromJson(await _send('GET', '/clone/sources'));
  Future<void> setSource(String id, bool enabled, {bool accept = false}) =>
      _send('PUT', '/clone/sources/$id', {
        'enabled': enabled,
        'accept': accept,
      });
  Future<void> forgetSource(String id) => _send('DELETE', '/clone/sources/$id');
  Future<int> importItems(String id, List<Map<String, dynamic>> items) async =>
      ((await _send('POST', '/clone/sources/$id/import', {'items': items}))
              as Map)['added']
          as int;
  Future<List<ReadingPhrase>> readingScript() async =>
      ((await _send('GET', '/clone/reading-script'))['phrases'] as List)
          .map((j) => ReadingPhrase.fromJson(j))
          .toList();
  Future<Map<String, dynamic>> uploadVoice(
    String source,
    Uint8List audio, {
    String? phraseId,
    String mime = 'audio/wav',
  }) async => Map<String, dynamic>.from(
    await _send('POST', '/clone/voice', {
      'source': source,
      'phrase_id': ?phraseId,
      'mime': mime,
      'data_b64': base64Encode(audio),
    }),
  );
  Future<Map<String, dynamic>> faceScan(
    List<(String pose, Uint8List jpeg)> frames,
  ) async => Map<String, dynamic>.from(
    await _send('POST', '/clone/face/scan', {
      'frames': [
        for (final f in frames)
          {'pose': f.$1, 'mime': 'image/jpeg', 'data_b64': base64Encode(f.$2)},
      ],
    }),
  );
  Future<Map<String, dynamic>> facePhotos(
    List<(String id, Uint8List jpeg)> photos,
  ) async => Map<String, dynamic>.from(
    await _send('POST', '/clone/face/photos', {
      'photos': [
        for (final p in photos)
          {
            'external_id': p.$1,
            'mime': 'image/jpeg',
            'data_b64': base64Encode(p.$2),
          },
      ],
    }),
  );

  // Vozes de outras pessoas
  Future<List<VoiceProfile>> voices() async =>
      ((await _send('GET', '/clone/voices'))['profiles'] as List)
          .map((j) => VoiceProfile.fromJson(j))
          .toList();
  Future<VoiceProfile> createVoice(String name, String relation) async =>
      VoiceProfile.fromJson(
        await _send('POST', '/clone/voices', {
          'name': name,
          'relation': relation,
        }),
      );
  Future<List<ReadingPhrase>> voiceScript(String id) async =>
      ((await _send('GET', '/clone/voices/$id/script'))['phrases'] as List)
          .map((j) => ReadingPhrase.fromJson(j))
          .toList();
  Future<Map<String, dynamic>> uploadVoiceSample(
    String id,
    String phraseId,
    Uint8List audio, {
    String mime = 'audio/wav',
  }) async => Map<String, dynamic>.from(
    await _send('POST', '/clone/voices/$id/samples', {
      'phrase_id': phraseId,
      'mime': mime,
      'data_b64': base64Encode(audio),
    }),
  );
  Future<void> deleteVoice(String id) => _send('DELETE', '/clone/voices/$id');

  // Treino fino da voz (só no Mac)
  /// Variantes (estado, progresso, medidas), estimativas, minutos de fala e a escolha.
  Future<Map<String, dynamic>> finetune() async =>
      Map<String, dynamic>.from(await _send('GET', '/clone/voice/finetune'));
  Future<Map<String, dynamic>> finetuneStatus() async =>
      Map<String, dynamic>.from(
        await _send('GET', '/clone/voice/finetune/status'),
      );
  Future<void> finetuneTrain(List<String> variants) =>
      _send('POST', '/clone/voice/finetune', {'variants': variants});
  Future<void> finetuneRemove(String variant) =>
      _send('DELETE', '/clone/voice/finetune/$variant');

  /// As frases de teste numa variante ("atual" = a voz de hoje), com as notas.
  Future<List<Map<String, dynamic>>> finetuneCompare(String variant) async =>
      ((await _send('POST', '/clone/voice/finetune/compare', {
                'variant': variant,
              }))['items']
              as List)
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
  Future<void> finetuneChoose(String? variant) =>
      _send('PUT', '/clone/voice/finetune/choice', {'variant': variant});

  // Modo local
  Future<String> systemPrompt() async =>
      (await _send('GET', '/clone/system-prompt'))['system'] as String;
  Future<Map<String, dynamic>> runtime() async =>
      Map<String, dynamic>.from(await _send('GET', '/runtime'));

  SharedPreferences get prefs => _prefs;
}
