import 'dart:async';

import 'package:flutter/widgets.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/tokens.dart';

/// Displays one host observation. Expiry removes the hint without a network call.
class ProjectAgentAdmissionRetry extends StatefulWidget {
  const ProjectAgentAdmissionRetry({
    super.key,
    required this.deadlineMilliseconds,
    required this.monotonicMilliseconds,
  });

  /// Deadline on the screen's monotonic clock, anchored to the accepted reply.
  final int deadlineMilliseconds;
  final int Function() monotonicMilliseconds;

  @override
  State<ProjectAgentAdmissionRetry> createState() =>
      _ProjectAgentAdmissionRetryState();
}

class _ProjectAgentAdmissionRetryState
    extends State<ProjectAgentAdmissionRetry> {
  Timer? _timer;

  int get _left => widget.deadlineMilliseconds - widget.monotonicMilliseconds();

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(ProjectAgentAdmissionRetry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deadlineMilliseconds != widget.deadlineMilliseconds ||
        oldWidget.monotonicMilliseconds != widget.monotonicMilliseconds) {
      _timer?.cancel();
      _schedule();
    }
  }

  void _schedule() {
    final left = _left;
    if (left <= 0) return;
    final step = left > 60000 ? 60000 : 1000;
    _timer = Timer(Duration(milliseconds: (left - 1) % step + 1), () {
      setState(() {});
      _schedule();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = _left;
    if (left <= 0) return const SizedBox.shrink();
    final s = context.strings;
    final duration = left > 60000
        ? s.durationMinutesShort((left + 59999) ~/ 60000)
        : s.durationSecondsShort((left + 999) ~/ 1000);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 15, top: 4),
      child: Text(
        s.projectAgentWorkerRecheck(duration),
        style: AppText.meta.copyWith(
          color: AppColors.of(context).textSecondary,
        ),
      ),
    );
  }
}
