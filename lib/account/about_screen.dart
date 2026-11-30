import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/diagnostics.dart';
import '../core/diagnostics_screen.dart' show appVersionLabel;
import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/settings_row.dart';
import '../ui/tokens.dart';

/// The licences one package ships with, as [LicenseRegistry] reports them.
@immutable
class LicensePackage {
  const LicensePackage(this.name, this.entries, {this.identifier});
  final String name;
  final List<LicenseEntry> entries;
  final String? identifier;

  String get label => switch (name) {
    'flutter' => 'Flutter',
    'dart' => 'Dart SDK',
    _ => name,
  };
}

/// Every registered licence grouped by package, with the app and platform
/// entries before the rest.
Future<List<LicensePackage>> loadLicensePackages() async {
  final entries = <String, List<LicenseEntry>>{};
  await for (final entry in LicenseRegistry.licenses) {
    for (final name in entry.packages) {
      (entries[name] ??= []).add(entry);
    }
  }
  int rank(String name) => switch (name.toLowerCase()) {
    'agentkib agent icons' => 0,
    'flutter_adaptive_liquid_glass' => 1,
    'flutter' => 2,
    'dart' || 'dart sdk' => 3,
    _ => 4,
  };
  final names = entries.keys.toList()
    ..sort(
      (a, b) => rank(a) != rank(b)
          ? rank(a) - rank(b)
          : a.toLowerCase().compareTo(b.toLowerCase()),
    );
  return [
    for (final name in names)
      LicensePackage(
        name,
        entries[name]!,
        identifier: _licenseIdentifier(entries[name]!),
      ),
  ];
}

String? _licenseIdentifier(List<LicenseEntry> entries) {
  final types = {
    for (final entry in entries)
      if (entry is LicenseEntryWithLineBreaks)
        _noticeIdentifier(entry.text)
      else
        null,
  };
  return types.length == 1 ? types.single : null;
}

String? _noticeIdentifier(String notice) {
  final headings = notice.split(RegExp(r'\s*\r?\n\s*'));
  final named = {
    for (final heading in headings)
      switch (heading) {
        'MIT License' || 'SPDX-License-Identifier: MIT' => 'MIT',
        'BSD 3-Clause License' ||
        'SPDX-License-Identifier: BSD-3-Clause' => 'BSD-3-Clause',
        _ => null,
      },
  }..remove(null);
  return named.length == 1 ? named.single : null;
}

/// About AgentKib: the app version and the notices for everything it ships.
class AboutScreen extends ConsumerStatefulWidget {
  const AboutScreen({super.key});

