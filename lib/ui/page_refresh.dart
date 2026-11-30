import 'package:flutter/material.dart';

import 'common.dart';

/// Keeps the system pull indicator separate from first-load feedback. Pages
/// pass [initialLoading] only while they have no result to display.
class PageRefresh extends StatefulWidget {
  const PageRefresh({
    super.key,
    required this.onRefresh,
    required this.builder,
    this.initialLoading = false,
    this.loadingPadding = const EdgeInsets.symmetric(vertical: 8),
  });

  final RefreshCallback? onRefresh;
  final Widget Function(BuildContext, Widget loading) builder;
  final bool initialLoading;
  final EdgeInsetsGeometry loadingPadding;

  @override
  State<PageRefresh> createState() => _PageRefreshState();
}

class _PageRefreshState extends State<PageRefresh> {
  bool _pulling = false;

  Future<void> _refresh(RefreshCallback refresh) async {
    setState(() => _pulling = true);
    try {
      await refresh();
    } finally {
      if (mounted) setState(() => _pulling = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final showLoading = widget.initialLoading && !_pulling;
    final child = widget.builder(
      context,
      showLoading
          ? DelayedSpinner(padding: widget.loadingPadding)
          : const SizedBox.shrink(),
    );
    final refresh = widget.onRefresh;
    if (refresh == null) return child;
    return RefreshIndicator.adaptive(
      onRefresh: () => _refresh(refresh),
      // There is already a read in progress before the first result.
      notificationPredicate: (notification) =>
          !showLoading && defaultScrollNotificationPredicate(notification),
      child: child,
    );
  }
}
