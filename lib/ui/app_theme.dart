import 'package:flutter/material.dart';

import 'tokens.dart';

/// Colour families of the status tokens. Several statuses share one family:
/// idle, offline and low risk are all [neutral]; failure and high risk are
/// both [failed].
enum StatusTone { waiting, running, completed, failed, verify, neutral }

/// One status family: [main] for dots, spinners and icons, [soft] behind a
/// tag's text, [text] for that text.
@immutable
class StatusColors {
  const StatusColors({
    required this.main,
    required this.soft,
    required this.text,
  });
  final Color main, soft, text;

  static StatusColors lerp(StatusColors a, StatusColors b, double t) =>
      StatusColors(
        main: Color.lerp(a.main, b.main, t)!,
        soft: Color.lerp(a.soft, b.soft, t)!,
        text: Color.lerp(a.text, b.text, t)!,
      );

  @override
  bool operator ==(Object other) =>
      other is StatusColors &&
      other.main == main &&
      other.soft == soft &&
      other.text == text;

  @override
  int get hashCode => Object.hash(main, soft, text);
}

/// Colour tokens of the redesign (`docs/UI_DIRECTION.md`). Colour expresses
/// status and risk only; navigation, buttons and lists stay black, white and
/// grey. App sheets use the solid surface tokens. Native glass uses the
/// platform appearance.
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.background,
    required this.surface,
    required this.surface2,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.separator,
    required this.prominent,
    required this.onProminent,
    required this.waiting,
    required this.running,
    required this.completed,
    required this.failed,
    required this.verify,
    required this.neutral,
    required this.accentPurple,
  });

  /// Page background. Light mode is a grouped grey, not white.
  final Color background;

  /// Cards and grouped lists.
  final Color surface;

  /// Secondary fill inside a card: command boxes, options, inset fields.
  final Color surface2;

  final Color textPrimary, textSecondary, textTertiary, separator;

  /// Solid primary button and its label.
  final Color prominent, onProminent;

  final StatusColors waiting, running, completed, failed, verify, neutral;

  /// Decorative purple for non-status accents such as media attachment icons
  /// and distinguishing concurrent subagents. Never used for status semantics.
  final Color accentPurple;

  static const light = AppColors(
    background: Color(0xfff2f2f5),
    surface: Color(0xffffffff),
    surface2: Color(0xfff2f2f5),
    textPrimary: Color(0xff0b0b0c),
    textSecondary: Color(0xff58585f),
    textTertiary: Color(0xff696970),
    separator: Color(0xffe5e5ea),
    prominent: Color(0xff0b0b0c),
    onProminent: Color(0xffffffff),
    waiting: StatusColors(
      main: Color(0xffd97706),
      soft: Color(0xfffef3c7),
      text: Color(0xff92400e),
    ),
    running: StatusColors(
      main: Color(0xff2563eb),
      soft: Color(0xffdbeafe),
      text: Color(0xff1d4ed8),
    ),
    completed: StatusColors(
      main: Color(0xff16a34a),
      soft: Color(0xffdcfce7),
      text: Color(0xff15803d),
    ),
    failed: StatusColors(
      main: Color(0xffdc2626),
      soft: Color(0xfffee2e2),
      text: Color(0xffb91c1c),
    ),
    verify: StatusColors(
      main: Color(0xffd97706),
      soft: Color(0xfffef3c7),
      text: Color(0xff92400e),
    ),
    neutral: StatusColors(
      main: Color(0xff8e8e93),
      soft: Color(0xffe9e9ec),
      text: Color(0xff636366),
    ),
    accentPurple: Color(0xff7c3aed),
  );

  // Dark soft fills are the main colour at 16% (neutral 20%) over the card.
  static const dark = AppColors(
    background: Color(0xff000000),
    surface: Color(0xff1c1c1e),
    surface2: Color(0xff2c2c2e),
    textPrimary: Color(0xfff5f5f7),
    textSecondary: Color(0xffaeaeb6),
    textTertiary: Color(0xff9898a0),
    separator: Color(0xff38383a),
    prominent: Color(0xfff5f5f7),
    onProminent: Color(0xff0b0b0c),
    waiting: StatusColors(
      main: Color(0xfffbbf24),
      soft: Color(0x29fbbf24),
      text: Color(0xfffcd34d),
    ),
    running: StatusColors(
      main: Color(0xff60a5fa),
      soft: Color(0x2960a5fa),
      text: Color(0xff93c5fd),
    ),
    completed: StatusColors(
      main: Color(0xff4ade80),
      soft: Color(0x294ade80),
      text: Color(0xff86efac),
    ),
    failed: StatusColors(
      main: Color(0xfff87171),
      soft: Color(0x29f87171),
      text: Color(0xfffca5a5),
    ),
    verify: StatusColors(
      main: Color(0xfffbbf24),
      soft: Color(0x29fbbf24),
      text: Color(0xfffcd34d),
    ),
    neutral: StatusColors(
      main: Color(0xff8e8e93),
      soft: Color(0x338e8e93),
      text: Color(0xffaeaeb2),
    ),
    accentPurple: Color(0xffa78bfa),
  );

  /// The tokens of the current theme. Falls back to the built-in values by
  /// brightness, so components also render under a plain `ThemeData`.
  static AppColors of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppColors>() ??
        (theme.brightness == Brightness.dark ? dark : light);
  }

  StatusColors status(StatusTone tone) => switch (tone) {
    StatusTone.waiting => waiting,
    StatusTone.running => running,
    StatusTone.completed => completed,
    StatusTone.failed => failed,
    // An unconfirmed outcome reads amber on every client (U151, ruling 4);
    // the purple family is only an identity colour now.
    StatusTone.verify => waiting,
    StatusTone.neutral => neutral,
  };

  @override
  AppColors copyWith({
    Color? background,
    Color? surface,
    Color? surface2,
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
    Color? separator,
    Color? prominent,
    Color? onProminent,
    StatusColors? waiting,
    StatusColors? running,
    StatusColors? completed,
    StatusColors? failed,
    StatusColors? verify,
    StatusColors? neutral,
    Color? accentPurple,
  }) => AppColors(
    background: background ?? this.background,
    surface: surface ?? this.surface,
    surface2: surface2 ?? this.surface2,
    textPrimary: textPrimary ?? this.textPrimary,
    textSecondary: textSecondary ?? this.textSecondary,
    textTertiary: textTertiary ?? this.textTertiary,
    separator: separator ?? this.separator,
    prominent: prominent ?? this.prominent,
    onProminent: onProminent ?? this.onProminent,
    waiting: waiting ?? this.waiting,
    running: running ?? this.running,
    completed: completed ?? this.completed,
    failed: failed ?? this.failed,
    verify: verify ?? this.verify,
    neutral: neutral ?? this.neutral,
    accentPurple: accentPurple ?? this.accentPurple,
  );

  @override
  AppColors lerp(covariant AppColors? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      background: c(background, other.background),
      surface: c(surface, other.surface),
      surface2: c(surface2, other.surface2),
      textPrimary: c(textPrimary, other.textPrimary),
      textSecondary: c(textSecondary, other.textSecondary),
      textTertiary: c(textTertiary, other.textTertiary),
      separator: c(separator, other.separator),
      prominent: c(prominent, other.prominent),
      onProminent: c(onProminent, other.onProminent),
      waiting: StatusColors.lerp(waiting, other.waiting, t),
      running: StatusColors.lerp(running, other.running, t),
      completed: StatusColors.lerp(completed, other.completed, t),
      failed: StatusColors.lerp(failed, other.failed, t),
      verify: StatusColors.lerp(verify, other.verify, t),
      neutral: StatusColors.lerp(neutral, other.neutral, t),
      accentPurple: c(accentPurple, other.accentPurple),
    );
  }
}

