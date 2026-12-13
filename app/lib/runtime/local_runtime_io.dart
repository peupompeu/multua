import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'types.dart';

/// Modelo de texto que o próprio app instala e roda no Mac, sem Ollama nem
/// terminal: baixa o servidor do llama.cpp (MIT) da release oficial no GitHub,
/// baixa o Qwen 3.5 (Apache 2.0) em GGUF, confere o SHA-256 dos dois, inicia o
/// servidor em 127.0.0.1 e o encerra quando o app fecha.
class LocalRuntime extends LocalRuntimeBase {
  LocalRuntime({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;

  // Não usar /releases/latest: a "latest" do llama.cpp pode ser uma release sem
  // binários (a v1.1.1 só tem nightly-tag.txt); os builds saem nas bNNNNN.
  static const _releaseApi =
      'https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=20';
  static const port = LocalRuntimeBase.port;
  static const url = LocalRuntimeBase.url;

  Process? _proc;
  bool _cancel = false;
  Future<void>? _running;
  Directory? _dir;

  void _set(RuntimePhase p, {double? progress, String? error}) {
    phase = p;
    this.progress = progress;
    this.error = error;
    notifyListeners();
  }

  /// Garante servidor e modelo e deixa tudo rodando. Pode ser chamado várias
  /// vezes: quem chega durante um preparo espera o mesmo preparo.
  @override
  Future<void> ensure() =>
      _running ??= _ensure().whenComplete(() => _running = null);

  /// Interrompe o download; os bytes baixados ficam e o próximo ensure continua.
  @override
  void pause() {
    if (!busy) return;
    _cancel = true;
  }

  Future<void> _ensure() async {
    if (!Platform.isMacOS) {
      _set(RuntimePhase.unsupported, error: 'o modelo embutido roda só no Mac');
      return;
    }
    if (ready && await _healthy()) return;
    _cancel = false;
    _set(RuntimePhase.preparing);
    try {
      final arch = (await Process.run('uname', [
        '-m',
      ])).stdout.toString().trim();
      if (arch != 'arm64') {
        _set(
          RuntimePhase.unsupported,
          error: 'precisa de um Mac com Apple Silicon (M1 ou mais novo)',
        );
        return;
      }
      memoryGb ??= await _memoryGb();
      model = ggufModels.firstWhere((m) => (memoryGb ?? 0) >= m.minMemoryGb);
      _dir ??= Directory(
        '${(await getApplicationSupportDirectory()).path}/llm',
      );
      await _dir!.create(recursive: true);

      // Um servidor nosso que ficou aberto (o app fechou à força) é reaproveitado.
      if (await _healthy()) {
        _set(RuntimePhase.ready);
        return;
      }
      final server = await _server();
      final gguf = await _model(model!);
      await _start(server, gguf, model!);
    } on _Paused {
      _set(RuntimePhase.paused, progress: progress);
    } catch (e) {
      _set(RuntimePhase.failed, error: _friendly(e));
    }
  }

  Future<int?> _memoryGb() async {
    final r = await Process.run('sysctl', ['-n', 'hw.memsize']);
    final bytes = int.tryParse(r.stdout.toString().trim());
    return bytes == null ? null : (bytes / (1 << 30)).round();
  }

  // Servidor ----------------------------------------------------------------

  Future<File> _server() async {
    final root = Directory('${_dir!.path}/server');
    final found = await _findServer(root);
    if (found != null) return found;

    _set(RuntimePhase.downloadingServer, progress: 0);
    final res = await _http.get(
      Uri.parse(_releaseApi),
      headers: {'Accept': 'application/vnd.github+json'},
    );
    if (res.statusCode != 200) {
      throw 'não consegui consultar o llama.cpp no GitHub (${res.statusCode})';
    }
    bool isMac(Map<String, dynamic> a) {
      final n = a['name'] as String;
      return n.contains('bin-macos-arm64') &&
          (n.endsWith('.zip') || n.endsWith('.tar.gz'));
    }

    final rel = (jsonDecode(res.body) as List)
        .cast<Map<String, dynamic>>()
        .firstWhere(
          (r) =>
              r['draft'] != true &&
              (r['assets'] as List).cast<Map<String, dynamic>>().any(isMac),
          orElse: () =>
              throw 'nenhuma release recente do llama.cpp tem build para Mac',
        );
    final tag = rel['tag_name'] as String;
    final asset = (rel['assets'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere(isMac);
    final digest = (asset['digest'] as String?)?.replaceFirst('sha256:', '');
    final name = asset['name'] as String;
    final tmp = File('${_dir!.path}/$name.part');
    await _download(
      Uri.parse(asset['browser_download_url'] as String),
      tmp,
      (asset['size'] as num).toInt(),
      digest,
    );
    final dest = Directory('${root.path}/$tag');
    if (await dest.exists()) await dest.delete(recursive: true);
    await dest.create(recursive: true);
    // O tar do macOS abre .zip e .tar.gz.
    final x = await Process.run('/usr/bin/tar', [
      '-xf',
      tmp.path,
      '-C',
      dest.path,
    ]);
    await tmp.delete();
    if (x.exitCode != 0) {
      throw 'não consegui abrir o servidor baixado: ${x.stderr}';
    }
    await Process.run('/usr/bin/xattr', [
      '-dr',
      'com.apple.quarantine',
      dest.path,
    ]);
    final bin = await _findServer(root);
    if (bin == null) throw 'o pacote do llama.cpp veio sem o llama-server';
    await Process.run('/bin/chmod', ['+x', bin.path]);
    return bin;
  }

  Future<File?> _findServer(Directory root) async {
    if (!await root.exists()) return null;
    await for (final e in root.list(recursive: true, followLinks: false)) {
      if (e is File && e.uri.pathSegments.last == 'llama-server') return e;
    }
    return null;
  }

  // Modelo ------------------------------------------------------------------

  Future<File> _model(GgufModel m) async {
    final f = File('${_dir!.path}/models/${m.file}');
    final ok = File('${f.path}.ok');
    if (await f.exists() && await ok.exists()) return f;
    await f.parent.create(recursive: true);

    _set(RuntimePhase.downloadingModel, progress: 0);
    final (size, sha) = await _hfInfo(m, File('${f.path}.meta'));
    final part = File('${f.path}.part');
    await _download(
      Uri.parse('https://huggingface.co/${m.repo}/resolve/main/${m.file}'),
      part,
      size,
      sha,
    );
    await part.rename(f.path);
    await ok.writeAsString(sha ?? 'sem hash');
    return f;
  }

  /// Tamanho e SHA-256 do arquivo no Hugging Face. Primeiro pelos cabeçalhos do
  /// próprio link de download (x-linked-size e x-linked-etag, sem passar pela API,
  /// que limita pedidos anônimos); se faltar, pela API. O resultado fica guardado
  /// ao lado do arquivo para as próximas tentativas.
  Future<(int, String?)> _hfInfo(GgufModel m, File cache) async {
    if (await cache.exists()) {
      try {
        final j = jsonDecode(await cache.readAsString()) as Map;
        return ((j['size'] as num).toInt(), j['sha256'] as String?);
      } catch (_) {}
    }
    (int, String?)? info;
    final head = await _withRetry(() async {
      final req =
          http.Request(
              'HEAD',
              Uri.parse(
                'https://huggingface.co/${m.repo}/resolve/main/${m.file}',
              ),
            )
            ..followRedirects = false
            ..headers['User-Agent'] = 'multua-app';
      return http.Response.fromStream(await _http.send(req));
    });
    final linkedSize = int.tryParse(head.headers['x-linked-size'] ?? '');
    final linkedEtag = head.headers['x-linked-etag']?.replaceAll('"', '');
    if (linkedSize != null &&
        linkedEtag != null &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(linkedEtag)) {
      info = (linkedSize, linkedEtag);
    } else {
      final res = await _withRetry(
        () => _http.get(
          Uri.parse('https://huggingface.co/api/models/${m.repo}/tree/main'),
          headers: {'User-Agent': 'multua-app'},
        ),
      );
      if (res.statusCode != 200) {
        throw 'não consegui consultar o modelo no Hugging Face (${res.statusCode})';
      }
      final entry = (jsonDecode(res.body) as List)
          .cast<Map<String, dynamic>>()
          .firstWhere(
            (e) => e['path'] == m.file,
            orElse: () => throw '${m.file} não está mais em ${m.repo}',
          );
      final lfs = entry['lfs'] as Map<String, dynamic>?;
      info = (
        ((lfs?['size'] ?? entry['size']) as num).toInt(),
        (lfs?['oid'] ?? lfs?['sha256']) as String?,
      );
    }
    await cache.writeAsString(jsonEncode({'size': info.$1, 'sha256': info.$2}));
    return info;
  }

  /// Repete pedidos recusados por limite (429) ou instabilidade (5xx), esperando
  /// o que o servidor pedir em Retry-After (até 1 minuto) ou cada vez mais.
  Future<http.Response> _withRetry(
    Future<http.Response> Function() send,
  ) async {
    for (var i = 0; ; i++) {
      final res = await send();
      final retry = res.statusCode == 429 || res.statusCode >= 500;
      if (!retry || i >= 5) return res;
      final after = int.tryParse(res.headers['retry-after'] ?? '');
      final wait = Duration(seconds: (after ?? (5 << i)).clamp(1, 60));
      error =
          'O Hugging Face pediu para esperar; tento de novo em ${wait.inSeconds} s.';
      notifyListeners();
      await Future<void>.delayed(wait);
      if (_cancel) throw _Paused();
      error = null;
    }
  }

  // Download com retomada e SHA-256 -----------------------------------------

  @visibleForTesting
  Future<void> download(Uri uri, File out, int size, String? sha256hex) =>
      _download(uri, out, size, sha256hex);

  /// Conexão que cai no meio (Wi-Fi, CDN) é comum em ~6 GB: retoma do ponto
  /// onde parou, com espera crescente, antes de desistir.
  Future<void> _download(Uri uri, File out, int size, String? sha256hex) async {
    for (var attempt = 1; ; attempt++) {
      try {
        return await _downloadOnce(uri, out, size, sha256hex);
      } on _Paused {
        rethrow;
      } catch (e) {
        final dropped =
            e is http.ClientException ||
            e is SocketException ||
            e is TimeoutException ||
            e == 'download incompleto, tente de novo';
        if (!dropped || attempt >= 8 || _cancel) rethrow;
        await Future<void>.delayed(Duration(seconds: 2 * attempt));
      }
    }
  }

  Future<void> _downloadOnce(
    Uri uri,
    File out,
    int size,
    String? sha256hex,
  ) async {
    var have = await out.exists() ? await out.length() : 0;
    if (have > size) {
      await out.delete();
      have = 0;
    }
    totalBytes = size;
    doneBytes = have;
    if (have < size) {
      final req = http.Request('GET', uri);
      if (have > 0) req.headers['Range'] = 'bytes=$have-';
      var res = await _http.send(req);
      for (
        var i = 0;
        (res.statusCode == 429 || res.statusCode >= 500) && i < 5;
        i++
      ) {
        await res.stream.drain<void>();
        final after = int.tryParse(res.headers['retry-after'] ?? '');
        await Future<void>.delayed(
          Duration(seconds: (after ?? (5 << i)).clamp(1, 60)),
        );
        if (_cancel) throw _Paused();
        final again = http.Request('GET', uri)..headers.addAll(req.headers);
        res = await _http.send(again);
      }
      if (res.statusCode == 200 && have > 0) {
        // O servidor ignorou o Range: recomeça do zero.
        have = 0;
        doneBytes = 0;
        await out.writeAsBytes(const []);
      } else if (res.statusCode != 200 && res.statusCode != 206) {
        throw 'download falhou (${res.statusCode})';
      }
      final sink = out.openWrite(
        mode: have > 0 ? FileMode.append : FileMode.write,
      );
      var last = DateTime.now();
      try {
        // Sem bytes por 60 s = conexão travada: cai no retry de _download.
        await for (final chunk in res.stream.timeout(
          const Duration(seconds: 60),
        )) {
          if (_cancel) throw _Paused();
          sink.add(chunk);
          doneBytes += chunk.length;
          if (DateTime.now().difference(last).inMilliseconds > 250) {
            last = DateTime.now();
            progress = doneBytes / size;
            notifyListeners();
          }
        }
      } finally {
        await sink.close();
      }
    }
    if (await out.length() != size) throw 'download incompleto, tente de novo';
    if (sha256hex != null) {
      progress = null; // conferindo
      notifyListeners();
      final got = await _sha256(out);
      if (got != sha256hex.toLowerCase()) {
        await out.delete();
        throw 'o arquivo baixado não confere (SHA-256); apaguei e vou baixar de novo';
      }
    }
  }

  static Future<String> _sha256(File f) async =>
      (await sha256.bind(f.openRead()).first).toString();

  // Processo ----------------------------------------------------------------

  Future<void> _start(File server, File gguf, GgufModel m) async {
    _set(RuntimePhase.starting);
    _proc = await Process.start(server.path, [
      '-m',
      gguf.path,
      '--alias',
      m.alias,
      '--host',
      '127.0.0.1',
      '--port',
      '$port',
      '--jinja',
      '-c',
      '16384',
      '-ngl',
      '99',
    ], workingDirectory: server.parent.path);
    final log = StringBuffer();
    void keep(List<int> d) {
      log.write(utf8.decode(d, allowMalformed: true));
      if (log.length > 8000) {
        final s = log.toString();
        log
          ..clear()
          ..write(s.substring(s.length - 4000));
      }
    }

    _proc!.stdout.listen(keep);
    _proc!.stderr.listen(keep);
    var exited = false;
    unawaited(
      _proc!.exitCode.then((code) {
        exited = true;
        _proc = null;
        if (phase == RuntimePhase.ready || phase == RuntimePhase.starting) {
          _set(
            RuntimePhase.failed,
            error: 'o servidor do modelo parou ($code)',
          );
        }
      }),
    );
    // Carregar o modelo na memória leva alguns segundos.
    for (var i = 0; i < 240; i++) {
      if (exited) {
        final tail = log
            .toString()
            .trim()
            .split('\n')
            .reversed
            .take(3)
            .toList()
            .reversed
            .join(' ');
        throw 'o servidor do modelo não abriu: $tail';
      }
      if (await _healthy()) {
        _set(RuntimePhase.ready);
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    throw 'o modelo demorou demais para carregar';
  }

  Future<bool> _healthy() async {
    try {
      final r = await _http
          .get(Uri.parse('$url/health'))
          .timeout(const Duration(seconds: 2));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Encerra o servidor (chamado quando o app fecha).
  @override
  Future<void> stop() async {
    final p = _proc;
    _proc = null;
    if (p == null) return;
    p.kill(ProcessSignal.sigterm);
    await p.exitCode.timeout(
      const Duration(seconds: 3),
      onTimeout: () {
        p.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
    phase = RuntimePhase.idle;
    notifyListeners();
  }

  /// Apaga servidor e modelo baixados.
  @override
  Future<void> remove() async {
    await stop();
    final d = _dir;
    if (d != null && await d.exists()) await d.delete(recursive: true);
    _set(RuntimePhase.idle);
  }

  static String _friendly(Object e) {
    if (e is SocketException) return 'sem internet para baixar o modelo';
    if (e is http.ClientException) return 'a conexão caiu durante o download';
    return e.toString();
  }
}

class _Paused implements Exception {}
