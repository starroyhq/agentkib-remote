import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'host_repository.dart';

/// A mounted directory or Home pane contributes only while its navigator is
/// painting it. The split view mounts its catalog only when the sidebar is open.
class CatalogVisibility extends ConsumerStatefulWidget {
  const CatalogVisibility({super.key, required this.child, this.home = false});

  final Widget child;
  final bool home;

  @override
  ConsumerState<CatalogVisibility> createState() => _CatalogVisibilityState();
}

class _CatalogVisibilityState extends ConsumerState<CatalogVisibility> {
  HostRepository? _host;

  @override
  Widget build(BuildContext context) {
    final visible = TickerMode.valuesOf(context).enabled;
    final host = ref.watch(hostProvider.select((host) => host));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_host != host) {
        _host?.setCatalogSurface(this, visible: false);
        _host = host;
      }
      host.setCatalogSurface(this, visible: visible, home: widget.home);
    });
    return widget.child;
  }

  @override
  void dispose() {
    final host = _host;
    if (host != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        host.setCatalogSurface(this, visible: false);
      });
    }
    super.dispose();
  }
}
