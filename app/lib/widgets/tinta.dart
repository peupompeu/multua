import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Tinta viva: a mancha de Rorschach da Multua, pintada em tempo real por um
/// shader (shaders/tinta.frag).
///
/// Três famílias de elementos, tiradas das referências do Pedro, convivem na
/// mesma dobra e se revezam devagar:
///  - aquarela: lavagens translúcidas com borda de maré, refluxos e franja,
///    faixas ocre, banda em lente, leques de linhas, folhas de tracinhos,
///    gotas e respingo;
///  - papel: cacos recortados (lisos, de bolinhas, listrados, pintados) num
///    caleidoscópio de 6 ou 8 espelhos;
///  - nanquim: raios e laços finos, pirulitos que crescem, pérolas de tinta e
///    uma teia fractal que se abre quando o clone pensa.
///
/// Cada semente escolhe um [TintaStyle] (uma personalidade por referência) e
/// uma forma própria. O tempo é um relógio único do app: a tinta não recomeça
/// ao trocar de tela.

/// Personalidades, uma por referência.
enum TintaStyle { ambar, rosa, roxo, rubro, cinza, azul, nanquim }

class TintaPalette {
  const TintaPalette(this.a, this.b, this.c, this.d, {this.mix = (1, 1, 1)});

  /// Pigmento principal, segundo pigmento, acento e o frio do papel.
  final Color a, b, c, d;

  /// Quanto de aquarela, papel e nanquim essa personalidade puxa.
  final (double, double, double) mix;

  static const _styles = <TintaStyle, TintaPalette>{
    // A mandala amarela: ocre, rosa, laranja queimado e um azul de contraponto.
    TintaStyle.ambar: TintaPalette(
      Color(0xFFF2A833),
      Color(0xFFE65C85),
      Color(0xFFEB662E),
      Color(0xFF3866F0),
    ),
    // A mancha rosa e azul.
    TintaStyle.rosa: TintaPalette(
      Color(0xFFF25C8F),
      Color(0xFF476BF2),
      Color(0xFFC740A0),
      Color(0xFF3866F0),
      mix: (1, 0.7, 0.8),
    ),
    // A mancha roxa de bordas em pena.
    TintaStyle.roxo: TintaPalette(
      Color(0xFF9E52F2),
      Color(0xFFF58573),
      Color(0xFFDB47CC),
      Color(0xFF4D4DEB),
      mix: (1, 0.6, 0.8),
    ),
    // O caleidoscópio vermelho e laranja.
    TintaStyle.rubro: TintaPalette(
      Color(0xFFDB3338),
      Color(0xFFF28C33),
      Color(0xFFF2BF99),
      Color(0xFF599EF2),
      mix: (1, 0.8, 1),
    ),
    // A mancha cinza de nanquim aguado.
    TintaStyle.cinza: TintaPalette(
      Color(0xFFD9D9D4),
      Color(0xFF99A0AD),
      Color(0xFFF2F2EB),
      Color(0xFF5980CC),
      mix: (1, 0.45, 1),
    ),
    // A colagem azul.
    TintaStyle.azul: TintaPalette(
      Color(0xFF4080F2),
      Color(0xFF33A6B8),
      Color(0xFF6659E0),
      Color(0xFF3866F0),
      mix: (0.8, 1.25, 0.8),
    ),
    // O preto e branco de linhas.
    TintaStyle.nanquim: TintaPalette(
      Color(0xFFE6E3DB),
      Color(0xFFB8B8BF),
      Color(0xFFF2A833),
      Color(0xFF5980CC),
      mix: (0.6, 0.5, 1.3),
    ),
  };

  static TintaPalette of(TintaStyle s) => _styles[s]!;

  /// A personalidade de uma semente.
  static TintaStyle styleOf(int seed) =>
      TintaStyle.values[seed.abs() % TintaStyle.values.length];
}

/// Tudo o que o shader precisa para um quadro.
@immutable
class TintaLook {
  const TintaLook({
    this.seed = Tinta.brandSeed,
    this.style,
    this.aquarela = 1,
    this.papel = 1,
    this.nanquim = 1,
    this.energy = 0.25,
    this.zoom = 1.5,
    this.fold = 0,
    this.ghost = 0,
    this.spread = 0,
    this.opacity = 1,
    this.disc = false,
    this.ornament = 1,
  });

  final int seed;

  /// Sem estilo, vale o da semente.
  final TintaStyle? style;
  final double aquarela, papel, nanquim;

  /// 0 parado, 1 pensando: agita a tinta e abre a teia.
  final double energy;