/// Builds the app theme from [AppColors]. Components that Material still
/// draws (text fields, buttons, chips, snack bars) are styled here so they
/// match the glass components instead of each screen restyling them.
ThemeData buildAppTheme(Brightness brightness, {bool opaque = false}) {
  final dark = brightness == Brightness.dark;
  final palette = dark ? AppColors.dark : AppColors.light;
  StatusColors onSolid(StatusColors status) => StatusColors(
    main: status.main,
    soft: Color.alphaBlend(status.soft, palette.surface),
    text: status.text,
  );
  final tokens = opaque && dark
      ? palette.copyWith(
          waiting: onSolid(palette.waiting),
          running: onSolid(palette.running),
          completed: onSolid(palette.completed),
          failed: onSolid(palette.failed),
          verify: onSolid(palette.verify),
          neutral: onSolid(palette.neutral),
        )
      : palette;
  final foreground = tokens.textPrimary;
  // The glass package derives its fallback and native materials from
  // `surface`, so it keeps the plain tone of each mode and the glass looks as
  // before. Pages sit on `tokens.background`; cards use `tokens.surface`.
  final plain = dark ? Colors.black : Colors.white;
  // Fills that sit directly on the page are raised: white on the light grey
  // background, one step lighter than black in dark mode. Fills inside cards
  // use `tokens.surface2` explicitly.
  final raised = dark ? tokens.surface : Colors.white;
  final raisedHigh = dark ? tokens.surface2 : Colors.white;
  // Neutral steps between the tokens for the roles Material reads: progress
  // tracks, selected chips, snack bars.
  final track = dark ? tokens.surface2 : tokens.separator;
  final strong = dark ? const Color(0xff3a3a3c) : const Color(0xffdcdce0);
  final colors = (dark ? const ColorScheme.dark() : const ColorScheme.light())
      .copyWith(
        primary: tokens.prominent,
        onPrimary: tokens.onProminent,
        primaryContainer: strong,
        onPrimaryContainer: foreground,
        secondary: foreground,
        onSecondary: tokens.onProminent,
        secondaryContainer: track,
        onSecondaryContainer: foreground,
        tertiary: foreground,
        onTertiary: tokens.onProminent,
        tertiaryContainer: strong,
        onTertiaryContainer: foreground,
        error: tokens.failed.main,
        onError: tokens.onProminent,
        errorContainer: tokens.failed.soft,
        onErrorContainer: tokens.failed.text,
        surface: plain,
        onSurface: foreground,
        onSurfaceVariant: tokens.textSecondary,
        surfaceDim: dark ? Colors.black : tokens.separator,
        surfaceBright: dark ? strong : Colors.white,
        surfaceContainerLowest: plain,
        surfaceContainerLow: dark ? const Color(0xff121214) : tokens.surface,
        surfaceContainer: raised,
        surfaceContainerHigh: raisedHigh,
        surfaceContainerHighest: strong,
        outline: tokens.textTertiary,
        outlineVariant: tokens.separator,
        inverseSurface: foreground,
        onInverseSurface: plain,
        inversePrimary: plain,
        primaryFixed: foreground,
        primaryFixedDim: foreground,
        onPrimaryFixed: tokens.onProminent,
        onPrimaryFixedVariant: tokens.onProminent,
        secondaryFixed: foreground,
        secondaryFixedDim: foreground,
        onSecondaryFixed: tokens.onProminent,
        onSecondaryFixedVariant: tokens.onProminent,
        tertiaryFixed: foreground,
        tertiaryFixedDim: foreground,
        onTertiaryFixed: tokens.onProminent,
        onTertiaryFixedVariant: tokens.onProminent,
        surfaceTint: Colors.transparent,
      );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    scaffoldBackgroundColor: tokens.background,
    dividerColor: tokens.separator,
    splashFactory: NoSplash.splashFactory,
    // Ripples are off; a soft fill is the only press feedback for rows.
    highlightColor: colors.onSurface.withValues(alpha: .08),
    extensions: [tokens],
  );
  final text = base.textTheme;
  final label = text.labelLarge?.copyWith(fontWeight: FontWeight.w600);
  const stadium = StadiumBorder();
  // Filled fields with rounded corners. The underline family keeps the label
  // inside the field; an outline border would straddle it across the edge.
  final field = UnderlineInputBorder(
    borderRadius: BorderRadius.circular(AppRadius.md),
    borderSide: BorderSide.none,
  );
  final fieldError = field.copyWith(
    borderSide: BorderSide(color: colors.error),
  );
  return base.copyWith(
    textTheme: text.copyWith(
      headlineMedium: text.headlineMedium?.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: -.7,
      ),
      titleLarge: text.titleLarge?.copyWith(
        fontSize: 20,
        fontWeight: FontWeight.w600,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: colors.surfaceContainer,
      border: field,
      enabledBorder: field,
      focusedBorder: field,
      disabledBorder: field,
      errorBorder: fieldError,
      focusedErrorBorder: fieldError,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: tokens.surface,
      surfaceTintColor: Colors.transparent,
      margin: const EdgeInsets.symmetric(vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: tokens.background,
      foregroundColor: foreground,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      scrolledUnderElevation: 0,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: stadium,
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        textStyle: label,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: stadium,
        minimumSize: const Size(64, 48),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        side: BorderSide(color: colors.outline),
        textStyle: label,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: stadium,
        minimumSize: const Size(48, 44),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        textStyle: label,
      ),
    ),
    chipTheme: ChipThemeData(
      shape: stadium,
      side: BorderSide(color: colors.outlineVariant),
      backgroundColor: Colors.transparent,
      selectedColor: colors.surfaceContainerHighest,
      checkmarkColor: colors.onSurface,
      labelStyle: text.labelLarge?.copyWith(color: colors.onSurface),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.xl),
      ),
    ),
    listTileTheme: const ListTileThemeData(
      contentPadding: EdgeInsets.symmetric(horizontal: AppSpace.gutter),
    ),
  );
}

