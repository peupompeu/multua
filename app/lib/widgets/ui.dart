import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'ink_blot.dart';

/// Rótulo pequeno em caixa alta acima dos títulos.
class Eyebrow extends StatelessWidget {
  const Eyebrow(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) =>
      Text(text.toUpperCase(), style: MultuaType.eyebrow);
}

/// Cabeçalho de página: rótulo, título grande, subtítulo e ações à direita.
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.eyebrow,
    required this.title,
    this.lead,
    this.trailing,
  });
  final String eyebrow;
  final String title;
  final String? lead;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Reveal(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Eyebrow(eyebrow),
                const SizedBox(height: 10),
                Text(title, style: MultuaType.pageTitle),
                if (lead != null) ...[
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Text(lead!, style: MultuaType.lead),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 16), trailing!],
        ],
      ),
    );
  }
}

/// Página rolável com largura máxima e respiro consistente.
class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.children, this.maxWidth = 1080});
  final List<Widget> children;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width > 760;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        wide ? 48 : 20,
        wide ? 44 : 24,
        wide ? 48 : 20,
        48,
      ),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    );
  }
}

/// Bloco com borda fina. Com [title], ganha cabeçalho separado por uma linha.
class Panel extends StatelessWidget {
  const Panel({
    super.key,
    required this.child,
    this.title,
    this.eyebrow,
    this.action,
    this.padding = const EdgeInsets.all(20),
    this.highlight = false,
  });
  final Widget child;
  final String? title;
  final String? eyebrow;
  final Widget? action;
  final EdgeInsets padding;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: Motion.base,
      curve: Motion.enter,
      decoration: BoxDecoration(
        color: highlight ? MultuaColors.white : MultuaColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: highlight ? MultuaColors.white : MultuaColors.hairline,
        ),
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(
          color: highlight ? MultuaColors.black : MultuaColors.white,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title != null)
              Container(
                padding: const EdgeInsets.fromLTRB(20, 16, 14, 14),
                decoration: const BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: MultuaColors.hairline),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (eyebrow != null) ...[
                            Eyebrow(eyebrow!),
                            const SizedBox(height: 4),
                          ],
                          Text(title!, style: MultuaType.sectionTitle),
                        ],
                      ),
                    ),
                    ?action,
                  ],
                ),
              ),
            Padding(padding: padding, child: child),
          ],
        ),
      ),
    );
  }
}