  /// Quanto do campo cabe no lado menor. 1.0 enquadra o miolo; 1.5 a mancha
  /// com os elementos em volta; acima disso sobra respiro.
  final double zoom;

  /// 0 só o espelho de Rorschach, 1 caleidoscópio aberto.
  final double fold;

  /// 1 = só o contorno (clone sem treino).
  final double ghost;

  /// 1 = ondas de tinta se espalhando (aprendendo).
  final double spread;
  final double opacity;

  /// Some suavemente fora de um disco (para a presença).
  final bool disc;

  /// 0 = só a mancha; 1 = com a mandala em volta (faixas, lente, leques,
  /// folhas de tracinhos).
  final double ornament;

  /// Preenche os uniformes do shader, na ordem do .frag.
  void apply(ui.FragmentShader sh, Size size, double time) {
    final st = style ?? TintaPalette.styleOf(seed);
    final p = TintaPalette.of(st);
    var i = 0;
    void f(double v) => sh.setFloat(i++, v);
    void c(Color k) {
      f(k.r);
      f(k.g);
      f(k.b);
    }

    f(size.width);
    f(size.height);
    f(time);
    f((seed % 9973).toDouble());
    f(aquarela * p.mix.$1);
    f(papel * p.mix.$2);
    f(nanquim * p.mix.$3);
    f(energy);
    f(zoom);
    f(fold);
    f(ghost);
    f(spread);
    f(opacity);
    f(disc ? 1 : 0);
    f(ornament);
    c(p.a);
    c(p.b);
    c(p.c);
    c(p.d);
  }

  @override
  bool operator ==(Object other) =>
      other is TintaLook &&
      other.seed == seed &&
      other.style == style &&
      other.aquarela == aquarela &&
      other.papel == papel &&
      other.nanquim == nanquim &&
      other.energy == energy &&
      other.zoom == zoom &&
      other.fold == fold &&
      other.ghost == ghost &&
      other.spread == spread &&
      other.opacity == opacity &&
      other.disc == disc &&
      other.ornament == ornament;

  @override
  int get hashCode => Object.hash(
    seed,
    style,
    aquarela,
    papel,
    nanquim,
    energy,
    zoom,
    fold,
    ghost,
    spread,
    opacity,
    disc,
    ornament,
  );
}

/// Carrega o shader uma vez para o app todo.
class TintaProgram {
  static ui.FragmentProgram? program;
  static Future<ui.FragmentProgram?>? _loading;

  static Future<ui.FragmentProgram?> load() => _loading ??= () async {
    try {
      return program = await ui.FragmentProgram.fromAsset('shaders/tinta.frag');
    } catch (_) {
      // Sem suporte a shader (ou asset ausente): quem usa mostra o reserva.
      return null;
    }
  }();
}

/// Pinta um quadro da tinta num canvas. [pixelRatio] menor que o da tela
/// pinta numa imagem menor e amplia: a tinta é macia, então fundos de tela
/// cheia ficam bem com 1.0 e custam uma fração dos pixels.
void paintTinta(
  Canvas canvas,
  Size size,
  ui.FragmentShader shader,
  TintaLook look,
  double time, {
  double? pixelRatio,
}) {
  if (size.isEmpty) return;
  look.apply(shader, size, time);
  final rect = Offset.zero & size;
  final paint = Paint()..shader = shader;
  if (pixelRatio == null) {
    canvas.drawRect(rect, paint);
    return;
  }
  final w = (size.width * pixelRatio).ceil();
  final h = (size.height * pixelRatio).ceil();
  final rec = ui.PictureRecorder();
  Canvas(rec)
    ..scale(pixelRatio)
    ..drawRect(rect, paint);
  final pic = rec.endRecording();
  final img = pic.toImageSync(w, h);
  pic.dispose();
  canvas.drawImageRect(
    img,
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    rect,
    Paint()..filterQuality = FilterQuality.medium,
  );
  img.dispose();
}

/// A tinta viva como widget. Ocupa [size] (quadrado) ou o espaço que receber.
class Tinta extends StatefulWidget {
  const Tinta({
    super.key,
    this.look = const TintaLook(),
    this.size,
    this.pixelRatio,
    this.fps = 60,
    this.fallback,
  });

  /// A mancha da marca (login, ícone, galeria).
  static const brandSeed = 14;

  /// A marca: o miolo em aquarela com um pouco de nanquim, como no ícone.
  static const markLook = TintaLook(
    style: TintaStyle.ambar,
    zoom: 0.92,
    papel: 0,
    nanquim: 0.45,
    ornament: 0,
    disc: true,
  );

