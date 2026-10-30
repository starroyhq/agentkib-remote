import 'package:flutter/material.dart';

import '../hosts/host_repository.dart';
import '../search/search_screen.dart';

/// Full-text history search bound to the computer it opened on. With
/// [selectReference], a result's passage can be quoted: the verified
/// reference is returned with `Navigator.pop`.
class HistorySearchScreen extends StatelessWidget {
  const HistorySearchScreen({
    super.key,
    required this.host,
    this.selectReference = false,
    this.initialQuery,
  });
  final HostRepository host;
  final bool selectReference;

  /// Searched for as soon as the computer reports that search is available.
  final String? initialQuery;

  @override
  Widget build(BuildContext context) => SearchView(
    host: host,
    fullTextOnly: true,
    selectReference: selectReference,
    initialQuery: initialQuery,
  );
}