/// Número grande que conta até o valor ao aparecer.
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.label,
    required this.value,
    this.caption,
    this.onTap,
  });
  final String label;
  final int value;
  final String? caption;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tap(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: MultuaColors.hairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Eyebrow(label),
            const SizedBox(height: 14),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: value.toDouble()),
              duration: Motion.slow,
              curve: Motion.enter,
              builder: (_, v, _) =>
                  Text('${v.round()}', style: MultuaType.number),
            ),
            if (caption != null) ...[
              const SizedBox(height: 4),
              Text(
                caption!,
                style: const TextStyle(color: MultuaColors.dim, fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Área clicável com leve resposta ao passar o mouse e ao pressionar.
class Tap extends StatefulWidget {
  const Tap({super.key, required this.child, this.onTap});
  final Widget child;
  final VoidCallback? onTap;
  @override
  State<Tap> createState() => _TapState();
}

class _TapState extends State<Tap> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    if (widget.onTap == null) return widget.child;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _down ? 0.98 : 1,
          duration: Motion.quick,
          child: AnimatedSlide(
            offset: Offset(0, _hover ? -0.01 : 0),
            duration: Motion.quick,
            curve: Motion.enter,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Entrada suave (sobe e aparece). [index] escalona listas.
class Reveal extends StatelessWidget {
  const Reveal({super.key, required this.child, this.index = 0});
  final Widget child;
  final int index;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Motion.slow + Duration(milliseconds: 60 * index.clamp(0, 8)),
      curve: Interval(
        (0.08 * index.clamp(0, 8)) / (1 + 0.08 * index.clamp(0, 8)),
        1,
        curve: Motion.enter,
      ),
      builder: (_, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(
          offset: Offset(0, (1 - v) * 14),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// Ponto de status; [live] faz o ponto pulsar.
class StatusDot extends StatefulWidget {
  const StatusDot({super.key, this.on = true, this.live = false});
  final bool on;
  final bool live;
  @override
  State<StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<StatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void initState() {
    super.initState();
    if (widget.live) _c.repeat();
  }

  @override
  void didUpdateWidget(StatusDot old) {
    super.didUpdateWidget(old);
    if (widget.live && !_c.isAnimating) _c.repeat();
    if (!widget.live) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 14,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, _) => Stack(
          alignment: Alignment.center,
          children: [
            if (widget.live)
              Container(
                width: 6 + 8 * _c.value,
                height: 6 + 8 * _c.value,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: MultuaColors.white.withValues(alpha: 1 - _c.value),
                  ),
                ),
              ),
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.on ? MultuaColors.white : Colors.transparent,
                border: Border.all(color: MultuaColors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Etiqueta de status: sólida (destaque) ou com contorno.
class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.solid = false, this.icon});
  final String text;
  final bool solid;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: Motion.base,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: solid ? MultuaColors.white : Colors.transparent,
        borderRadius: BorderRadius.circular(99),
        border: Border.all(
          color: solid ? MultuaColors.white : MultuaColors.hairline,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(
              icon,
              size: 13,
              color: solid ? MultuaColors.black : MultuaColors.muted,
            ),
            const SizedBox(width: 5),
          ],
          Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: solid ? MultuaColors.black : MultuaColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}

/// Passo de uma jornada: número, título, descrição e estado.
class StepRow extends StatelessWidget {
  const StepRow({
    super.key,
    required this.n,
    required this.title,
    required this.detail,
    required this.done,
    this.current = false,
    this.onTap,
    this.last = false,
  });
  final int n;
  final String title;
  final String detail;
  final bool done;
  final bool current;
  final bool last;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tap(
      onTap: onTap,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Column(
              children: [
                AnimatedContainer(
                  duration: Motion.base,
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: done ? MultuaColors.white : Colors.transparent,
                    border: Border.all(
                      color: done || current
                          ? MultuaColors.white
                          : MultuaColors.hairline,
                    ),
                  ),
                  child: done
                      ? const Icon(
                          Icons.check,
                          size: 15,
                          color: MultuaColors.black,
                        )
                      : Text(
                          '$n',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: current
                                ? MultuaColors.white
                                : MultuaColors.dim,
                          ),
                        ),
                ),
                if (!last)
                  Expanded(
                    child: Container(
                      width: 1,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      color: done ? MultuaColors.muted : MultuaColors.hairline,
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: last ? 0 : 18, top: 3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: done ? MultuaColors.muted : MultuaColors.white,
                        decoration: done ? TextDecoration.lineThrough : null,
                        decorationColor: MultuaColors.dim,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      style: const TextStyle(
                        color: MultuaColors.dim,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (current && onTap != null)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Icon(
                  Icons.arrow_forward,
                  size: 16,
                  color: MultuaColors.white,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Estado vazio com uma mancha em contorno e uma frase, sem ícones genéricos.
class EmptyNote extends StatelessWidget {
  const EmptyNote({super.key, required this.title, this.detail, this.action});
  final String title;
  final String? detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36),
      child: Column(
        children: [
          // Uma mancha em contorno: cada estado vazio tem a sua.
          InkBlot(
            seed: blotSeed(title),
            size: 56,
            outline: true,
            color: MultuaColors.muted,
          ),
          const SizedBox(height: 16),
          Text(
            title,
            style: MultuaType.sectionTitle,
            textAlign: TextAlign.center,
          ),
          if (detail != null) ...[
            const SizedBox(height: 6),
            Text(
              detail!,
              style: const TextStyle(color: MultuaColors.dim),
              textAlign: TextAlign.center,
            ),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    );
  }
}

/// Grade responsiva simples: [min] é a largura mínima de cada célula.
class ResponsiveGrid extends StatelessWidget {
  const ResponsiveGrid({
    super.key,
    required this.children,
    this.min = 220,
    this.gap = 12,
  });
  final List<Widget> children;
  final double min;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final cols = (c.maxWidth / (min + gap)).floor().clamp(1, 6);
        final w = (c.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final child in children) SizedBox(width: w, child: child),
          ],
        );
      },
    );
  }
}

void toast(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text, style: const TextStyle(color: MultuaColors.black)),
        backgroundColor: MultuaColors.white,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        width: 420,
      ),
    );
}

/// "1 resposta", "2 respostas".
String plural(int n, String one, [String? many]) =>
    '$n ${n == 1 ? one : (many ?? '${one}s')}';
