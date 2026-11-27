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

/// Type scale of the redesign: sizes and weights only. Colours come from
/// `AppColors` so a style works in both brightnesses, and the family stays the
/// system font.
abstract final class AppText {
  /// Large inline title of a tab root.
  static const largeTitle = TextStyle(
    fontSize: 34,
    fontWeight: FontWeight.w700,
    letterSpacing: 0,
  );

  /// Section heading such as "Needs you". A count after it uses the tertiary
  /// text colour.
  static const sectionTitle = TextStyle(
    fontSize: 20,
    fontWeight: FontWeight.w700,
  );

  /// Heading of a workspace group in a conversation list.
  static const groupTitle = TextStyle(
    fontSize: 17,
    fontWeight: FontWeight.w700,
  );

  /// Title of a list row or card.
  static const rowTitle = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w600,
    height: 1.35,
  );

  /// Second line of a list row.
  static const rowSubtitle = TextStyle(fontSize: 13, height: 1.4);

  /// Times, counts and other details below a row title.
  static const meta = TextStyle(fontSize: 12, height: 1.4);

  /// Label of a status tag.
  static const tag = TextStyle(fontSize: 12, fontWeight: FontWeight.w600);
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