ThemeData buildHighContrastAppTheme(Brightness brightness) {
  final theme = buildAppTheme(brightness, opaque: true);
  final colors = theme.extension<AppColors>()!;
  final secondary = theme.brightness == Brightness.dark
      ? const Color(0xffd0d0d6)
      : const Color(0xff44444a);
  final line = BorderSide(color: secondary, width: 1.25);
  return theme.copyWith(
    colorScheme: theme.colorScheme.copyWith(
      onSurfaceVariant: secondary,
      outline: secondary,
      outlineVariant: secondary,
    ),
    dividerColor: secondary,
    cardTheme: theme.cardTheme.copyWith(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: line,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: theme.filledButtonTheme.style?.copyWith(
        side: WidgetStatePropertyAll(line),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: theme.outlinedButtonTheme.style?.copyWith(
        side: WidgetStatePropertyAll(line),
      ),
    ),
    extensions: [
      colors.copyWith(
        textSecondary: secondary,
        textTertiary: secondary,
        separator: secondary,
      ),
    ],
  );
}

/// Solid, WCAG-verified amber and neutral palette for the inline queue card
/// (`QueueDock`) across light, dark, and high-contrast themes.
@immutable
class InlineQueuePalette {
  const InlineQueuePalette({
    required this.border,
    required this.borderWidth,
    required this.pausedBar,
    required this.pausedBarWidth,
    required this.divider,
    required this.indexBg,
    required this.indexFg,
    this.indexBorder,
  });

  final Color border;
  final double borderWidth;
  final Color pausedBar;
  final double pausedBarWidth;
  final Color divider;
  final Color indexBg;
  final Color indexFg;
  final Border? indexBorder;

  static InlineQueuePalette resolve(
    BuildContext context, {
    required bool paused,
  }) {
    final colors = AppColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    if (!paused) {
      return InlineQueuePalette(
        border: highContrast ? colors.textPrimary : colors.separator,
        borderWidth: highContrast ? 1.25 : 1.0,
        pausedBar: colors.waiting.main,
        pausedBarWidth: 3.0,
        divider: colors.separator,
        indexBg: dark ? const Color(0xFF232834) : const Color(0xFFF1F5F9),
        indexFg: dark ? const Color(0xFF94A3B8) : const Color(0xFF637189),
      );
    }
    final hcBorder = dark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);
    final hcText = dark ? const Color(0xFFFDE68A) : const Color(0xFF78350F);
    return InlineQueuePalette(
      border: highContrast
          ? hcBorder
          : (dark
                ? const Color(0xFFF59E0B).withValues(alpha: 0.40)
                : const Color(0xFFD97706).withValues(alpha: 0.45)),
      borderWidth: highContrast ? 1.5 : 1.0,
      pausedBar: highContrast
          ? hcBorder
          : (dark ? const Color(0xFFF59E0B) : const Color(0xFFD97706)),
      pausedBarWidth: highContrast ? 4.0 : 3.0,
      divider: dark ? const Color(0xFF47351C) : const Color(0xFFF0DFC0),
      indexBg: dark ? const Color(0xFF3D2E16) : const Color(0xFFFEF3C7),
      indexFg: highContrast
          ? hcText
          : (dark ? const Color(0xFFFCD34D) : const Color(0xFF92400E)),
      indexBorder: highContrast ? Border.all(color: hcText, width: 1) : null,
    );
  }
}

