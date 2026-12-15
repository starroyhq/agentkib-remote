// Dedicated system-input acceptance host. Never imported by lib/main.dart.
// Compile with the dev flavor in Debug; all state is synthetic and in memory.
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/duo_layout.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'preview_app.dart' as pages;
import 'package:agentkib_remote/l10n/app_localizations.dart';

Future<void> main() async {
  if (!kDebugMode ||
      const String.fromEnvironment('FLUTTER_APP_FLAVOR') != 'dev' ||
      !const bool.fromEnvironment('AGENTKIB_DEV')) {
    throw StateError('Glass acceptance requires a Debug dev build.');
  }
  if (const bool.fromEnvironment('GLASS_ACCEPTANCE_PAGES')) {
    await pages.main();
    return;
  }
  if (const bool.fromEnvironment('GLASS_ACCEPTANCE_EMPTY')) {
    throw StateError('Empty-page acceptance requires the actual pages host.');
  }
  runApp(const GlassAcceptanceApp());
}

class GlassAcceptanceApp extends StatefulWidget {
  const GlassAcceptanceApp({super.key});
  @override
  State<GlassAcceptanceApp> createState() => _GlassAcceptanceAppState();
}

class _GlassAcceptanceAppState extends State<GlassAcceptanceApp> {
  final _observer = LiquidGlassNavigatorObserver();
  bool _dark = false;

  @override
  void dispose() {
    _observer.dispose();
    super.dispose();
  }

  ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final foreground = dark ? Colors.white : Colors.black;
    final background = dark ? Colors.black : Colors.white;
    return ThemeData(
      brightness: brightness,
      colorScheme:
          ColorScheme.fromSeed(
            seedColor: foreground,
            brightness: brightness,
          ).copyWith(
            primary: foreground,
            onPrimary: background,
            secondary: foreground,
            onSecondary: background,
            surface: background,
            surfaceTint: Colors.transparent,
          ),
      scaffoldBackgroundColor: background,
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('en', 'US'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    navigatorObservers: [_observer],
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    themeMode: _dark ? ThemeMode.dark : ThemeMode.light,
    builder: (context, child) => NonNegativeViewInsets(
      child: LiquidGlassAppearance(
        mode: _dark ? ThemeMode.dark : ThemeMode.light,
        child: LiquidGlassTheme(child: child!),
      ),
    ),
    home: _AcceptanceHome(
      dark: _dark,
      toggleTheme: () => setState(() => _dark = !_dark),
    ),
  );
}

class _AcceptanceHome extends StatefulWidget {
  const _AcceptanceHome({required this.dark, required this.toggleTheme});
  final bool dark;
  final VoidCallback toggleTheme;
  @override
  State<_AcceptanceHome> createState() => _AcceptanceHomeState();
}

class _AcceptanceHomeState extends State<_AcceptanceHome> {
  final _search = TextEditingController();
  int _tab = 0, _taps = 0, _holds = 0, _undo = 0, _redo = 0, _segment = 0;
  int _sliderStarts = 0, _sliderEnds = 0;
  double _level = .4, _count = 1;
  double? _sliderEnd;
  bool _enabled = false, _searchActive = false;
  String _submitted = '', _confirmation = 'none', _input = 'none';
  final _menus = <String, int>{'A': 0, 'B': 0, 'C': 0};
  int _canceled = 0;
  DateTime _date = DateTime(2026, 1, 15, 10, 30);
  LiquidGlassDatePickerMode _dateMode = LiquidGlassDatePickerMode.date;
  LiquidGlassDatePickerStyle _dateStyle = LiquidGlassDatePickerStyle.wheels;
  Color _color = const Color(0xff808080);
  int _dateEdits = 0, _colorEdits = 0;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LiquidGlassSearchScaffold(
    appBar: LiquidGlassNavigationBar(
      title: 'AgentKib acceptance',
      actions: [
        LiquidGlassAction(
          id: 'theme',
          label: 'Toggle theme',
          sfSymbol: 'circle.lefthalf.filled',
          onPressed: widget.toggleTheme,
        ),
      ],
    ),
    tabs: const [
      LiquidGlassTabItem(
        label: 'Controls',
        icon: Icons.tune,
        sfSymbol: 'slider.horizontal.3',
      ),
      LiquidGlassTabItem(
        label: 'Popups',
        icon: Icons.layers,
        sfSymbol: 'square.stack',
      ),
      LiquidGlassTabItem(
        label: 'Pickers',
        icon: Icons.calendar_today,
        sfSymbol: 'calendar',
      ),
    ],
    selectedIndex: _tab,
    onTabChanged: (value) => setState(() => _tab = value),
    searchController: _search,
    searchActive: _searchActive,
    onSearchActiveChanged: (value) => setState(() => _searchActive = value),
    searchHint: 'Search acceptance controls',
    onSearchSubmitted: (value) => setState(() => _submitted = value),
    searchResults: Center(child: Text('Submitted: $_submitted')),
    body: ListView(
      key: ValueKey(_tab),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
      children: [
        Text('Renderer: ${LiquidGlassTheme.modeOf(context).name}'),
        Text('Appearance: ${widget.dark ? 'dark' : 'light'}'),
        const SizedBox(height: 12),
        ...switch (_tab) {
          0 => _controls(),
          1 => _popups(),
          _ => _pickers(),
        },
      ],
    ),
  );

