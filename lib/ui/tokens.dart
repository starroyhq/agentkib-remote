import 'package:flutter/painting.dart';

/// Shared layout constants. Screens take their spacing, corner radii and icon
/// sizes from here so one change reaches every page.
abstract final class AppSpace {
  /// Horizontal margin of tab roots, lists and forms.
  static const double gutter = 20;

  /// Vertical gap between sections of one page.
  static const double section = 24;
}

/// The only corner radii used by app-drawn surfaces. Glass components keep
/// the radii chosen by the glass package.
abstract final class AppRadius {
  /// Code blocks, tool rows and small marks.
  static const double sm = 8;

  /// Text fields, snack bars and similar controls.
  static const double md = 16;

  /// Cards and message bubbles.
  static const double lg = 24;

  /// Composer, sheets and dialogs. Matches the glass surfaces.
  static const double xl = 28;
}

abstract final class AppIconSize {
  /// Inline status marks next to text.
  static const double tiny = 16;

  /// Row, chip and toolbar icons.
  static const double small = 20;

  /// Material's default icon size, used by empty states and avatars.
  static const double regular = 24;
}

/// Body size of conversation text and the composer.
const double kChatFontSize = 17;

/// Monospaced text for commands, logs, diffs and one-time codes.
///
/// The generic `monospace` family only resolves on Android. iOS has no such
/// font and silently draws proportional text, so name Menlo first and keep
/// `monospace` as the Android fallback.
const TextStyle appMono = TextStyle(
  fontFamily: 'Menlo',
  fontFamilyFallback: ['monospace', 'Courier New', 'Courier'],
);
