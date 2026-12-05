import 'package:agentkib_client/agentkib_client.dart';

import 'approval_panel.dart';

/// A draft sends only writable fields the user actually changed. Claude's
/// empty effort means inherit (null); Codex has no equivalent wire operation.
class AdvancedSettingsDraft {
  AdvancedSettingsDraft(
    this.settings, {
    required this.claude,
    this.devin = false,
    this.antigravity = false,
  }) {
    final selected = settings.selected;
    final current = settings.current;
    model = selected?.modelId ?? current.modelId ?? '';
    model =
        settings.options.models
            .where((v) => v.id == model || v.resolvedModel == model)
            .firstOrNull
            ?.id ??
        model;
    effort = claude && selected?.json.containsKey('effort') == true
        ? selected?.effort ?? ''
        : selected?.effort ?? current.effort ?? '';
    mode = selected?.mode ?? current.mode ?? '';
    policy = selected?.policyId ?? current.policyId ?? '';
    tier = selected?.serviceTierId ?? current.serviceTierId ?? '';
    permission = selected?.permissionMode ?? current.permissionMode ?? '';
  }
  final SessionSettings settings;
  final bool claude;
  // Devin and Antigravity use provider permission modes.
  final bool devin;
  final bool antigravity;
  late String model, effort, mode, policy, tier, permission;
  final edited = <String>{};
  bool writable(String key) => settings.writable[key]?.available == true;
  ModelOption? get modelOption =>
      settings.options.models.where((v) => v.id == model).firstOrNull;
  void setModel(String value) {
    model = value;
    edited.add('model');
    if (modelOption?.efforts.contains(effort) != true) {
      effort = modelOption?.defaultEffort ?? '';
      edited.add('effort');
    }
    if (tier.isNotEmpty && modelOption?.serviceTierIds.contains(tier) != true) {
      tier = '';
      edited.add('serviceTier');
    }
  }

  bool _claudePermissionSelectable(String id) {
    if (!claudeApprovalModes.contains(id)) return false;
    final reported = settings.options.permissionModes
        .where((v) => v.id == id)
        .firstOrNull;
    if (id == 'auto') return reported != null && reported.available;
    return reported == null || reported.available;
  }

  /// Uses the latest host values and keeps edits for fields still in the draft.
  AdvancedSettingsDraft follow(
    SessionSettings next, {
    Set<String> submitted = const {},
  }) {
    final updated = AdvancedSettingsDraft(
      next,
      claude: claude,
      devin: devin,
      antigravity: antigravity,
    );
    updated.edited.addAll(edited.difference(submitted));
    if (updated.edited.contains('model')) updated.model = model;
    if (updated.edited.contains('effort')) updated.effort = effort;
    if (updated.edited.contains('mode')) updated.mode = mode;
    if (updated.edited.contains('policy')) updated.policy = policy;
    if (updated.edited.contains('serviceTier')) updated.tier = tier;
    if (updated.edited.contains('permissionMode')) {
      updated.permission = permission;
    }
    return updated;
  }

  bool _offered(List<NamedOption> options, String id) =>
      id.isNotEmpty &&
      options.any((option) => option.id == id && option.available);

  JsonMap parameters({bool clearUnsetSpeed = false}) => {
    if (edited.contains('model') &&
        writable('model') &&
        _offered(settings.options.models, model))
      'model': model,
    if (edited.contains('effort') &&
        writable('effort') &&
        (claude && effort.isEmpty ||
            modelOption?.available == true &&
                modelOption!.efforts.contains(effort)))
      'effort': effort.isEmpty ? null : effort,
    if (!claude &&
        !devin &&
        !antigravity &&
        edited.contains('mode') &&
        writable('mode') &&
        _offered(settings.options.collaborationModes, mode))
      'mode': mode,
    if (!claude &&
        !devin &&
        !antigravity &&
        edited.contains('policy') &&
        writable('policy') &&
        _offered(settings.options.policies, policy))
      'policyId': policy,
    if (!claude &&
        !devin &&
        !antigravity &&
        edited.contains('serviceTier') &&
        writable('serviceTier') &&
        (clearUnsetSpeed && tier.isEmpty ||
            _offered(settings.options.serviceTiers, tier) &&
                (modelOption?.serviceTierIds.isNotEmpty != true ||
                    modelOption!.serviceTierIds.contains(tier))))
      'serviceTierId': tier.isEmpty ? null : tier,
    if (edited.contains('permissionMode') &&
        writable('permissionMode') &&
        (claude && _claudePermissionSelectable(permission) ||
            (devin && devinApprovalModes.contains(permission) ||
                    antigravity &&
                        antigravityApprovalModes.contains(permission)) &&
                _offered(settings.options.permissionModes, permission)))
      'permissionMode': permission,
  };
}