  List<Widget> _controls() => [
    LiquidGlassSurface(
      padding: const EdgeInsets.all(12),
      child: Text('Actions: $_taps / $_holds; toolbar: $_undo / $_redo'),
    ),
    const SizedBox(height: 8),
    Align(
      alignment: Alignment.centerLeft,
      child: LiquidGlassButton(
        label: 'Tap or hold',
        onPressed: () => setState(() => _taps++),
        onLongPress: () => setState(() => _holds++),
        longPressSemanticLabel: 'Count hold',
      ),
    ),
    LiquidGlassToolbar(
      groups: [
        [
          LiquidGlassAction(
            id: 'undo',
            label: 'Undo sample',
            sfSymbol: 'arrow.uturn.backward',
            onPressed: () => setState(() => _undo++),
          ),
          LiquidGlassAction(
            id: 'redo',
            label: 'Redo sample',
            sfSymbol: 'arrow.uturn.forward',
            onPressed: () => setState(() => _redo++),
          ),
        ],
      ],
    ),
    LiquidGlassSegmentedControl<int>(
      segments: const [
        LiquidGlassSegment(value: 0, label: 'First segment'),
        LiquidGlassSegment(value: 1, label: 'Second segment'),
      ],
      selected: _segment,
      onChanged: (value) => setState(() => _segment = value),
    ),
    Text('Segment: $_segment'),
    Row(
      children: [
        Expanded(child: Text('Enabled: $_enabled')),
        LiquidGlassSwitch(
          value: _enabled,
          semanticLabel: 'Enable sample',
          onChanged: (value) => setState(() => _enabled = value),
        ),
      ],
    ),
    Row(
      children: [
        Expanded(child: Text('Count: ${_count.toInt()}')),
        LiquidGlassStepper(
          value: _count,
          max: 10,
          semanticLabel: 'Sample count',
          onChanged: (value) => setState(() => _count = value),
        ),
      ],
    ),
    const SizedBox(height: 12),
    LiquidGlassSlider(
      value: _level,
      divisions: 10,
      semanticLabel: 'Sample level',
      onChanged: (value) => setState(() => _level = value),
      onChangeStart: (_) => setState(() => _sliderStarts++),
      onChangeEnd: (value) => setState(() {
        _sliderEnds++;
        _sliderEnd = value;
      }),
    ),
    Text(
      'Level: ${_level.toStringAsFixed(1)}; cycles: $_sliderStarts / $_sliderEnds',
    ),
    Text('Slider end: ${_sliderEnd?.toStringAsFixed(1) ?? 'none'}'),
    LiquidGlassProgressView(progress: _level, semanticLabel: 'Sample progress'),
    LiquidGlassActivityIndicator(
      animating: _enabled,
      semanticLabel: 'Sample activity',
    ),
  ];

