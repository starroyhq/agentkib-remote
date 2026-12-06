import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Screens must use the shared components in lib/ui or the glass package, not
/// their own Material variants. Each rule names the component to use instead.
void main() {
  final sources = [
    for (final entity in Directory('lib').listSync(recursive: true))
      if (entity is File && entity.path.endsWith('.dart')) entity,
  ];
  // Line comments may mention the components they replace.
  String code(File file) => file
      .readAsLinesSync()
      .where((line) => !line.trimLeft().startsWith('//'))
      .join('\n');
  List<String> offenders(RegExp pattern, {Set<String> allow = const {}}) => [
    for (final file in sources)
      if (!allow.contains(file.path.replaceAll('\\', '/')) &&
          pattern.hasMatch(code(file)))
        file.path,
  ];

  final rules = <String, (RegExp, Set<String>)>{
    'Dialogs use showLiquidGlassAlert, confirmAction or showAppSheet': (
      RegExp(r'\bAlertDialog\b|\bshowDialog\b|\bshowModalBottomSheet\b'),
      {},
    ),
    'Pushed pages use appNavigationBar instead of AppBar': (
      RegExp(r'\bAppBar\('),
      {},
    ),
    'Segmented choices use LiquidGlassSegmentedControl': (
      RegExp(r'\bSegmentedButton\b'),
      {},
    ),
    'Switches use LiquidGlassSwitch': (
      RegExp(r'\bSwitchListTile\b|\bSwitch\b\(|\bSwitch\.adaptive\b'),
      {},
    ),
    'Pickers use AppPickerField': (
      RegExp(r'\bDropdownButton(FormField)?\b|\bDropdownMenu\b'),
      {},
    ),
    'Menus use showLiquidGlassMenu or LiquidGlassMenuButton': (
      RegExp(r'\bshowPopoverMenu\b|\bPopoverMenuItem\b|\bPopupMenuButton\b'),
      {},
    ),
    'Glass surfaces come from flutter_adaptive_liquid_glass, not hand-drawn blur':
        (RegExp(r'\bBackdropFilter\b|ImageFilter\.blur\b'), {}),
    'Search uses the glass dock and a Flutter editor': (
      RegExp(r'\bSearchBar\('),
      {},
    ),
    'Floating actions use LiquidGlassButton': (
      RegExp(r'\bFloatingActionButton\b'),
      {},
    ),
    'Monospaced text uses appMono, not the Android-only family name': (
      RegExp(r"fontFamily:\s*'monospace'"),
      {'lib/ui/tokens.dart'},
    ),
    'Corner radii come from AppRadius': (
      RegExp(r'BorderRadius\.circular\(\s*\d'),
      {},
    ),
    'Colours come from the theme': (
      RegExp(r'Color\(0x[0-9a-fA-F]+\)'),
      {'lib/ui/app_theme.dart', 'lib/ui/agent_identity.dart'},
    ),
    'Status colours come from AppColors, not Material swatches': (
      RegExp(
        r'\bColors\.(red|pink|purple|deepPurple|indigo|blue|lightBlue|cyan|'
        r'teal|green|lightGreen|lime|yellow|amber|orange|deepOrange|brown|'
        r'grey|blueGrey)(Accent)?\b',
      ),
      {},
    ),
  };
  for (final entry in rules.entries) {
    test(entry.key, () {
      final (pattern, allow) = entry.value;
      expect(offenders(pattern, allow: allow), isEmpty);
    });
  }
}
