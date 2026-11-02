import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import '../core/strings.dart';
import 'host_repository.dart';

class ConnectionRouteLabel extends StatelessWidget {
  const ConnectionRouteLabel({super.key, required this.host});
  final HostRepository host;

  @override
  Widget build(BuildContext context) {
    if (host.access?.approved != true ||
        host.client?.connection.isLan != false) {
      return const SizedBox.shrink();
    }
    final s = context.strings;
    return Text(
      switch (host.displayedRouteState) {
        ConnectionRouteState.lan => s.routeLan,
        ConnectionRouteState.public => s.routePublic,
        ConnectionRouteState.recovering => s.routeRecovering,
      },
      key: const ValueKey('connection-route'),
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}