/// Solid, WCAG-verified amber palette for the composer primary resume button
/// (`▶`) in ready and 800ms cooling-guard states.
@immutable
class ComposerResumePalette {
  const ComposerResumePalette({
    required this.fill,
    required this.foreground,
    required this.borderSide,
    required this.ring,
  });

  final Color fill;
  final Color foreground;
  final BorderSide borderSide;
  final Color ring;

  static ComposerResumePalette resolve(
    BuildContext context, {
    required bool cooling,
  }) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    final fill = cooling
        ? (dark ? const Color(0xFF3D2E16) : const Color(0xFFFEF3C7))
        : highContrast
        ? (dark ? const Color(0xFFFCD34D) : const Color(0xFF92400E))
        : (dark ? const Color(0xFFF59E0B) : const Color(0xFFB45309));
    final fg = cooling
        ? (dark ? const Color(0xFFF59E0B) : const Color(0xFFB45309))
        : highContrast
        ? (dark ? const Color(0xFF0B0B0C) : const Color(0xFFFFFFFF))
        : (dark ? const Color(0xFF141008) : const Color(0xFFFFFFFF));
    final borderSide = highContrast
        ? BorderSide(
            color: dark ? const Color(0xFFF59E0B) : const Color(0xFF78350F),
            width: 1.5,
          )
        : BorderSide.none;
    final ring = dark ? const Color(0xFFF59E0B) : const Color(0xFFD97706);
    return ComposerResumePalette(
      fill: fill,
      foreground: fg,
      borderSide: borderSide,
      ring: ring,
    );
  }
}

/// Solid amber palette for Slot B status bars and pause reason hints.
@immutable
class AmberStatusSlotPalette {
  const AmberStatusSlotPalette({
    required this.bg,
    required this.border,
    required this.fg,
    required this.pillBg,
  });

  final Color bg;
  final Color border;
  final Color fg;
  final Color pillBg;

  static AmberStatusSlotPalette resolve(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final highContrast = MediaQuery.highContrastOf(context);
    return AmberStatusSlotPalette(
      bg: highContrast
          ? (dark ? const Color(0xFF292013) : const Color(0xFFFEF3C7))
          : (dark ? const Color(0xFF292013) : const Color(0xFFFFFBEB)),
      border: highContrast
          ? (dark ? const Color(0xFFFBBF24) : const Color(0xFFB45309))
          : (dark ? const Color(0xFF5E431B) : const Color(0xFFF0CF93)),
      fg: highContrast
          ? (dark ? const Color(0xFFFDE68A) : const Color(0xFF78350F))
          : (dark ? const Color(0xFFFCD34D) : const Color(0xFF92400E)),
      pillBg: dark ? const Color(0xFF3D2E16) : const Color(0xFFFEF3C7),
    );
  }
}