  @override
  ConsumerState<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends ConsumerState<AboutScreen> {
  late Future<List<LicensePackage>> _packages = loadLicensePackages();

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final material = MaterialLocalizations.of(context);
    final build = ref.watch(diagnosticsProvider).buildInfo;
    return Scaffold(
      appBar: appNavigationBar(context, title: s.aboutLicenses),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.gutter,
          24,
          AppSpace.gutter,
          36,
        ),
        children: [
          Center(
            child: ClipRRect(
              // Close to the rounding of a home screen icon at this size.
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: Image.asset(
                'assets/app/app_icon.png',
                width: 76,
                height: 76,
                excludeFromSemantics: true,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Semantics(
            header: true,
            child: Text(
              'AgentKib',
              textAlign: TextAlign.center,
              style: AppText.sectionTitle.copyWith(
                fontSize: 28,
                color: colors.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            appVersionLabel(build, s),
            key: const ValueKey('about-version'),
            textAlign: TextAlign.center,
            style: AppText.rowTitle.copyWith(
              fontWeight: FontWeight.w400,
              color: colors.textSecondary,
            ),
          ),
          const SizedBox(height: AppSpace.section),
          FutureBuilder<List<LicensePackage>>(
            future: _packages,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return ErrorNotice(
                  snapshot.error!,
                  retry: () =>
                      setState(() => _packages = loadLicensePackages()),
                );
              }
              final packages = snapshot.data;
              if (packages == null) {
                return _LicensesSkeleton(header: material.licensesPageTitle);
              }
              return AppGroup(
                key: const ValueKey('about-licenses'),
                header: material.licensesPageTitle,
                separatorIndent: SettingsRow.textInset,
                children: [
                  for (final package in packages)
                    SettingsRow(
                      key: ValueKey('license:${package.name}'),
                      icon: switch (package.name) {
                        'AgentKib agent icons' => Icons.image_outlined,
                        'flutter_adaptive_liquid_glass' =>
                          Icons.layers_outlined,
                        _ => Icons.code,
                      },
                      label: package.label,
                      value:
                          package.identifier ??
                          material.licensesPackageDetailText(
                            package.entries.length,
                          ),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => LicenseTextScreen(package: package),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

/// The full text of a package's licences on one card, separated by lines.
class LicenseTextScreen extends StatefulWidget {
  const LicenseTextScreen({super.key, required this.package});
  final LicensePackage package;

  @override
  State<LicenseTextScreen> createState() => _LicenseTextScreenState();
}

class _LicenseTextScreenState extends State<LicenseTextScreen> {
  // Paragraphs, with null between two licences. Parsed once; long licences
  // build lazily.
  late final List<LicenseParagraph?> _items = [
    for (final (index, entry) in widget.package.entries.indexed) ...[
      if (index > 0) null,
      ...entry.paragraphs,
    ],
  ];

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final package = widget.package;
    final style = AppText.rowSubtitle.copyWith(
      height: 1.5,
      color: colors.textSecondary,
    );
    const radius = Radius.circular(AppRadius.lg);
    return Scaffold(
      appBar: appNavigationBar(
        context,
        title: package.label,
        subtitle:
            package.identifier ??
            MaterialLocalizations.of(
              context,
            ).licensesPackageDetailText(package.entries.length),
      ),
      body: ListView.builder(
        key: const ValueKey('license-text'),
        padding: const EdgeInsets.fromLTRB(
          AppSpace.gutter,
          8,
          AppSpace.gutter,
          36,
        ),
        itemCount: _items.length,
        itemBuilder: (context, index) {
          final paragraph = _items[index];
          final first = index == 0, last = index == _items.length - 1;
          final centered = paragraph?.indent == LicenseParagraph.centeredIndent;
          return DecoratedBox(
            // One card drawn in slices, so a long licence builds lazily.
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.vertical(
                top: first ? radius : Radius.zero,
                bottom: last ? radius : Radius.zero,
              ),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                first ? 20 : 0,
                20,
                last ? 20 : 0,
              ),
              child: paragraph == null
                  ? Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 16),
                      child: Divider(height: 1, color: colors.separator),
                    )
                  : Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: centered ? 0 : 16.0 * paragraph.indent,
                        bottom: last ? 0 : 10,
                      ),
                      child: Text(
                        paragraph.text,
                        textAlign: centered ? TextAlign.center : null,
                        style: switch (paragraph.text) {
                          'MIT License' ||
                          'BSD 3-Clause License' => style.copyWith(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                          _ => style,
                        },
                      ),
                    ),
            ),
          );
        },
      ),
    );
  }
}

/// The licence list's shape while it loads, so the page does not jump.
class _LicensesSkeleton extends StatelessWidget {
  const _LicensesSkeleton({required this.header});
  final String header;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    Widget bar(double width) => Container(
      width: width,
      height: 12,
      decoration: BoxDecoration(
        color: colors.surface2,
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
    );
    return Semantics(
      key: const ValueKey('about-licenses-loading'),
      label: context.strings.loading,
      child: ExcludeSemantics(
        child: AppGroup(
          header: header,
          separatorIndent: SettingsRow.textInset,
          children: [
            for (final width in const [132.0, 96.0, 156.0, 112.0, 88.0, 140.0])
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 16,
                ),
                child: Row(
                  children: [
                    bar(20),
                    const SizedBox(width: 14),
                    bar(width),
                    const Spacer(),
                    bar(36),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
