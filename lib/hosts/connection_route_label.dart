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
    final key = switch (host.routeState) {
      ConnectionRouteState.lan => 'routeLan',
      ConnectionRouteState.public => 'routePublic',
      ConnectionRouteState.recovering => 'routeRecovering',
    };
    return Text(
      context.strings(key),
      key: const ValueKey('connection-route'),
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}
