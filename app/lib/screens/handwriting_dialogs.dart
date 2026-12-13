import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/ui.dart';

const _imageTypes = XTypeGroup(
  label: 'Foto',
  extensions: ['png', 'jpg', 'jpeg', 'webp'],
  uniformTypeIdentifiers: ['public.image'],
);

String _mimeOf(String name) => switch (name.split('.').last.toLowerCase()) {
  'png' => 'image/png',
  'webp' => 'image/webp',
  _ => 'image/jpeg',
};

/// Envia uma página escrita à mão: a foto, o texto copiado com as mesmas quebras
/// de linha e se é texto corrido ou folha de letras soltas. Opcionalmente, uma
/// foto do papel em branco para o acabamento "papel".
class HandwritingPageDialog extends StatefulWidget {
  const HandwritingPageDialog({super.key, required this.api});
  final Api api;

  @override
  State<HandwritingPageDialog> createState() => _HandwritingPageDialogState();
}

class _HandwritingPageDialogState extends State<HandwritingPageDialog> {
  final _text = TextEditingController();
  Uint8List? _image;
  String _mime = 'image/jpeg';
  String _kind = 'corrido';
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final f = await openFile(acceptedTypeGroups: [_imageTypes]);
    if (f == null) return;
    final bytes = await f.readAsBytes();
    setState(() {
      _image = bytes;
      _mime = _mimeOf(f.name);
      _error = null;
    });
  }

  Future<void> _paper() async {
    final f = await openFile(acceptedTypeGroups: [_imageTypes]);
    if (f == null) return;
    try {
      await widget.api.addReference(
        'paper',
        _mimeOf(f.name),
        await f.readAsBytes(),
      );
      if (mounted) toast(context, 'Papel guardado para o acabamento "papel".');
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _send() async {
    if (_image == null) {
      setState(() => _error = 'escolha a foto da página');
      return;
    }
    if (_text.text.trim().length < 3) {
      setState(() => _error = 'copie o texto que está escrito na página');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.api.addReference(
        'handwriting',
        _mime,
        _image!,
        transcript: _text.text.trimRight(),
        sampleKind: _kind,
      );
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _sending = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Adicionar página escrita'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Foto de cima, com luz uniforme, a folha inteira no quadro. Escreva pelo menos algumas linhas de texto normal: é dele que saem as palavras e ligações da sua letra.',
                style: TextStyle(color: MultuaColors.muted),
              ),
              const SizedBox(height: 14),
              Tap(
                onTap: _pick,
                child: Container(
                  height: 180,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: MultuaColors.hairline),
                  ),
                  child: _image == null
                      ? const Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.add_photo_alternate_outlined),
                              SizedBox(height: 8),
                              Text(
                                'Escolher foto da página',
                                style: TextStyle(color: MultuaColors.muted),
                              ),
                            ],
                          ),
                        )
                      : Image.memory(_image!, fit: BoxFit.contain),
                ),
              ),
              const SizedBox(height: 14),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'corrido', label: Text('Texto corrido')),
                  ButtonSegment(value: 'isolado', label: Text('Letras soltas')),
                ],
                selected: {_kind},
                showSelectedIcon: false,
                onSelectionChanged: (v) => setState(() => _kind = v.first),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _text,
                minLines: 4,
                maxLines: 10,
                decoration: const InputDecoration(
                  labelText: 'O que está escrito',
                  hintText: 'Copie exatamente, com as mesmas quebras de linha e acentos.',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Só a sua letra, ou de quem consentiu. Não envie assinaturas.',
                style: TextStyle(color: MultuaColors.dim, fontSize: 13),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(color: MultuaColors.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _sending ? null : _paper,
          child: const Text('Foto do papel em branco'),
        ),
        TextButton(
          onPressed: _sending ? null : () => Navigator.pop(context, false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _sending ? null : _send,
          child: Text(_sending ? 'Enviando…' : 'Enviar página'),
        ),
      ],
    );
  }
}

/// Resultado da letra à mão: a página gerada, a comparação com a amostra e o
/// relatório do que foi improvisado ou ficou com pouca amostra.
class HandwritingResultDialog extends StatelessWidget {
  const HandwritingResultDialog({
    super.key,
    required this.job,
    required this.image,
  });
  final MediaJob job;
  final Uint8List? image;

  @override
  Widget build(BuildContext context) {
    final r = job.report ?? const {};
    List<String> list(String k) =>
        ((r[k] as List?) ?? const []).map((e) => '$e').toList();
    final improvised = ((r['improvised'] as Map?) ?? const {}).map(
      (k, v) => MapEntry('$k', '$v'),
    );
    final missing = list('missing')
        .where((c) => !improvised.containsKey(c))
        .toList();
    final scarce = list('scarce');
    final notes = [...list('notes'), ...list('warnings')];
    final cmp = r['comparison_b64'] as String?;
    Widget section(String title, String body) => Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: MultuaType.eyebrow),
          const SizedBox(height: 4),
          Text(body, style: const TextStyle(color: MultuaColors.muted)),
        ],
      ),
    );
    return AlertDialog(
      title: const Text('Letra à mão'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (image != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.memory(image!, fit: BoxFit.contain),
                )
              else if (job.mime == 'application/pdf')
                const Text(
                  'Saiu em PDF (mais de uma página). Baixe pela galeria.',
                  style: TextStyle(color: MultuaColors.muted),
                ),
              if (cmp != null) ...[
                const SizedBox(height: 16),
                Text(
                  'Lado a lado com a sua amostra',
                  style: MultuaType.eyebrow,
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.memory(base64Decode(cmp), fit: BoxFit.contain),
                ),
              ],
              if (improvised.isNotEmpty)
                section(
                  'Improvisados',
                  [for (final e in improvised.entries) '${e.key}: ${e.value}']
                      .join('\n'),
                ),
              if (missing.isNotEmpty)
                section('Sem nenhuma base', missing.join(' ')),
              if (scarce.isNotEmpty)
                section(
                  'Pouca amostra',
                  'Mande mais páginas com: ${scarce.join(' ')}',
                ),
              if (notes.isNotEmpty) section('Observações', notes.join('\n')),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fechar'),
        ),
      ],
    );
  }
}