  /// Fundo de tela cheia atrás de formulários: discreto e largo.
  static const backdropLook = TintaLook(
    style: TintaStyle.ambar,
    zoom: 1.2,
    papel: 0.6,
    opacity: 0.5,
  );

  /// Relógio único: a tinta segue de onde estava em qualquer tela.
  static final Stopwatch _clock = Stopwatch()..start();
  static double get now => debugTime ?? _clock.elapsedMicroseconds / 1e6;

  /// Congela o relógio (testes e prévias).
  @visibleForTesting
  static double? debugTime;

  final TintaLook look;
  final double? size;

  /// Nulo pinta direto na resolução da tela (bom para tamanhos pequenos).
  final double? pixelRatio;

  /// Fundos podem rodar a 30 quadros para poupar bateria.
  final int fps;

  /// O que mostrar enquanto o shader não carrega (ou se não houver suporte).
  final Widget? fallback;

  @override
  State<Tinta> createState() => _TintaState();
}

class _TintaState extends State<Tinta> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _frame = ValueNotifier<double>(Tinta.now);
  ui.FragmentShader? _shader;
  Duration _last = Duration.zero;
  Duration _lastPaint = Duration.zero;
  double _extra = 0;

  // Valores suavizados: trocar de estado não dá salto.
  late double _energy = widget.look.energy;
  late double _fold = widget.look.fold;
  late double _ghost = widget.look.ghost;
  late double _spread = widget.look.spread;
  late double _opacity = widget.look.opacity;

  @override
  void initState() {
    super.initState();
    final p = TintaProgram.program;
    if (p != null) {
      _shader = p.fragmentShader();
    } else {
      TintaProgram.load().then((p) {
        if (!mounted || p == null) return;
        setState(() => _shader = p.fragmentShader());
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Com "reduzir movimento" ligado, a tinta fica num quadro só.
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still && _ticker.isActive) _ticker.stop();
    if (!still && !_ticker.isActive) {
      _last = Duration.zero;
      _lastPaint = Duration.zero;
      _ticker.start();
    }
  }

  @override
  void didUpdateWidget(Tinta old) {
    super.didUpdateWidget(old);
    // Sem animação, o estado novo entra de uma vez.
    if (!_ticker.isActive) {
      final l = widget.look;
      _energy = l.energy;
      _fold = l.fold;
      _ghost = l.ghost;
      _spread = l.spread;
      _opacity = l.opacity;
    }
  }

  void _tick(Duration now) {
    final dt = ((now - _last).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _last = now;
    final l = widget.look;
    final k = (dt * 2.6).clamp(0.0, 1.0);
    _energy += (l.energy - _energy) * k;
    _fold += (l.fold - _fold) * k;
    _ghost += (l.ghost - _ghost) * k;
    _spread += (l.spread - _spread) * k;
    _opacity += (l.opacity - _opacity) * k;
    // Pensando, o tempo desta mancha corre mais depressa.
    _extra += dt * 1.6 * (_energy - 0.25).clamp(0.0, 1.0);
    if ((now - _lastPaint).inMicroseconds >= 1e6 / widget.fps - 2000) {
      _lastPaint = now;
      _frame.value = Tinta.now + _extra;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    _shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sh = _shader;
    final Widget child = sh == null
        ? (widget.fallback ?? const SizedBox.expand())
        : CustomPaint(
            painter: _TintaPainter(this, sh, _frame),
            child: const SizedBox.expand(),
          );
    final s = widget.size;
    return RepaintBoundary(
      child: s == null ? child : SizedBox.square(dimension: s, child: child),
    );
  }
}

class _TintaPainter extends CustomPainter {
  _TintaPainter(this.state, this.shader, this.frame) : super(repaint: frame);
  final _TintaState state;
  final ui.FragmentShader shader;
  final ValueNotifier<double> frame;

  @override
  void paint(Canvas canvas, Size size) {
    final l = state.widget.look;
    final look = TintaLook(
      seed: l.seed,
      style: l.style,
      aquarela: l.aquarela,
      papel: l.papel,
      nanquim: l.nanquim,
      zoom: l.zoom,
      disc: l.disc,
      ornament: l.ornament,
      energy: state._energy,
      fold: state._fold,
      ghost: state._ghost,
      spread: state._spread,
      opacity: state._opacity,
    );
    paintTinta(
      canvas,
      size,
      shader,
      look,
      frame.value,
      pixelRatio: state.widget.pixelRatio,
    );
  }

  @override
  bool shouldRepaint(_TintaPainter old) => true;
}
