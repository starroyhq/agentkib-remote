import 'package:flutter/material.dart';
import 'package:kib_glass/kib_glass.dart';

void main() => runApp(const GlassExample());

class GlassExample extends StatefulWidget {
  const GlassExample({super.key});
  @override
  State<GlassExample> createState() => _GlassExampleState();
}

class _GlassExampleState extends State<GlassExample> {
  final observer = KibGlassNavigatorObserver();
  KibGlassMode mode = KibGlassMode.auto;
  bool dark = false;
  bool reduced = false;
  int index = 0;

  @override
  void dispose() {
    observer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'kib_glass showcase',
    theme: ThemeData(
      colorSchemeSeed: const Color(0xff4769c7),
      useMaterial3: true,
    ),
    darkTheme: ThemeData(
      colorSchemeSeed: const Color(0xff4769c7),
      brightness: Brightness.dark,
      useMaterial3: true,
    ),
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    navigatorObservers: [observer],
    builder: (context, child) => KibGlassAppearance(
      mode: dark ? ThemeMode.dark : ThemeMode.light,
      child: KibGlassTheme(
        data: KibGlassThemeData(mode: mode, reduceTransparency: reduced),
        child: child!,
      ),
    ),
    home: Builder(
      builder: (context) => Scaffold(
        extendBody: true,
        appBar: KibGlassNavigationBar(
          title: 'Glass controls',
          actions: [
            KibGlassAction(
              id: 'sheet',
              label: 'Open sheet',
              icon: Icons.more_horiz,
              sfSymbol: 'ellipsis',
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                builder: (context) => SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Glass underneath must not bleed through this sheet.',
                        ),
                        const SizedBox(height: 24),
                        KibGlassButton(
                          label: 'Close',
                          onPressed: () => Navigator.pop(context),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: KibGlassTabBar(
          items: const [
            KibGlassTabItem(
              label: 'Computer',
              icon: Icons.computer,
              sfSymbol: 'desktopcomputer',
            ),
            KibGlassTabItem(
              label: 'Sessions',
              icon: Icons.chat_bubble_outline,
              sfSymbol: 'bubble.left.and.bubble.right',
              badge: '2',
            ),
            KibGlassTabItem(
              label: 'Account',
              icon: Icons.person_outline,
              sfSymbol: 'person.crop.circle',
            ),
          ],
          selectedIndex: index,
          onSelected: (value) => setState(() => index = value),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 140),
          children: [
            Text(
              'Native available: $kibGlassNativeAvailable · selected: $index',
            ),
            const SizedBox(height: 16),
            KibGlassSegmentedControl(
              segments: [
                for (final value in KibGlassMode.values)
                  KibGlassSegment(value: value, label: value.name),
              ],
              selected: mode,
              onChanged: (value) => setState(() => mode = value),
            ),
            SwitchListTile(
              title: const Text('Dark appearance'),
              value: dark,
              onChanged: (value) => setState(() => dark = value),
            ),
            SwitchListTile(
              title: const Text('Reduce transparency'),
              value: reduced,
              onChanged: (value) => setState(() => reduced = value),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                KibGlassButton(
                  label: 'Primary',
                  prominent: true,
                  icon: Icons.add,
                  sfSymbol: 'plus',
                  onPressed: () {},
                ),
                KibGlassButton(
                  icon: Icons.search,
                  semanticLabel: 'Search',
                  sfSymbol: 'magnifyingglass',
                  onPressed: () {},
                ),
                const KibGlassButton(label: 'Disabled'),
                const KibGlassButton(label: 'Loading', loading: true),
              ],
            ),
            const SizedBox(height: 24),
            Align(
              alignment: Alignment.centerLeft,
              child: KibGlassButtonGroup(
                actions: [
                  KibGlassAction(
                    id: 'group-search',
                    label: 'Search',
                    icon: Icons.search,
                    sfSymbol: 'magnifyingglass',
                    onPressed: () {},
                  ),
                  KibGlassAction(
                    id: 'group-add',
                    label: 'Add',
                    icon: Icons.add,
                    sfSymbol: 'plus',
                    onPressed: () {},
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: KibGlassButton(
                label: '会话',
                icon: Icons.chat_bubble_outline,
                sfSymbol: 'bubble.left.and.bubble.right',
                onPressed: () {},
              ),
            ),
            const SizedBox(height: 24),
            const KibGlassSurface(
              padding: EdgeInsets.all(16),
              child: TextField(
                minLines: 1,
                maxLines: 4,
                decoration: InputDecoration(
                  border: InputBorder.none,
                  hintText: 'Flutter editing: 中文 / 日本語 / emoji 👩🏽‍💻',
                ),
              ),
            ),
            const SizedBox(height: 24),
            for (var i = 0; i < 18; i++)
              Card(
                color: Color.lerp(
                  Theme.of(context).colorScheme.surfaceContainer,
                  Colors.indigo.withValues(alpha: .4),
                  (i % 4) / 4,
                ),
                child: ListTile(
                  title: Text('Scrollable content $i'),
                  subtitle: const Text(
                    'Inspect the backdrop under the floating tab bar.',
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
