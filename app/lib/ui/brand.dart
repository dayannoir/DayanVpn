/// The DayanVPN design system.
///
/// DayanVPN is *the quiet shield*: a premium VPN that stays out of the way,
/// secure without shouting. The identity is built on a deep navy canvas,
/// electric blue and cyan for primary action and energy, and controlled
/// violet and teal as secondary accents. Gradients are intentional and
/// repeated — never decorative noise — so the whole product reads as one
/// coherent thing rather than a collection of unrelated screens.
///
/// Everything here is the single source of truth for color, type, spacing,
/// radius and elevation. Components should reference [Dayan] rather than
/// hard-coding hex values, so a future brand refinement touches one file.
library;

import 'package:material_ui/material_ui.dart';

import 'widgets.dart';

abstract final class Dayan {
  // ── Surfaces (the navy canvas) ──────────────────────────────────────────
  // Layered from the deepest background up through cards and borders.
  static const ink950 = Color(0xFF050912); // true black-navy, app void
  static const ink900 = Color(0xFF080E1F); // app background
  static const ink850 = Color(0xFF0C1428); // cards / surfaces
  static const ink800 = Color(0xFF121E3A); // elevated surfaces
  static const ink700 = Color(0xFF1B2A4D); // borders, dividers
  static const ink600 = Color(0xFF273A63); // strong borders, hover

  // ── Primary: electric blue + cyan ──────────────────────────────────────
  static const blue700 = Color(0xFF1E4FD6); // pressed
  static const blue600 = Color(0xFF2E6BFF); // primary action
  static const blue500 = Color(0xFF3D7BFF); // primary default
  static const blue400 = Color(0xFF5E92FF); // hover / soft
  static const cyan400 = Color(0xFF22D3EE); // accent glow
  static const cyan300 = Color(0xFF5BE4F5); // highlight

  // ── Secondary: controlled violet + teal ───────────────────────────────
  static const violet500 = Color(0xFF7C6CFF); // gradient partner
  static const violet400 = Color(0xFF9B8CFF);
  static const teal500 = Color(0xFF16C7A8); // success / connected
  static const teal400 = Color(0xFF2DD4BF);

  // ── Status (aligned to the brand, not generic red/green) ───────────────
  static const statusConnected = Color(0xFF16C7A8); // teal
  static const statusConnecting = Color(0xFFFFB547); // amber
  static const statusError = Color(0xFFFF5C7A); // rose
  static const statusIdle = Color(0xFF6E7BA8); // muted slate-blue

  // ── Text on the navy canvas ─────────────────────────────────────────────
  static const onInk = Color(0xFFF3F6FF); // primary text
  static const onInkMuted = Color(0xFF9BA6C9); // secondary
  static const onInkFaint = Color(0xFF5C6688); // hints / captions

  // ── Light canvas (rarely used, but consistent) ─────────────────────────
  static const paper = Color(0xFFF4F6FC);
  static const paperCard = Color(0xFFFFFFFF);
  static const onPaper = Color(0xFF0B1226);
  static const onPaperMuted = Color(0xFF5A6486);

  // ── Brand gradients (repeated, never random) ──────────────────────────
  static const gradBrand = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [blue600, violet500],
  );
  static const gradPrimary = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [blue600, cyan400],
  );
  static const gradConnected = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [teal500, cyan400],
  );
  static const gradSurface = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [ink850, ink900],
  );
  static const gradOnboarding = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [violet500, blue600, cyan400],
  );
}

/// Spacing on a 4pt grid. Use these tokens instead of magic numbers so
/// padding and gaps stay consistent across screens.
abstract final class DayanSpace {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 20.0;
  static const xxl = 24.0;
  static const xxxl = 32.0;
  static const x4xl = 40.0;
  static const x5xl = 48.0;
}

/// Corner geometry. Smaller values for controls, larger for cards and
/// hero surfaces; [pill] for capsules.
abstract final class DayanRadius {
  static const sm = 10.0;
  static const md = 16.0;
  static const lg = 20.0;
  static const xl = 28.0;
  static const pill = 999.0;
}

/// Elevation on a dark canvas is surface lightening plus a single soft
/// shadow — never heavy drop shadows that muddy the navy.
abstract final class DayanElevation {
  static const rest = 0.0;
  static const raised = 1.0;
  static const overlay = 3.0;

  static BoxShadow shadow(double elevation, [Color? color]) => BoxShadow(
        color: (color ?? Dayan.blue600).withValues(alpha: 0.35 * elevation),
        blurRadius: 18.0 * elevation,
        offset: const Offset(0, 6 * elevation),
      );
}

