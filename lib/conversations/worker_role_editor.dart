import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/form_fields.dart';
import '../ui/tokens.dart';
import 'project_agent_reasons.dart';
import 'worker_role_presets.dart';

/// Edits or clears a Worker's role with formal job-title presets, a
/// single-line label (`1–48`), and a multiline description (`1–1200`).
class WorkerRoleEditor extends StatefulWidget {
  const WorkerRoleEditor({
    super.key,
    required this.workerSessionId,
    required this.workerName,
    required this.initialRole,
    required this.busy,
    required this.editable,
    required this.onSave,
    required this.onClear,
    required this.onCancel,
    this.onDirtyChanged,
    this.failure,
    this.recoveryAction,
  });

  final String workerSessionId;
  final String workerName;
  final WorkerRole? initialRole;
  final bool busy;
  final bool editable;
  final Future<void> Function(WorkerRoleInput role) onSave;
  final Future<void> Function() onClear;
  final VoidCallback onCancel;
  final ValueChanged<bool>? onDirtyChanged;
  final ProjectAgentFailure? failure;
  final Widget? recoveryAction;

  @override
  State<WorkerRoleEditor> createState() => _WorkerRoleEditorState();
}

class _WorkerRoleEditorState extends State<WorkerRoleEditor> {
  late final TextEditingController _labelController;
  late final TextEditingController _descriptionController;
  bool _dirty = false;

  bool get _hasUnsavedChanges =>
      _labelController.text != (widget.initialRole?.label ?? '') ||
      _descriptionController.text != (widget.initialRole?.description ?? '');

  void _reportDirty() {
    final next = _hasUnsavedChanges;
    if (next == _dirty) return;
    _dirty = next;
    widget.onDirtyChanged?.call(next);
  }

  @override
  void initState() {
    super.initState();
    _labelController = TextEditingController(
      text: widget.initialRole?.label ?? '',
    );
    _descriptionController = TextEditingController(
      text: widget.initialRole?.description ?? '',
    );
  }

