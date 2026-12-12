import 'package:material_ui/material_ui.dart';

/// Linguagem visual do Multua: fundo preto, tudo em branco e cinzas,
/// linhas finas (hairline), formas brancas arredondadas e tipografia limpa.
/// Sem cor de destaque: o contraste preto/branco é o destaque.
class MultuaColors {
  static const black = Color(0xFF000000);
  static const surface = Color(0xFF0B0B0C);
  static const surfaceHigh = Color(0xFF161618);
  static const white = Color(0xFFFFFFFF);
  static const hairline = Color(0x33FFFFFF); // 20% branco
  static const muted = Color(0x99FFFFFF); // 60% branco
  static const faint = Color(0x14FFFFFF); // 8% branco: trilhos e fundos sutis
  static const dim = Color(0x59FFFFFF); // 35% branco: texto terciário
  static const error = Color(0xFFFF6B6B);
}

/// Ritmo das animações: entradas rápidas e suaves, nada elástico.
class Motion {
  static const quick = Duration(milliseconds: 180);
  static const base = Duration(milliseconds: 320);
  static const slow = Duration(milliseconds: 640);
  static const enter = Curves.easeOutCubic;
  static const exit = Curves.easeInCubic;
  static const emphasized = Cubic(0.2, 0, 0, 1);
}

/// Escala tipográfica com hierarquia clara: rótulo (eyebrow), título de página,
/// título de seção, corpo e números grandes.
class MultuaType {
  static const eyebrow = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w600,
    letterSpacing: 1.8,
    color: MultuaColors.dim,
  );
  static const pageTitle = TextStyle(
    fontSize: 40,
    height: 1.05,
    fontWeight: FontWeight.w700,
    letterSpacing: -1.6,
    color: MultuaColors.white,
  );
  static const sectionTitle = TextStyle(
    fontSize: 17,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.2,
    color: MultuaColors.white,
  );
  static const lead = TextStyle(
    fontSize: 15,
    height: 1.45,
    color: MultuaColors.muted,
  );
  static const number = TextStyle(
    fontSize: 34,
    fontWeight: FontWeight.w600,
    letterSpacing: -1.2,
    fontFeatures: [FontFeature.tabularFigures()],
    color: MultuaColors.white,
  );
}

ThemeData buildMultuaTheme() {
  const scheme = ColorScheme.dark(
    primary: MultuaColors.white,
    onPrimary: MultuaColors.black,
    secondary: MultuaColors.white,
    onSecondary: MultuaColors.black,
    surface: MultuaColors.black,
    onSurface: MultuaColors.white,
    surfaceContainerHighest: MultuaColors.surfaceHigh,
    primaryContainer: MultuaColors.white,
    onPrimaryContainer: MultuaColors.black,
    outline: MultuaColors.hairline,
    error: MultuaColors.error,
  );
  const hairline = BorderSide(color: MultuaColors.hairline, width: 1);
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    brightness: Brightness.dark,
  );
  final text = base.textTheme.apply(
    bodyColor: MultuaColors.white,
    displayColor: MultuaColors.white,
  );

  return base.copyWith(
    scaffoldBackgroundColor: MultuaColors.black,
    textTheme: text.copyWith(
      displaySmall: text.displaySmall?.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: -1.2,
      ),
      headlineSmall: text.headlineSmall?.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: -0.5,
      ),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
      bodySmall: text.bodySmall?.copyWith(color: MultuaColors.muted),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: MultuaColors.black,
      foregroundColor: MultuaColors.white,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      shape: Border(bottom: hairline),
    ),
    cardTheme: const CardThemeData(
      color: MultuaColors.surface,
      elevation: 0,
      margin: EdgeInsets.symmetric(vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(20)),
        side: hairline,
      ),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: MultuaColors.black,
      labelStyle: TextStyle(color: MultuaColors.muted),
      hintStyle: TextStyle(color: MultuaColors.muted),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(14)),
        borderSide: hairline,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(14)),
        borderSide: hairline,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(14)),
        borderSide: BorderSide(color: MultuaColors.white, width: 1),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: MultuaColors.white,
        foregroundColor: MultuaColors.black,
        disabledBackgroundColor: MultuaColors.hairline,
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: MultuaColors.white,
        side: hairline,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: MultuaColors.muted),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: MultuaColors.black,
      indicatorColor: MultuaColors.white,
      surfaceTintColor: Colors.transparent,
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          color: s.contains(WidgetState.selected)
              ? MultuaColors.black
              : MultuaColors.muted,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontSize: 12,
          color: s.contains(WidgetState.selected)
              ? MultuaColors.white
              : MultuaColors.muted,
        ),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? MultuaColors.black
            : MultuaColors.muted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? MultuaColors.white
            : MultuaColors.surfaceHigh,
      ),
      trackOutlineColor: const WidgetStatePropertyAll(MultuaColors.hairline),
    ),
    chipTheme: const ChipThemeData(
      backgroundColor: MultuaColors.black,
      side: hairline,
      labelStyle: TextStyle(color: MultuaColors.muted, fontSize: 12),
      shape: StadiumBorder(),
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: MultuaColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(24)),
        side: hairline,
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: MultuaColors.hairline,
      thickness: 1,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: MultuaColors.white,
    ),
  );
}
