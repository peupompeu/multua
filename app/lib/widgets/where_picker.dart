import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../theme.dart';
import 'ui.dart';

/// Escolha de onde o Multua roda, só no Mac: tudo aqui ou tudo na nuvem.
/// Duas pílulas lado a lado; a escolhida fica branca.
class WherePicker extends StatelessWidget {
  const WherePicker({super.key, required this.value, required this.onChanged});
  final RunWhere value;
  final ValueChanged<RunWhere> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: MultuaColors.hairline),
      ),
      child: Row(
        children: [
          for (final (w, icon, label) in const [
            (RunWhere.mac, Icons.laptop_mac, 'Neste Mac'),
            (RunWhere.cloud, Icons.cloud_outlined, 'Na nuvem'),
          ])
            Expanded(
              child: Tap(
                onTap: w == value ? null : () => onChanged(w),
                child: AnimatedContainer(
                  duration: Motion.base,
                  curve: Motion.emphasized,
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(
                    color: w == value ? MultuaColors.white : null,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        icon,
                        size: 16,
                        color: w == value
                            ? MultuaColors.black
                            : MultuaColors.muted,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: w == value
                              ? MultuaColors.black
                              : MultuaColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Uma linha que explica a escolha atual.
  static String explain(RunWhere w) => w == RunWhere.mac
      ? 'Conversa, voz e transcrição rodam neste Mac. Nada sai do computador.'
      : 'Conversa, voz e transcrição rodam na GPU do Multua. Funciona igual no iPhone.';
}