  List<Widget> _popups() => [
    Text(
      'Menus: A=${_menus['A']} B=${_menus['B']} C=${_menus['C']}; canceled=$_canceled',
    ),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final name in _menus.keys)
          LiquidGlassMenuButton<String>(
            label: 'Menu $name',
            items: [
              LiquidGlassMenuItem(value: '$name-direct', label: 'Select $name'),
              LiquidGlassMenuItem(
                value: '$name-branch',
                label: 'More $name',
                children: [
                  LiquidGlassMenuItem(
                    value: '$name-nested',
                    label: 'Nested $name',
                  ),
                ],
              ),
              LiquidGlassMenuItem(
                value: '$name-disabled',
                label: 'Disabled $name',
                enabled: false,
              ),
            ],
            onSelected: (_) => setState(() => _menus[name] = _menus[name]! + 1),
            onCanceled: () => setState(() => _canceled++),
          ),
      ],
    ),
    const SizedBox(height: 16),
    LiquidGlassButton(
      label: 'Open nested sheet',
      onPressed: () => showLiquidGlassSheet<void>(
        context: context,
        initialDetent: LiquidGlassSheetDetent.large,
        semanticLabel: 'Acceptance layer 1',
        builder: (_) => const _AcceptanceLayer(depth: 1),
      ),
    ),
    const SizedBox(height: 12),
    LiquidGlassButton(
      label: 'App confirmation',
      onPressed: () async {
        final result = await confirmAction(
          context,
          'Confirm sample operation',
          'Synthetic operation only.',
        );
        if (mounted) {
          setState(() => _confirmation = result ? 'accepted' : 'canceled');
        }
      },
    ),
    Text('Confirmation: $_confirmation'),
    LiquidGlassButton(
      label: 'App input dialog',
      onPressed: () async {
        final result = await inputDialog(context, 'Name sample session', const [
          InputField('name', 'Session name', required: true),
        ]);
        if (mounted) setState(() => _input = result?['name'] ?? 'canceled');
      },
    ),
    Text('Input: $_input'),
    LiquidGlassButton(
      label: 'Open action sheet',
      onPressed: () async {
        final result = await showLiquidGlassAlert<String>(
          context: context,
          style: LiquidGlassAlertStyle.actionSheet,
          title: const Text('Sample action sheet'),
          actions: const [
            LiquidGlassAlertAction(
              label: 'Delete sample',
              value: 'deleted',
              destructive: true,
            ),
            LiquidGlassAlertAction(
              label: 'Cancel action',
              value: 'cancel',
              cancel: true,
            ),
          ],
        );
        if (mounted) setState(() => _confirmation = result ?? 'canceled');
      },
    ),
  ];

  List<Widget> _pickers() => [
    Text('Date edits: $_dateEdits'),
    Text('Date mode: ${_dateMode.name}'),
    Text('Date value: ${_date.toIso8601String()}'),
    LiquidGlassSegmentedControl<LiquidGlassDatePickerMode>(
      segments: const [
        LiquidGlassSegment(
          value: LiquidGlassDatePickerMode.date,
          label: 'Date only',
        ),
        LiquidGlassSegment(
          value: LiquidGlassDatePickerMode.time,
          label: 'Time only',
        ),
        LiquidGlassSegment(
          value: LiquidGlassDatePickerMode.dateAndTime,
          label: 'Date and time',
        ),
      ],
      selected: _dateMode,
      onChanged: (value) => setState(() => _dateMode = value),
    ),
    const SizedBox(height: 8),
    LiquidGlassSegmentedControl<LiquidGlassDatePickerStyle>(
      segments: const [
        LiquidGlassSegment(
          value: LiquidGlassDatePickerStyle.wheels,
          label: 'Wheels',
        ),
        LiquidGlassSegment(
          value: LiquidGlassDatePickerStyle.compact,
          label: 'Compact',
        ),
        LiquidGlassSegment(
          value: LiquidGlassDatePickerStyle.inline,
          label: 'Inline',
        ),
      ],
      selected: _dateStyle,
      onChanged: (value) => setState(() => _dateStyle = value),
    ),
    LiquidGlassDatePicker(
      value: _date,
      mode: _dateMode,
      style: _dateStyle,
      locale: const Locale('en', 'US'),
      minimumDate: DateTime(2025),
      maximumDate: DateTime(2028),
      semanticLabel: 'Sample date',
      onChanged: (value) => setState(() {
        _date = value;
        _dateEdits++;
      }),
    ),
    const SizedBox(height: 12),
    Text('Color edits: $_colorEdits'),
    Text('Color value: ${_color.toARGB32().toRadixString(16)}'),
    Align(
      alignment: Alignment.centerLeft,
      child: LiquidGlassColorPicker(
        selectedColor: _color,
        title: 'Sample color',
        semanticLabel: 'Sample color',
        onChanged: (value) => setState(() {
          _color = value;
          _colorEdits++;
        }),
      ),
    ),
  ];
}

