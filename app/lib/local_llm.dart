import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'native/native.dart';
import 'api.dart' show ChatStreamEvent, ChatDelta, ChatDone, ChatError;
import 'sse.dart';

/// Modelo de texto rodando no próprio Mac (Ollama, LM Studio ou mlx_lm.server),
/// falando a API compatível com OpenAI. Quando ligado, a conversa de teste com o
/// clone acontece só no computador: nada passa pelo servidor do Multua.
class LocalLlm {
  LocalLlm(this._prefs);
  final SharedPreferences _prefs;
  final _http = http.Client();

  static const _enabledKey = 'local_llm_enabled';
  static const _urlKey = 'local_llm_url';
  static const _modelKey = 'local_llm_model';
  static const defaultUrl = 'http://localhost:11434';
  static const recommendedModel = 'qwen3.5:9b';

  bool get enabled => _prefs.getBool(_enabledKey) ?? false;
  set enabled(bool v) => _prefs.setBool(_enabledKey, v);
  String get baseUrl => _prefs.getString(_urlKey) ?? defaultUrl;
  set baseUrl(String v) => _prefs.setString(_urlKey, v.trim());
  String? get model => _prefs.getString(_modelKey);
  set model(String? v) =>
      v == null ? _prefs.remove(_modelKey) : _prefs.setString(_modelKey, v);

  /// Preparação automática no Mac: etapa atual (null = nada em andamento) e último erro.
  final setup = ValueNotifier<SetupProgress?>(null);
  final setupError = ValueNotifier<String?>(null);
  bool _preparing = false;

  /// Modelo para este Mac: o Qwen4 ocupa cerca de 37 GB, então só com 48 GB ou mais.
  static String modelFor(int memoryGb) =>
      memoryGb >= 48 ? 'qwen4:35b-a3b' : recommendedModel;

  /// Instala (se preciso), liga o servidor local e baixa o modelo, sem a pessoa fazer nada.
  Future<void> prepare() async {
    if (!nativeMac || _preparing) return;
    _preparing = true;
    setupError.value = null;
    try {
      final m = modelFor(await memoryGb());
      await for (final p in prepareLocalModel(baseUrl, m)) {
        setup.value = p;
      }
      model ??= m;
      // Na primeira vez que fica pronto, o clone passa a pensar no Mac (a pessoa pode voltar à nuvem).
      if (_prefs.getBool(_enabledKey) == null) enabled = true;
    } catch (e) {
      setup.value = null;
      setupError.value = e.toString();
    } finally {
      _preparing = false;
    }
  }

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
