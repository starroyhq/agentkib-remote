import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/group.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'policy_labels.dart';

const claudeApprovalModes = ['default', 'plan', 'acceptEdits', 'auto'];
const devinApprovalModes = ['accept-edits', 'auto', 'smart', 'dangerous'];
const antigravityApprovalModes = ['default', 'accept-edits', 'auto', 'plan'];

List<NamedOption> approvalOptions(
  BuildContext context,
  String agent,
  SettingsOptions options, {
  required bool usesPermissionMode,
}) {
  final s = context.strings;
  final locale = Localizations.localeOf(context);
  if (usesPermissionMode) {
    return [
      for (final option in options.permissionModes)
        if (switch (agent) {
          'claude-code' => claudeApprovalModes.contains(option.id),
          'devin' => devinApprovalModes.contains(option.id),
          _ => antigravityApprovalModes.contains(option.id),
        })
          NamedOption.fromJson({
            ...option.json,
            'name': switch (agent) {
              'claude-code' =>
                claudePermissionLabel(option.id, locale) ?? option.name,
              'devin' => s.devinPermissionName(option.id),
              _ => s.antigravityPermissionName(option.id),
            },
          }),
    ];
  }
  final policies = localizedPolicies(options.policies, locale);
  if (agent != 'codex') return policies;
  // The host projects the three Codex presets. Use their native menu order
  // while leaving future registered presets in the order reported by the host.
  const ordered = [
    'workspace-write-on-request',
    'workspace-write-auto-review',
    'full-access-on-request',
  ];
  return [
    for (final id in ordered)
      for (final option in policies)
        if (option.id == id) option,
    ...policies.where((option) => !ordered.contains(option.id)),
  ];
}

class ApprovalPanel extends StatelessWidget {
  const ApprovalPanel({
    super.key,
    required this.agent,
    required this.current,
    required this.options,
    required this.notices,
    required this.unsupported,
    required this.onChoose,
    required this.enabled,
  });

  final String agent;
  final String? current;
  final List<NamedOption> options;
  final List<Widget> notices;
  final bool unsupported;
  final ValueChanged<NamedOption>? onChoose;
  final bool Function(NamedOption) enabled;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    return AppSheetPage(
      key: const ValueKey('composer-approval-sheet'),
      title: s.approvalSheetTitle,
      footer: const SizedBox.shrink(),
      children: [
        ...notices,
        if (unsupported) Text(s.unsupported),
        if (options.isNotEmpty)
          AppGroup(
            children: [
              for (final option in options)
                _ApprovalChoice(
                  key: ValueKey('composer-approval:${option.id}'),
                  option: option,
                  selected: option.id == current,
                  risky: isRiskyPermission(agent, option.id),
                  onTap: onChoose != null && enabled(option)
                      ? () => onChoose!(option)
                      : null,
                ),
            ],
          ),
      ],
    );
  }
}

class _ApprovalChoice extends StatelessWidget {
  const _ApprovalChoice({
    super.key,
    required this.option,
    required this.selected,
    required this.risky,
    this.onTap,
  });

  final NamedOption option;
  final bool selected;
  final bool risky;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final color = onTap == null && !selected
        ? colors.textTertiary
        : risky
        ? colors.waiting.text
        : colors.textPrimary;
    final icon = switch (option.id) {
      'workspace-write-on-request' => Icons.front_hand_outlined,
      'workspace-write-auto-review' => Icons.verified_user_outlined,
      _ when risky => Icons.gpp_maybe_outlined,
      _ => Icons.shield_outlined,
    };
    return Semantics(
      selected: selected,
      enabled: onTap != null,
      button: true,
      child: Material(
        color: selected && risky ? colors.waiting.soft : colors.surface2,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            child: Row(
              children: [
                Icon(icon, size: 20, color: color),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    option.name,
                    style: AppText.rowTitle.copyWith(color: color),
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 12),
                  ExcludeSemantics(
                    child: Icon(Icons.check, size: 20, color: color),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
