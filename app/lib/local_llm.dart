import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart' show ChatStreamEvent, ChatDelta, ChatDone, ChatError, apiInCloud;
import 'local_runtime.dart';
import 'sse.dart';

/// Modelo de texto rodando no próprio Mac. Por padrão é o modelo embutido, que o
/// app instala e inicia sozinho (LocalRuntime); quem preferir pode apontar para
/// um servidor próprio compatível com OpenAI (Ollama, LM Studio, mlx_lm). Quando
/// ligado, a conversa de teste com o clone acontece só no computador.
class LocalLlm {
  LocalLlm(this._prefs, this.runtime);
  final SharedPreferences _prefs;
  final LocalRuntimeBase runtime;
  final _http = http.Client();

  static const _enabledKey = 'local_llm_enabled';
  static const _urlKey = 'local_llm_url';
  static const _modelKey = 'local_llm_model';
  static const _embeddedKey = 'local_llm_embedded';
  static const defaultUrl = 'http://localhost:11434';
  static const recommendedModel = 'qwen3.5:9b';

  /// No app do Mac o modelo local vem ligado: o app cuida de instalar.
  static bool get onMac =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  /// Compilado para a nuvem (API_URL remota), o texto vem da GPU de lá por padrão.
  bool get enabled => _prefs.getBool(_enabledKey) ?? (onMac && !apiInCloud);
  set enabled(bool v) {
    _prefs.setBool(_enabledKey, v);
    if (v && embedded) runtime.ensure();
  }

  /// Modelo embutido (true) ou servidor próprio (false).
  bool get embedded => _prefs.getBool(_embeddedKey) ?? true;
  set embedded(bool v) {
    _prefs.setBool(_embeddedKey, v);
    if (v && enabled) runtime.ensure();
    if (!v) runtime.stop();
  }

  /// Liga o modelo embutido se for o caso (chamado ao abrir o app).
  void boot() {
    if (enabled && embedded && onMac) runtime.ensure();
  }

  String get serverUrl => _prefs.getString(_urlKey) ?? defaultUrl;
  set serverUrl(String v) => _prefs.setString(_urlKey, v.trim());
  String get baseUrl => embedded ? LocalRuntimeBase.url : serverUrl;
  String? get model =>
      embedded ? runtime.model?.alias : _prefs.getString(_modelKey);
  set model(String? v) =>
      v == null ? _prefs.remove(_modelKey) : _prefs.setString(_modelKey, v);

  /// Modelos instalados no servidor local, ou null se ele não respondeu.
  Future<List<String>?> models() async {
    try {
      final res = await _http
          .get(Uri.parse('$baseUrl/v1/models'))
          .timeout(const Duration(seconds: 3));
      if (res.statusCode != 200) return null;
      final data = (jsonDecode(res.body) as Map)['data'] as List;
      return [for (final m in data) m['id'] as String]..sort();
    } catch (_) {
      return null;
    }
  }

  Stream<ChatStreamEvent> chat(
    String system,
    List<({String role, String content})> history,
  ) async* {
    if (embedded && !runtime.ready) {
      runtime.ensure();
      yield ChatError(
        runtime.busy
            ? 'o modelo do Mac ainda está sendo preparado; acompanhe em Ajustes'
            : (runtime.error ?? 'o modelo do Mac não está rodando'),
      );
      return;
    }
    final m = model;
    if (m == null) {
      yield ChatError('escolha um modelo local em Ajustes');
      return;
    }
    final req = http.Request('POST', Uri.parse('$baseUrl/v1/chat/completions'))
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode({
        'model': m,
        'stream': true,
        'messages': [
          {'role': 'system', 'content': system},
          for (final h in history)
            {
              'role': h.role == 'user' ? 'user' : 'assistant',
              'content': h.content,
            },
        ],
        'chat_template_kwargs': {'enable_thinking': false},
      });
    http.StreamedResponse res;
    try {
      res = await _http.send(req);
    } catch (_) {
      yield ChatError('o modelo local não respondeu em $baseUrl');
      return;
    }
    if (res.statusCode >= 400) {
      yield ChatError('modelo local respondeu ${res.statusCode}');
      return;
    }
    final parser = SseParser();
    final think = ThinkStripper();
    await for (final chunk in res.stream.transform(utf8.decoder)) {
      for (final ev in parser.push(chunk)) {
        if (ev.data == '[DONE]') {
          yield ChatDone();
          return;
        }
        final delta =
            ((jsonDecode(ev.data) as Map)['choices'] as List?)
                    ?.firstOrNull?['delta']?['content']
                as String?;
        if (delta == null) continue;
        final visible = think.push(delta);
        if (visible.isNotEmpty) yield ChatDelta(visible);
      }
    }
    yield ChatDone();
  }
}

/// Remove blocos `<think>...</think>` de um texto que chega em pedaços.
class ThinkStripper {
  bool _inside = false;
  String _buf = '';

  String push(String chunk) {
    _buf += chunk;
    final out = StringBuffer();
    while (true) {
      final tag = _inside ? '</think>' : '<think>';
      final i = _buf.indexOf(tag);
      if (i >= 0) {
        if (!_inside) out.write(_buf.substring(0, i));
        _buf = _buf.substring(i + tag.length);
        _inside = !_inside;
        continue;
      }
      // Guarda um possível começo de tag partido entre pedaços.
      var keep = 0;
      for (var k = tag.length - 1; k > 0; k--) {
        if (_buf.endsWith(tag.substring(0, k))) {
          keep = k;
          break;
        }
      }
      if (!_inside) out.write(_buf.substring(0, _buf.length - keep));
      _buf = _buf.substring(_buf.length - keep);
      return out.toString();
    }
  }
}
