import 'package:flutter/material.dart';

import 'tokens.dart';

/// Builds the app theme. Colours stay neutral; state colours come only from
/// the error slots. Components that Material still draws (text fields,
/// buttons, chips, snack bars) are styled here so they match the glass
/// components instead of each screen restyling them.
ThemeData buildAppTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final foreground = dark ? Colors.white : Colors.black;
  final background = dark ? Colors.black : Colors.white;
  final colors = (dark ? const ColorScheme.dark() : const ColorScheme.light())
      .copyWith(
        primary: foreground,
        onPrimary: background,
        primaryContainer: dark
            ? const Color(0xff303030)
            : const Color(0xffeeeeee),
        onPrimaryContainer: foreground,
        secondary: foreground,
        onSecondary: background,
        secondaryContainer: dark
            ? const Color(0xff262626)
            : const Color(0xfff0f0f0),
        onSecondaryContainer: foreground,
        tertiary: foreground,
        onTertiary: background,
        tertiaryContainer: dark
            ? const Color(0xff303030)
            : const Color(0xffeeeeee),
        onTertiaryContainer: foreground,
        surface: background,
        onSurface: foreground,
        onSurfaceVariant: dark
            ? const Color(0xffa3a3a3)
            : const Color(0xff686868),
        surfaceDim: dark ? Colors.black : const Color(0xffe9e9e9),
        surfaceBright: dark ? const Color(0xff303030) : Colors.white,
        surfaceContainerLowest: background,
        surfaceContainerLow: dark
            ? const Color(0xff111111)
            : const Color(0xfffafafa),
        surfaceContainer: dark
            ? const Color(0xff1b1b1b)
            : const Color(0xfff5f5f5),
        surfaceContainerHigh: dark
            ? const Color(0xff242424)
            : const Color(0xffeeeeee),
        surfaceContainerHighest: dark
            ? const Color(0xff303030)
            : const Color(0xffe5e5e5),
        outline: dark ? const Color(0xff5c5c5c) : const Color(0xffa0a0a0),
        outlineVariant: dark
            ? const Color(0xff2b2b2b)
            : const Color(0xffe7e7e7),
        inverseSurface: foreground,
        onInverseSurface: background,
        inversePrimary: background,
        primaryFixed: foreground,
        primaryFixedDim: foreground,
        onPrimaryFixed: background,
        onPrimaryFixedVariant: background,
        secondaryFixed: foreground,
        secondaryFixedDim: foreground,
        onSecondaryFixed: background,
        onSecondaryFixedVariant: background,
        tertiaryFixed: foreground,
        tertiaryFixedDim: foreground,
        onTertiaryFixed: background,
        onTertiaryFixedVariant: background,
        surfaceTint: Colors.transparent,
      );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    scaffoldBackgroundColor: background,
    dividerColor: colors.outlineVariant,
    splashFactory: NoSplash.splashFactory,
    // Ripples are off; a soft fill is the only press feedback for rows.
    highlightColor: colors.onSurface.withValues(alpha: .08),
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
      color: colors.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      margin: const EdgeInsets.symmetric(vertical: 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: background,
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
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      backgroundColor: colors.surfaceContainerHighest,
      contentTextStyle: text.bodyMedium?.copyWith(color: colors.onSurface),
      actionTextColor: colors.onSurface,
      insetPadding: const EdgeInsets.symmetric(
        horizontal: AppSpace.gutter,
        vertical: 12,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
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
