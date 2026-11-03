import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/group.dart';
import '../ui/tokens.dart';
import 'account_repository.dart';

class RelayUsagePanel extends StatelessWidget {
  const RelayUsagePanel({super.key, required this.account});
  final AccountRepository account;

  String _amount(int bytes) => bytes < 1000000000
      ? '${(bytes / 1000000).toStringAsFixed(1)} MB'
      : '${(bytes / 1000000000).toStringAsFixed(2)} GB';

  @override
  Widget build(BuildContext context) {
    if (account.profile == null || !account.relayUsageSupported) {
      return const SizedBox.shrink();
    }
    final usage = account.relayUsage, s = context.strings;
    final colors = AppColors.of(context);
    final failed = account.relayUsageError != null;
    final warning = usage != null && usage.fraction >= .8;
    final critical = usage != null && usage.fraction >= .95;
    return Padding(
      key: const ValueKey('relay-usage'),
      padding: const EdgeInsets.only(top: AppSpace.section),
      child: AppGroup(
        header: s.relayUsageTitle,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (account.relayUsageLoading)
                  const LinearProgressIndicator(minHeight: 2),
                if (usage != null) ...[
                  Text(
                    s.relayUsageAmounts(
                      _amount(usage.usedBytes),
                      _amount(usage.limitBytes),
                    ),
                    style: AppText.sectionTitle.copyWith(
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: usage.fraction,
                    color: critical
                        ? colors.failed.main
                        : warning
                        ? colors.waiting.main
                        : colors.textPrimary,
                    backgroundColor: colors.surface2,
                  ),
                  const SizedBox(height: 8),
                  Text(s.relayUsageRemaining(_amount(usage.remainingBytes))),
                  Text(
                    s.relayUsageReset(
                      '${DateFormat.yMd(Localizations.localeOf(context).toLanguageTag()).add_Hm().format(usage.periodEnd)} UTC',
                    ),
                    style: AppText.meta.copyWith(color: colors.textSecondary),
                  ),
                  if (warning) ...[
                    const SizedBox(height: 8),
                    Text(
                      usage.exhausted
                          ? s.relayUsageExhausted
                          : s.relayUsageWarning,
                      style: TextStyle(
                        color: critical
                            ? colors.failed.text
                            : colors.waiting.text,
                      ),
                    ),
                  ],
                ],
                if (failed || usage == null && !account.relayUsageLoading)
                  Text(s.relayUsageUnavailable),
                const SizedBox(height: 8),
                Text(
                  s.relayUsageHint,
                  style: AppText.meta.copyWith(color: colors.textSecondary),
                ),
                if (failed)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: account.relayUsageLoading
                          ? null
                          : () => account.refreshRelayUsage().catchError(
                              (Object _) => null,
                            ),
                      child: Text(s.refresh),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