/// The DayanVPN theme. Builds a [ThemeData] for the given brightness and
/// resolved locale, reusing the bundled Inter / Vazirmatn fonts.
ThemeData dayanvpnTheme(Brightness brightness, Locale locale) {
  final dark = brightness == Brightness.dark;

  final scheme = ColorScheme.fromSeed(
    seedColor: Dayan.blue600,
    brightness: brightness,
  ).copyWith(
    // Surfaces follow the navy canvas, not the seeded scheme's defaults.
    surface: dark ? Dayan.ink900 : Dayan.paper,
    surfaceContainer: dark ? Dayan.ink850 : Dayan.paperCard,
    surfaceContainerHighest: dark ? Dayan.ink800 : Dayan.paperCard,
    onSurface: dark ? Dayan.onInk : Dayan.onPaper,
    onSurfaceVariant: dark ? Dayan.onInkMuted : Dayan.onPaperMuted,
    primary: Dayan.blue600,
    onPrimary: Colors.white,
    primaryContainer: dark ? Dayan.ink700 : Dayan.paperCard,
    onPrimaryContainer: dark ? Dayan.cyan300 : Dayan.onPaper,
    secondary: Dayan.violet500,
    onSecondary: Colors.white,
    tertiary: Dayan.cyan400,
    outline: dark ? Dayan.ink700 : const Color(0xFFD6DCE8),
    outlineVariant: dark ? Dayan.ink700 : const Color(0xFFE2E7F2),
    error: Dayan.statusError,
    onError: Colors.white,
  );

  final font = languageFont(locale.languageCode);

  final base = ThemeData(
    colorScheme: scheme,
    fontFamily: font,
    useMaterial3: true,
    scaffoldBackgroundColor: dark ? Dayan.ink900 : Dayan.paper,
    cardTheme: CardThemeData(
      elevation: DayanElevation.rest,
      color: dark ? Dayan.ink850 : Dayan.paperCard,
      surfaceTintColor: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(DayanRadius.md),
        side: BorderSide(
          color: (dark ? Dayan.ink700 : const Color(0xFFE2E7F2))
              .withValues(alpha: 0.5),
        ),
      ),
    ),
    appBarTheme: AppBarTheme(
      elevation: DayanElevation.rest,
      scrolledUnderElevation: DayanElevation.rest,
      centerTitle: true,
      titleTextStyle: TextStyle(
        fontFamily: font,
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: dark ? Dayan.onInk : Dayan.onPaper,
        letterSpacing: 0.2,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DayanRadius.lg),
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: DayanSpace.xl,
          vertical: DayanSpace.lg,
        ),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DayanRadius.lg),
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: DayanSpace.xl,
          vertical: DayanSpace.lg,
        ),
        side: BorderSide(
          color: dark ? Dayan.ink600 : const Color(0xFFD6DCE8),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(DayanRadius.md),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? Dayan.ink850 : Dayan.paperCard,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: DayanSpace.lg,
        vertical: DayanSpace.lg,
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DayanRadius.md),
        borderSide: BorderSide(
          color: (dark ? Dayan.ink600 : const Color(0xFFD6DCE8))
              .withValues(alpha: 0.6),
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DayanRadius.md),
        borderSide: BorderSide(
          color: (dark ? Dayan.ink600 : const Color(0xFFD6DCE8))
              .withValues(alpha: 0.6),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DayanRadius.md),
        borderSide: const BorderSide(color: Dayan.blue500, width: 1.5),
      ),
    ),
    switchTheme: SwitchThemeData(
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return Dayan.blue600;
        return dark ? Dayan.ink700 : const Color(0xFFD6DCE8);
      }),
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return Colors.white;
        return dark ? Dayan.onInkMuted : Dayan.onPaperMuted;
      }),
    ),
  );

  return base.copyWith(
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: dark ? Dayan.ink900 : Dayan.paper,
      surfaceTintColor: Colors.transparent,
      selectedLabelTextStyle: base.textTheme.labelLarge!.copyWith(
        fontSize: 15.5,
        fontWeight: FontWeight.w700,
        color: scheme.onSecondaryContainer,
      ),
      unselectedLabelTextStyle: base.textTheme.labelLarge!.copyWith(
        fontSize: 15.5,
        fontWeight: FontWeight.w600,
        color: scheme.onSurfaceVariant,
      ),
      selectedIconTheme: const IconThemeData(size: 24, color: Dayan.cyan300),
      unselectedIconTheme: IconThemeData(
        size: 24,
        color: scheme.onSurfaceVariant,
      ),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: Dayan.cyan300,
      unselectedLabelColor: dark ? Dayan.onInkMuted : Dayan.onPaperMuted,
      indicatorSize: TabBarIndicatorSize.label,
      dividerColor: dark ? Dayan.ink700 : const Color(0xFFE2E7F2),
    ),
  );
}