  @override
  void didUpdateWidget(covariant WorkerRoleEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workerSessionId != widget.workerSessionId) {
      _labelController.text = widget.initialRole?.label ?? '';
      _descriptionController.text = widget.initialRole?.description ?? '';
    }
    _reportDirty();
  }

  @override
  void dispose() {
    _labelController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  void _applyPreset(WorkerRolePreset preset) {
    setState(() {
      _labelController.text = sanitizeSingleLineRoleLabel(preset.label);
      _descriptionController.text = preset.description;
    });
    _reportDirty();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final locale = Localizations.localeOf(context);
    final presets = workerRolePresets(locale);
    final labelText = _labelController.text;
    final descriptionText = _descriptionController.text;
    final trimmedLabel = sanitizeSingleLineRoleLabel(labelText).trim();
    final trimmedDescription = descriptionText.trim();
    final validated = validateWorkerRoleDraft(labelText, descriptionText);
    final disabled = widget.busy || !widget.editable;
    final labelTooLong = trimmedLabel.length > WorkerRoleLimits.labelMax;
    final descriptionTooLong =
        trimmedDescription.length > WorkerRoleLimits.descriptionMax;

    OutlineInputBorder border([Color? color]) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadius.md),
      borderSide: color == null
          ? BorderSide(color: colors.separator)
          : BorderSide(color: color, width: 1.5),
    );

    return Column(
      key: ValueKey('worker-role-editor-${widget.workerSessionId}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FieldLabel(s.projectAgentRolePresetsLabel),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final preset in presets)
              _PresetChip(
                key: ValueKey('worker-role-preset-${preset.id}'),
                label: preset.label,
                selected:
                    trimmedLabel == preset.label &&
                    trimmedDescription == preset.description,
                onTap: disabled ? null : () => _applyPreset(preset),
              ),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(child: FieldLabel(s.projectAgentRoleLabelField)),
            Text(
              '${trimmedLabel.length}/${WorkerRoleLimits.labelMax}',
              key: const ValueKey('worker-role-label-counter'),
              style: AppText.meta.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
                color: labelTooLong ? colors.failed.text : colors.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('worker-role-label-input'),
          controller: _labelController,
          enabled: !disabled,
          maxLines: 1,
          textInputAction: TextInputAction.next,
          inputFormatters: [
            TextInputFormatter.withFunction((oldValue, newValue) {
              final clean = sanitizeSingleLineRoleLabel(newValue.text);
              if (clean == newValue.text) return newValue;
              final offset = newValue.selection.extentOffset.clamp(
                0,
                clean.length,
              );
              return TextEditingValue(
                text: clean,
                selection: TextSelection.collapsed(offset: offset),
              );
            }),
          ],
          onChanged: (_) {
            setState(() {});
            _reportDirty();
          },
          style: TextStyle(fontSize: 16, color: colors.textPrimary),
          decoration: InputDecoration(
            hintText: s.projectAgentRoleLabelPlaceholder,
            hintStyle: TextStyle(fontSize: 16, color: colors.textTertiary),
            filled: true,
            fillColor: colors.surface,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            border: border(labelTooLong ? colors.failed.main : null),
            enabledBorder: border(labelTooLong ? colors.failed.main : null),
            focusedBorder: border(
              labelTooLong ? colors.failed.main : colors.prominent,
            ),
            disabledBorder: border(),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(child: FieldLabel(s.projectAgentRoleDescriptionField)),
            Text(
              '${trimmedDescription.length}/${WorkerRoleLimits.descriptionMax}',
              key: const ValueKey('worker-role-description-counter'),
              style: AppText.meta.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
                color: descriptionTooLong
                    ? colors.failed.text
                    : colors.textSecondary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('worker-role-description-input'),
          controller: _descriptionController,
          enabled: !disabled,
          minLines: 4,
          maxLines: 8,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          onChanged: (_) {
            setState(() {});
            _reportDirty();
          },
          style: TextStyle(fontSize: 15, height: 1.45, color: colors.textPrimary),
          decoration: InputDecoration(
            hintText: s.projectAgentRoleDescriptionPlaceholder,
            hintStyle: TextStyle(fontSize: 15, color: colors.textTertiary),
            filled: true,
            fillColor: colors.surface,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            border: border(descriptionTooLong ? colors.failed.main : null),
            enabledBorder: border(
              descriptionTooLong ? colors.failed.main : null,
            ),
            focusedBorder: border(
              descriptionTooLong ? colors.failed.main : colors.prominent,
            ),
            disabledBorder: border(),
          ),
        ),
        if (widget.failure case final failure?) ...[
          const SizedBox(height: 14),
          ProjectAgentFailureBanner(
            failure: failure,
            recoveryAction: widget.recoveryAction,
          ),
        ],
        const SizedBox(height: 18),
        FilledButton(
          key: const ValueKey('worker-role-save'),
          onPressed: disabled || validated == null
              ? null
              : () => widget.onSave(validated),
          child: Text(s.save),
        ),
        if (widget.initialRole != null) ...[
          const SizedBox(height: 10),
          OutlinedButton(
            key: const ValueKey('worker-role-clear'),
            style: OutlinedButton.styleFrom(
              foregroundColor: disabled ? null : colors.failed.text,
              side: disabled
                  ? null
                  : BorderSide(color: colors.failed.main.withValues(alpha: .45)),
            ),
            onPressed: disabled
                ? null
                : () async {
                    if (await confirmAction(
                          context,
                          s.projectAgentRoleClear,
                          s.projectAgentRoleClearConfirm(widget.workerName),
                          destructive: true,
                          confirmLabel: s.projectAgentRoleClear,
                        ) &&
                        mounted) {
                      await widget.onClear();
                    }
                  },
            child: Text(s.projectAgentRoleClear),
          ),
        ],
        const SizedBox(height: 10),
        TextButton(
          key: const ValueKey('worker-role-cancel'),
          onPressed: widget.busy ? null : widget.onCancel,
          child: Text(s.cancel),
        ),
      ],
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final enabled = onTap != null;
    final background = selected ? colors.prominent : colors.surface;
    final foreground = !enabled
        ? colors.textTertiary
        : selected
        ? colors.onProminent
        : colors.textPrimary;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      child: Material(
        color: background,
        shape: StadiumBorder(
          side: BorderSide(
            color: selected ? colors.prominent : colors.separator,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              label,
              style: AppText.rowSubtitle.copyWith(
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact inline failure alert showing the short reason phrase and an optional
/// phone-available recovery action (never desktop-only guidance, U35).
class ProjectAgentFailureBanner extends StatelessWidget {
  const ProjectAgentFailureBanner({
    super.key,
    required this.failure,
    this.recoveryAction,
  });

  final ProjectAgentFailure failure;
  final Widget? recoveryAction;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final tone = failure.outcomeUnknown
        ? colors.status(StatusTone.verify)
        : colors.failed;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        key: const ValueKey('project-agent-failure'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: tone.main.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Icon(
              failure.outcomeUnknown
                  ? Icons.help_outline
                  : Icons.error_outline,
              size: AppIconSize.small,
              color: tone.main,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                failure.phrase,
                style: AppText.rowSubtitle.copyWith(
                  fontWeight: FontWeight.w500,
                  color: tone.text,
                ),
              ),
            ),
            if (recoveryAction != null) ...[
              const SizedBox(width: 8),
              recoveryAction!,
            ],
          ],
        ),
      ),
    );
  }
}
