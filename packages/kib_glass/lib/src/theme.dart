import 'package:flutter/material.dart';
import 'package:native_liquid_glass/native_liquid_glass.dart' as native;

/// [native] prefers system glass but still falls back on unsupported platforms.
enum KibGlassMode { auto, native, fallback, opaque }

@immutable
class KibGlassThemeData {
  const KibGlassThemeData({
    this.mode = KibGlassMode.auto,
    this.reduceTransparency = false,
    this.reduceMotion = false,
    this.blurSigma = 18,
  }) : assert(blurSigma >= 0 && blurSigma <= 40);

  final KibGlassMode mode;
  final bool reduceTransparency;
  final bool reduceMotion;
  final double blurSigma;

  /// System navigation remains a native UITabBar on iOS 26+. Accessibility
  /// changes its backdrop/material, never replaces its interaction model.
  KibGlassMode resolveTabBar({required bool nativeAvailable}) =>
      nativeAvailable ? KibGlassMode.native : resolve(nativeAvailable: false);

  /// Accessibility takes precedence over a forced rendering preference.
  KibGlassMode resolve({
    required bool nativeAvailable,
    bool highContrast = false,
    bool disableAnimations = false,
  }) {
    if (mode == KibGlassMode.opaque ||
        reduceTransparency ||
        reduceMotion ||
        highContrast ||
        disableAnimations) {
      return KibGlassMode.opaque;
    }
    if (mode == KibGlassMode.fallback) return KibGlassMode.fallback;
    return nativeAvailable ? KibGlassMode.native : KibGlassMode.fallback;
  }
}

class KibGlassTheme extends InheritedWidget {
  const KibGlassTheme({
    super.key,
    this.data = const KibGlassThemeData(),
    required super.child,
  });

  final KibGlassThemeData data;

  static KibGlassThemeData of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<KibGlassTheme>()?.data ??
      const KibGlassThemeData();

  /// Returns the effective strategy, never [KibGlassMode.auto].
  static KibGlassMode modeOf(BuildContext context) {
    final media = MediaQuery.maybeOf(context);
    return of(context).resolve(
      nativeAvailable: native.NativeLiquidGlassUtils.supportsLiquidGlass,
      highContrast: media?.highContrast ?? false,
      disableAnimations: media?.disableAnimations ?? false,
    );
  }

  @override
  bool updateShouldNotify(KibGlassTheme oldWidget) => data != oldWidget.data;
}

/// Platform support, without exposing the native provider's types.
bool get kibGlassNativeAvailable =>
    native.NativeLiquidGlassUtils.supportsLiquidGlass;
