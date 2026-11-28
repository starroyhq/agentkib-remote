import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Prevents reintroducing Material SnackBars or Material linear/circular
/// progress indicators anywhere in `lib/`.
///
/// Use in-place status / retry controls or `LiquidGlassAlert` for errors,
/// `DelayedSpinner` / `LiquidGlassActivityIndicator` for indeterminate work,
/// and `LiquidGlassProgressView` for determinate quantities.
void main() {
  test(
    'lib/ contains no SnackBar, showSnackBar, LinearProgressIndicator, or CircularProgressIndicator',
    () {
      final forbidden = <String, RegExp>{
        'SnackBar': RegExp(r'\bSnackBar\b'),
        'showSnackBar': RegExp(r'\bshowSnackBar\b'),
        'LinearProgressIndicator': RegExp(r'\bLinearProgressIndicator\b'),
        'CircularProgressIndicator': RegExp(r'\bCircularProgressIndicator\b'),
      };
      final violations = <String>[];
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          // Ignore doc comments.
          final trimmed = line.trimLeft();
          if (trimmed.startsWith('//')) continue;
          for (final entry in forbidden.entries) {
            if (entry.value.hasMatch(line)) {
              violations.add('${entity.path}:${i + 1}: ${entry.key}');
            }
          }
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Forbidden Material bar/indicator references found:\n${violations.join('\n')}',
      );
    },
  );
}
