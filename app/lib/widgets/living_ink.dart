import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Tinta viva: a pintura de Rorschach do Multua, desenhada a cada quadro por
/// um shader (shaders/living_ink.frag). Nada aqui é imagem pronta: aguadas,
/// faixas, hachuras, recortes, gotas, fios e respingos são camadas que mudam
/// sem parar. A pintura ocupa a área que o widget receber, de qualquer
/// proporção, e cada pessoa tem a sua semente.
class LivingInk extends StatefulWidget {
  const LivingInk({
    super.key,
    this.seed = 22,
    this.energy = 0.25,
    this.ink = 1,
    this.splash = 0,
    this.paper = false,
    this.hue = 0,
    this.mood,
  });

  /// Semente da pessoa (o id da conta passado por `blotSeed`).
  final int seed;

  /// 0 parado, 1 agitado (pensando).
  final double energy;

  /// 0 só os fios, 1 a pintura inteira.
  final double ink;

  /// Respingos extras (aprendendo).
  final double splash;

  /// Papel claro (true) ou tinta luminosa sobre o fundo escuro (false).
  final bool paper;

  /// Giro de cor da aura, em voltas (0 a 1).
  final double hue;

  /// Pesos fixos dos humores (rosa, amarela, azul, nanquim). Sem isso, eles se
  /// revezam sozinhos.
  final List<double>? mood;

  /// Relógio único: toda tinta do app está no mesmo instante da pintura.
  static final Stopwatch clock = Stopwatch()..start();

  /// Nos testes e nas capturas, fixa o instante da pintura (em segundos).
  static double? frozenTime;

  static Future<ui.FragmentProgram>? _program;
  static Future<ui.FragmentProgram> program() =>
      _program ??= ui.FragmentProgram.fromAsset('shaders/living_ink.frag');

  @override
  State<LivingInk> createState() => _LivingInkState();
}

class _LivingInkState extends State<LivingInk>
    with SingleTickerProviderStateMixin {
  ui.FragmentShader? _shader;
  Ticker? _ticker;
  final _tick = ValueNotifier<double>(0);

  @override
  void initState() {
    super.initState();
    LivingInk.program().then((p) {
      if (!mounted) return;
      setState(() => _shader = p.fragmentShader());
    }, onError: (_) {});
    if (LivingInk.frozenTime == null) {
      _ticker = createTicker((_) {
        _tick.value = LivingInk.clock.elapsedMicroseconds / 1e6;
      })..start();
    } else {
      _tick.value = LivingInk.frozenTime!;
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _shader?.dispose();
    _tick.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shader = _shader;
    if (shader == null) return const SizedBox.expand();
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: _InkPainter(shader, _tick, widget),
      ),
    );
  }
}

class _InkPainter extends CustomPainter {
  _InkPainter(this.shader, this.time, this.w) : super(repaint: time);
  final ui.FragmentShader shader;
  final ValueNotifier<double> time;
  final LivingInk w;

  @override
  void paint(Canvas canvas, Size size) {
    final m = w.mood;
    shader
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, time.value)
      ..setFloat(3, (w.seed % 9973) / 99.73)
      ..setFloat(4, w.energy)
      ..setFloat(5, m == null ? -1 : m[0])
      ..setFloat(6, m == null ? 0 : m[1])
      ..setFloat(7, m == null ? 0 : m[2])
      ..setFloat(8, m == null ? 0 : m[3])
      ..setFloat(9, w.paper ? 1 : 0)
      ..setFloat(10, w.ink)
      ..setFloat(11, w.splash)
      ..setFloat(12, w.hue * 6.2831853);
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_InkPainter old) => old.w != w || old.shader != shader;
}