class _AcceptanceLayer extends StatefulWidget {
  const _AcceptanceLayer({required this.depth});
  final int depth;
  @override
  State<_AcceptanceLayer> createState() => _AcceptanceLayerState();
}

class _AcceptanceLayerState extends State<_AcceptanceLayer> {
  final _draft = TextEditingController();
  int _alerts = 0, _popovers = 0;
  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final depth = widget.depth;
    return ListView(
      primary: true,
      padding: const EdgeInsets.all(16),
      children: [
        Text('Layer $depth'),
        TextField(
          controller: _draft,
          decoration: InputDecoration(labelText: 'Layer $depth draft'),
          onChanged: (_) => setState(() {}),
        ),
        Text('Draft $depth: ${_draft.text}'),
        const SizedBox(height: 8),
        LiquidGlassButton(
          label: 'Dismiss keyboard $depth',
          onPressed: () => FocusManager.instance.primaryFocus?.unfocus(),
        ),
        const SizedBox(height: 8),
        LiquidGlassButton(
          label: 'Alert $depth',
          onPressed: () async {
            final accepted = await showLiquidGlassAlert<bool>(
              context: context,
              title: Text('Layer $depth confirmation'),
              actions: const [
                LiquidGlassAlertAction(label: 'Accept layer', value: true),
                LiquidGlassAlertAction(
                  label: 'Cancel layer',
                  value: false,
                  cancel: true,
                ),
              ],
            );
            if (mounted && accepted == true) setState(() => _alerts++);
          },
        ),
        Text('Layer $depth alerts: $_alerts'),
        Builder(
          builder: (anchor) => LiquidGlassButton(
            label: 'Popover $depth',
            onPressed: () async {
              final accepted = await showLiquidGlassPopover<bool>(
                context: context,
                anchorContext: anchor,
                builder: (popup) => Padding(
                  padding: const EdgeInsets.all(16),
                  child: LiquidGlassButton(
                    label: 'Choose popover $depth',
                    onPressed: () => Navigator.pop(popup, true),
                  ),
                ),
              );
              if (mounted && accepted == true) setState(() => _popovers++);
            },
          ),
        ),
        Text('Layer $depth popovers: $_popovers'),
        if (depth < 2)
          LiquidGlassButton(
            label: 'Open layer 2',
            onPressed: () => showLiquidGlassSheet<void>(
              context: context,
              initialDetent: LiquidGlassSheetDetent.large,
              semanticLabel: 'Acceptance layer 2',
              builder: (_) => const _AcceptanceLayer(depth: 2),
            ),
          ),
        const SizedBox(height: 12),
        LiquidGlassButton(
          label: 'Close layer $depth',
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }
}
