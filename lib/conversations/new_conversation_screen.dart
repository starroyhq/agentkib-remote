import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../account/account_repository.dart';
import '../account/account_strings.dart';
import '../account/computer_names.dart';
import '../core/preferences.dart';
import '../core/providers.dart';
import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/menu_icons.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';
import 'chat_composer.dart';
import 'conversation_screen.dart'
    show ConversationLaunch, attachmentMime;
import 'photo_copies.dart';
import 'photo_picking.dart';
import 'policy_labels.dart';

/// Agents available when starting a new conversation, in menu order.
const newSessionAgents = <String>[
  'codex',
  'claude-code',
  'deepseek-harness',
  'devin',
  'antigravity',
];

/// Agents that start a session with its first message, sent once with it.
bool promptAtCreateAgent(String agent) =>
    agent == 'devin' || agent == 'antigravity';

/// Whether a permission/policy choice requires full device access on the host.
bool newSessionRequiresFullAccess(String agent, String? policy, String? mode) =>
    policy != null &&
        (agent != 'codex' || policy != 'workspace-write-on-request') ||
    agent == 'devin' && const {'smart', 'dangerous'}.contains(mode) ||
    agent == 'antigravity' && mode == 'auto';

const _permissionFailures = {
  'create-permission-unconfirmed',
  'dsh-create-permission-selection-unsupported',
  'dsh-create-permission-not-applied',
  'invalid-policy',
  'unsupported_policy',
  'unsupported_permission_mode',
};

const _antigravityPermissions = ['default', 'accept-edits', 'auto', 'plan'];
const _devinPermissions = ['accept-edits', 'auto', 'smart', 'dangerous'];
const _claudePermissions = ['default', 'plan', 'acceptEdits', 'auto'];
const _codexPolicies = {
  'workspace-write-on-request',
  'workspace-write-auto-review',
  'full-access-on-request',
};

/// 3-tier default priority for Agent:
/// 1. context where "+" was tapped (filter / quick start)
/// 2. last created on this computer
/// 3. first available agent
String? resolveNewSessionAgent({
  String? contextAgent,
  String? rememberedAgent,
  List<String> availableAgents = newSessionAgents,
}) {
  if (availableAgents.contains(contextAgent)) return contextAgent;
  if (availableAgents.contains(rememberedAgent)) return rememberedAgent;
  return availableAgents.firstOrNull;
}

List<String> _enabledNewSessionAgents(HostRepository host) {
  final disabled = host.access?.disabledProviderIds;
  if (disabled == null || disabled.isEmpty) return newSessionAgents;
  return newSessionAgents.where((agent) => !disabled.contains(agent)).toList();
}

bool allSessionProvidersDisabled(HostRepository host) {
  final disabled = host.access?.disabledProviderIds;
  return disabled != null && newSessionAgents.every(disabled.contains);
}

/// 3-tier default priority for Workspace:
/// explicit user pick -> context where "+" was tapped -> last created on this
/// computer -> first available workspace.
String? resolveNewSessionWorkspace(
  List<WorkspaceSummary> workspaces, {
  String? explicitWorkspace,
  String? contextWorkspace,
  String? rememberedWorkspace,
}) {
  bool valid(String? id) =>
      id != null && workspaces.any((item) => item.id == id);
  if (valid(explicitWorkspace)) return explicitWorkspace;
  if (valid(contextWorkspace)) return contextWorkspace;
  if (valid(rememberedWorkspace)) return rememberedWorkspace;
  return workspaces.isEmpty ? null : workspaces.first.id;
}

/// The normal Create action, shared by the catalog and the home quick starts.
bool canCreateConversation(HostRepository host) =>
    host.client?.supportsControl == true &&
    host.access?.approved == true &&
    host.access?.experimentalEnabled == true &&
    host.access?.device?.manage == true &&
    !host.catalogIsStale &&
    !host.catalogIsCached &&
    host.routeState != ConnectionRouteState.recovering &&
    !host.busy &&
    host.pending.isEmpty &&
    !allSessionProvidersDisabled(host);

/// Opens the full-screen empty new-session page from either Home or Catalog.
/// [agent] and [workspaceId] supply tier-1 context defaults.
Future<void> createConversation(
  BuildContext context,
  HostRepository host, {
  String? agent,
  String? workspaceId,
  ValueChanged<bool>? onCreating,
}) async {
  if (host.client == null || !canCreateConversation(host)) return;
  final created = await Navigator.of(context, rootNavigator: true)
      .push<_CreatedConversation>(
    MaterialPageRoute<_CreatedConversation>(
      builder: (_) => NewConversationScreen(
        initialAgent: agent,
        initialWorkspace: workspaceId,
      ),
    ),
  );
  if (created == null) return;
  // The form passed its photos on; the conversation takes them over once it
  // uploads them, so let go here of those it never gets.
  var launched = false;
  try {
    if (!context.mounted) return;
    await _openCreated(
      context,
      host,
      created,
      onCreating,
      () => launched = true,
    );
  } finally {
    if (!launched) {
      for (final image in created.values.images) {
        unawaited(PhotoCopies.takeOver(image.path));
      }
    }
  }
}

Future<void> _openCreated(
  BuildContext context,
  HostRepository host,
  _CreatedConversation created,
  ValueChanged<bool>? onCreating,
  VoidCallback launched,
) async {
  bool owns() =>
      context.mounted &&
      host.generation == created.epoch &&
      identical(created.client, host.client) &&
      host.access?.bootId == created.bootId &&
      host.access?.device?.id == created.deviceId;
  if (!owns()) return;
  onCreating?.call(true);
  try {
    final values = created.values;
    final sessionId = created.sessionId;
    final session =
        host.catalog?.sessions
            .where((session) => session.id == sessionId)
            .firstOrNull ??
        SessionSummary.fromJson({
          'id': sessionId,
          'workspace_id': values.workspace,
          'agent': values.agent,
          'title': context.strings.newSession,
          'availability': 'readable',
        });
    final message = values.message.trim();
    final launch =
        values.withFirstMessage || (message.isEmpty && values.images.isEmpty)
        ? null
        : ConversationLaunch(
            session,
            firstMessage: message,
            firstImages: values.images,
          );
    context.push(
      '/conversation/${Uri.encodeComponent(session.id)}',
      extra: launch ?? session,
    );
    if (launch != null) launched();
  } finally {
    if (context.mounted && owns()) {
      unawaited(host.refreshPending().catchError((Object _) {}));
    }
    if (context.mounted) onCreating?.call(false);
  }
}

class _NewConversation {
  const _NewConversation({
    required this.agent,
    required this.workspace,
    required this.message,
    this.model,
    this.effort,
    this.permission,
    this.policyId,
    this.messageTextLimitBytes,
    required this.withFirstMessage,
    this.preset,
    this.images = const [],
  });
  final String agent, workspace, message;
  final String? model, effort, permission, policyId;
  final bool withFirstMessage;
  final List<XFile> images;
  final String? preset;
  final int? messageTextLimitBytes;
}

class _CreatedConversation {
  const _CreatedConversation({
    required this.values,
    required this.sessionId,
    required this.epoch,
    required this.client,
    required this.bootId,
    required this.deviceId,
  });
  final _NewConversation values;
  final String sessionId;
  final int epoch;
  final AgentKibClient client;
  final String? bootId, deviceId;
}

class _ComputerOption {
  const _ComputerOption({
    required this.address,
    required this.name,
    this.fromAccount = false,
  });
  final String address;
  final String name;
  final bool fromAccount;
}

class _PickedImage {
  const _PickedImage({required this.file, this.previewBytes});
  final XFile file;
  final Uint8List? previewBytes;
}

/// Full-screen empty new-session page: blank body with bottom composer,
/// Workspace & Agent capsules (plus Computer capsule when multiple computers
/// are available) above the composer, and Permission + Model/Effort inside the
/// composer toolbar. Sending creates the session directly.
class NewConversationScreen extends ConsumerStatefulWidget {
  const NewConversationScreen({
    super.key,
    this.initialAgent,
    this.initialWorkspace,
  });

  final String? initialAgent;
  final String? initialWorkspace;

  @override
  ConsumerState<NewConversationScreen> createState() =>
      _NewConversationScreenState();
}

class _NewConversationScreenState extends ConsumerState<NewConversationScreen> {
  static const _maxImages = photoPickLimit;

  late AgentKibClient? _client;
  late int _epoch;
  String? _bootId, _deviceId;

  late String _agent;
  String? _explicitWorkspace;
  String? _permission, _model, _effort, _preset;
  bool _permissionUserChosen = false;
  bool _initialContextActive = true;
  bool _recoveringAgent = false;
  final _unavailableDefaults = <String>{};
  bool _switchingComputer = false;
  bool _submitting = false;
  bool _outcomeUnknown = false;
  Object? _submitError;

  final _message = TextEditingController();
  final _images = <_PickedImage>[];
  final _options = <(String, String?), Future<ManagedOptions>>{};

  @override
  void initState() {
    super.initState();
    final host = ref.read(hostProvider);
    final prefs = ref.read(preferencesProvider);
    _captureOwnership(host);
    final remembered = prefs.newSessionDefaultsFor(host.current?.address);
    _recoveringAgent = _defaultWasDisabled(
      host,
      remembered,
      widget.initialAgent,
    );
    _agent =
        _resolveAgent(host, remembered, contextAgent: widget.initialAgent) ??
        newSessionAgents.first;
    _applyRememberedAgentDefaults(remembered?.forAgent(_agent));
  }

  void _captureOwnership(HostRepository host) {
    _client = host.client;
    _epoch = host.generation;
    _bootId = host.access?.bootId;
    _deviceId = host.access?.device?.id;
  }

  bool _owns(HostRepository host) =>
      mounted &&
      !_switchingComputer &&
      _client != null &&
      host.generation == _epoch &&
      identical(_client, host.client) &&
      host.access?.bootId == _bootId &&
      host.access?.device?.id == _deviceId;

  void _applyRememberedAgentDefaults(NewSessionAgentDefaults? saved) {
    _permission = saved?.permission;
    _model = saved?.model;
    _effort = saved?.effort;
    _preset = saved?.preset;
    _permissionUserChosen = false;
  }

  /// Set once the photos were passed on to the created conversation.
  var _handedOff = false;

  @override
  void dispose() {
    if (!_handedOff) {
      for (final item in _images) {
        unawaited(PhotoCopies.release(item.file.path));
      }
    }
    _message.dispose();
    super.dispose();
  }

  Future<ManagedOptions> _load(
    HostRepository host,
    String agent, [
    String? workspaceId,
  ]) {
    final client = _client;
    if (client == null) {
      return Future<ManagedOptions>.error(
        const ApiException('connection_closed'),
      );
    }
    return _options.putIfAbsent((agent, workspaceId), () async {
      final value = await client.managedOptions(
        agent: agent,
        workspaceId: workspaceId,
      );
      if (workspaceId == null && identical(host.client, client)) {
        host.rememberManagedOptions(agent, value);
      }
      return value;
    });
  }

  List<_ComputerOption> _computers(
    BuildContext context,
    HostRepository host,
    AccountRepository account,
  ) {
    final s = context.strings;
    final list = <_ComputerOption>[];
    final seen = <String>{};
    void addSaved(SavedHost item) {
      final key = normalizeComputerPreferenceKey(item.address);
      if (seen.add(key)) {
        list.add(
          _ComputerOption(
            address: item.address,
            name: context.computerName(item),
          ),
        );
      }
    }

    if (host.current case final current?) addSaved(current);
    for (final saved in host.saved) {
      addSaved(saved);
    }
    if (account.profile != null && account.hasDeviceDirectory) {
      for (final device in account.cachedDevices) {
        final uri = device.connectionUri;
        if (device.revoked || uri == null) continue;
        final key = normalizeComputerPreferenceKey(uri.toString());
        if (seen.add(key)) {
          list.add(
            _ComputerOption(
              address: uri.toString(),
              name: s.accountDeviceName(device),
              fromAccount: true,
            ),
          );
        }
      }
    }
    return list;
  }

  Future<void> _switchComputer(
    HostRepository host,
    _ComputerOption target,
  ) async {
    if (_submitting || _switchingComputer) return;
    final currentKey = host.current == null
        ? null
        : normalizeComputerPreferenceKey(host.current!.address);
    final targetKey = normalizeComputerPreferenceKey(target.address);
    if (currentKey == targetKey) return;
    setState(() {
      _switchingComputer = true;
      _submitError = null;
      _outcomeUnknown = false;
    });
    try {
      await host.connect(target.address, name: target.name);
      if (!mounted) return;
      final prefs = ref.read(preferencesProvider);
      final remembered = prefs.newSessionDefaultsFor(host.current?.address);
      setState(() {
        _captureOwnership(host);
        _initialContextActive = false;
        _explicitWorkspace = null;
        _options.clear();
        _unavailableDefaults.clear();
        _recoveringAgent = _defaultWasDisabled(host, remembered, null);
        _agent = _resolveAgent(host, remembered) ?? _agent;
        _applyRememberedAgentDefaults(remembered?.forAgent(_agent));
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _submitError = error);
    } finally {
      if (mounted) setState(() => _switchingComputer = false);
    }
  }

  bool _defaultWasDisabled(
    HostRepository host,
    NewSessionDefaults? remembered,
    String? contextAgent,
  ) {
    final disabled = host.access?.disabledProviderIds;
    final enabled = _enabledNewSessionAgents(host);
    if (enabled.contains(contextAgent)) return false;
    return disabled?.contains(contextAgent) == true ||
        disabled?.contains(remembered?.agent) == true;
  }

  /// An enabled Agent may not be installed. Only a policy-driven fallback
  /// tries other enabled Agents, one at a time, when availability is confirmed.
  bool _tryNextDefault(
    HostRepository host,
    NewSessionDefaults? remembered,
    List<String> enabled,
  ) {
    if (!_recoveringAgent || _submitting) return false;
    final current = _agent;
    final next = enabled
        .where(
          (agent) => agent != current && !_unavailableDefaults.contains(agent),
        )
        .firstOrNull;
    if (next == null) return false;
    final epoch = _epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _agent != current ||
          _epoch != epoch ||
          !_owns(host) ||
          !_recoveringAgent ||
          !_enabledNewSessionAgents(host).contains(next)) {
        return;
      }
      setState(() {
        _unavailableDefaults.add(current);
        _agent = next;
        _applyRememberedAgentDefaults(remembered?.forAgent(next));
      });
    });
    return true;
  }

  String? _resolveAgent(
    HostRepository host,
    NewSessionDefaults? remembered, {
    String? contextAgent,
  }) {
    final enabled = _enabledNewSessionAgents(host);
    final choice = resolveNewSessionAgent(
      contextAgent: contextAgent,
      rememberedAgent: remembered?.agent,
      availableAgents: enabled,
    );
    if (host.access?.disabledProviderIds.isNotEmpty != true ||
        choice == contextAgent ||
        choice == remembered?.agent) {
      return choice;
    }
    // Prefer already confirmed create options when falling back from a
    // disabled preference. The selected Agent still gets the usual probe.
    return enabled
            .where(
              (agent) => host.cachedManagedOptions(agent)?.available == true,
            )
            .firstOrNull ??
        choice;
  }

  void _selectAgent(HostRepository host, String value, {String? preset}) {
    if (!_enabledNewSessionAgents(host).contains(value)) return;
    final prefs = ref.read(preferencesProvider);
    final remembered = prefs.newSessionDefaultsFor(host.current?.address);
    setState(() {
      final changed = _agent != value;
      _recoveringAgent = false;
      _unavailableDefaults.clear();
      _agent = value;
      if (changed) {
        _applyRememberedAgentDefaults(remembered?.forAgent(value));
      }
      if (preset != null) {
        _preset = preset;
      }
      _submitError = null;
      _outcomeUnknown = false;
    });
  }

  void _selectWorkspace(String value) {
    setState(() {
      if (_explicitWorkspace != value) {
        _explicitWorkspace = value;
        _submitError = null;
        _outcomeUnknown = false;
      }
    });
  }

  Future<void> _addImages(BuildContext anchor) async {
    final s = context.strings;
    final selectedAgent = _agent;
    final choice = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: anchor,
      semanticLabel: s.addImages,
      fitContent: true,
      items: [
        LiquidGlassMenuItem(
          value: 'create-photo',
          label: s.photo,
          icon: Icons.image_outlined,
          sfSymbol: 'photo',
        ),
        LiquidGlassMenuItem(
          value: 'create-camera',
          label: s.takePhoto,
          icon: Icons.photo_camera_outlined,
          sfSymbol: 'camera',
        ),
      ],
    );
    if (!mounted || selectedAgent != _agent || choice == null) return;
    final picked = await perform(context, () async {
      final photos = await pickPhotos(
        ImagePicker(),
        camera: choice == 'create-camera',
        limit: _maxImages - _images.length,
      );
      final result = <_PickedImage>[];
      for (final photo in photos) {
        Uint8List? bytes;
        if (photo.path.isEmpty || !File(photo.path).existsSync()) {
          try {
            bytes = await photo.readAsBytes();
          } catch (_) {
            bytes = null;
          }
        }
        result.add(_PickedImage(file: photo, previewBytes: bytes));
      }
      return result;
    });
    if (!mounted ||
        selectedAgent != _agent ||
        picked == null ||
        picked.isEmpty) {
      for (final item in picked ?? const <_PickedImage>[]) {
        unawaited(PhotoCopies.release(item.file.path));
      }
      return;
    }
    final room = _maxImages - _images.length;
    for (final item in picked.skip(room)) {
      unawaited(PhotoCopies.release(item.file.path));
    }
    setState(() {
      _images.addAll(picked.take(room));
      _submitError = null;
    });
  }

  Future<void> _openPermissionMenu(
    BuildContext anchor, {
    required List<({NamedOption option, bool enabled, String name})> entries,
    required String? current,
  }) async {
    final s = context.strings;
    final colors = AppColors.of(context);
    final chosen = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: anchor,
      semanticLabel: s.permission,
      fitContent: true,
      items: [
        LiquidGlassMenuItem<String>(
          value: 'create-permission:',
          label: s.inherit,
          selected: current == null || current.isEmpty,
        ),
        for (final entry in entries)
          () {
            final showRisky =
                entry.enabled && isRiskyPermission(_agent, entry.option.id);
            return LiquidGlassMenuItem<String>(
              value: 'create-permission:${entry.option.id}',
              label: entry.name,
              icon: showRisky ? Icons.warning_amber_rounded : null,
              iconPng: showRisky ? riskyMenuIconPng(colors.waiting.main) : null,
              enabled: entry.enabled,
              selected: current == entry.option.id,
            );
          }(),
      ],
    );
    if (!mounted || chosen == null) return;
    final next = chosen.substring('create-permission:'.length);
    setState(() {
      _permission = next.isEmpty ? null : next;
      _permissionUserChosen = true;
      _submitError = null;
    });
  }

  Future<void> _openModelMenu(
    BuildContext anchor, {
    required ManagedOptions options,
    required String? effectiveModel,
    required String? effectiveEffort,
    required List<String> efforts,
  }) async {
    final s = context.strings;
    final modelItems = <LiquidGlassMenuItem<String>>[
      LiquidGlassMenuItem<String>(
        value: 'create-model:',
        label: s.inherit,
        selected: effectiveModel == null,
      ),
      for (final item in options.models)
        LiquidGlassMenuItem<String>(
          value: 'create-model:${item.id}',
          label: item.name,
          selected: effectiveModel == item.id,
        ),
    ];
    final effortItems = efforts.isEmpty
        ? const <LiquidGlassMenuItem<String>>[]
        : <LiquidGlassMenuItem<String>>[
            LiquidGlassMenuItem<String>(
              value: 'create-effort:',
              label: '${s.effort}: ${s.inherit}',
              selected: effectiveEffort == null,
            ),
            for (final level in efforts)
              LiquidGlassMenuItem<String>(
                value: 'create-effort:$level',
                label: '${s.effort}: ${s.effortLabel(level)}',
                selected: effectiveEffort == level,
              ),
          ];
    final chosen = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: anchor,
      semanticLabel: s.model,
      fitContent: true,
      items: [
        ...modelItems,
        if (effortItems.isNotEmpty)
          LiquidGlassMenuItem<String>(
            value: 'section:effort',
            label: '',
            displayInline: true,
            children: effortItems,
          ),
      ],
    );
    if (!mounted || chosen == null) return;
    setState(() {
      if (chosen.startsWith('create-model:')) {
        final next = chosen.substring('create-model:'.length);
        _model = next.isEmpty ? null : next;
        final nextEfforts = _model == null
            ? const <String>[]
            : options.models
                      .where((item) => item.id == _model)
                      .firstOrNull
                      ?.efforts ??
                  const <String>[];
        if (_effort != null && !nextEfforts.contains(_effort)) {
          _effort = null;
        }
      } else if (chosen.startsWith('create-effort:')) {
        final next = chosen.substring('create-effort:'.length);
        _effort = next.isEmpty ? null : next;
      }
      _submitError = null;
    });
  }

  Future<void> _submit(
    HostRepository host,
    _NewConversation values, {
    required String? rememberPermission,
    required String? rememberPreset,
  }) async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _submitError = null;
      _outcomeUnknown = false;
    });
    try {
      if (!_owns(host) ||
          !canCreateConversation(host) ||
          host.access?.disabledProviderIds.contains(values.agent) == true) {
        throw const ApiException('operation_unavailable');
      }
      if (!validMessage(
        values.message,
        access: host.access,
        routeLimitBytes: values.messageTextLimitBytes,
      )) {
        throw const ApiException('invalid_message');
      }
      final client = _client!;
      final full = host.access?.device?.accessMode == 'full';
      if (!full &&
          newSessionRequiresFullAccess(
            values.agent,
            values.policyId,
            values.permission,
          )) {
        throw const ApiException('permission_denied');
      }
      final result = await client.managedAction(
        'create',
        agent: values.agent,
        workspaceId: values.workspace,
        model: values.model,
        effort: values.effort,
        permissionMode: values.permission,
        policyId: values.policyId,
        agentPreset: values.preset,
        prompt: values.withFirstMessage ? values.message.trim() : null,
      );
      if (!_owns(host)) throw const ApiException('connection_closed');
      if (!result.accepted || result.sessionId == null) {
        throw const ApiException(
          'outcome_unconfirmed',
          controlOutcome: 'unknown',
        );
      }
      if (values.agent != 'codex' &&
          values.policyId != null &&
          result.policyId != values.policyId) {
        throw const ApiException('create-permission-unconfirmed');
      }
      final address = host.current?.address;
      if (address != null && address.isNotEmpty) {
        await ref
            .read(preferencesProvider)
            .rememberNewSession(
              address: address,
              agent: values.agent,
              workspaceId: values.workspace,
              permission: rememberPermission,
              model: values.model,
              effort: values.effort,
              preset: rememberPreset,
            );
      }
      if (mounted && _owns(host)) {
        try {
          await host.refresh();
        } catch (_) {
          // A created session still opens with its returned id even if catalog refresh fails.
        }
      }
      if (!mounted || !_owns(host)) return;
      for (final image in values.images) {
        PhotoCopies.handOff(image.path);
      }
      _handedOff = true;
      Navigator.pop(
        context,
        _CreatedConversation(
          values: values,
          sessionId: result.sessionId!,
          epoch: _epoch,
          client: client,
          bootId: _bootId,
          deviceId: _deviceId,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      if (error case ApiException e) {
        _outcomeUnknown = e.outcomeUnknown;
        if (_permissionFailures.contains(e.code)) {
          _options.remove((values.agent, null));
          _options.remove((values.agent, values.workspace));
        }
      }
      setState(() => _submitError = error);
    } finally {
      if (mounted) setState(() => _submitting = false);
      if (_client != null && identical(_client, host.client)) {
        host.refreshPending().ignore();
      }
    }
  }

  String _shortPermissionLabel(
    BuildContext context, {
    required String? id,
    required bool policy,
    required List<NamedOption> rawOptions,
  }) {
    final s = context.strings;
    final locale = Localizations.localeOf(context);
    if (id == null || id.isEmpty) return s.inherit;
    if (policy) {
      return composerPermissionShortLabel(id, locale) ??
          policyLabel(id, locale)?.name ??
          rawOptions.where((v) => v.id == id).firstOrNull?.name ??
          id;
    }
    if (_agent == 'claude-code') {
      if (id == 'auto') return claudePermissionLabel('auto', locale) ?? id;
      return composerPermissionShortLabel(id, locale) ??
          claudePermissionLabel(id, locale) ??
          rawOptions.where((v) => v.id == id).firstOrNull?.name ??
          id;
    }
    if (_agent == 'devin') {
      return composerPermissionShortLabel(id, locale) ??
          s.devinPermissionName(id);
    }
    if (_agent == 'antigravity') {
      return composerPermissionShortLabel(id, locale) ??
          s.antigravityPermissionName(id);
    }
    return composerPermissionShortLabel(id, locale) ??
        rawOptions.where((v) => v.id == id).firstOrNull?.name ??
        id;
  }

  String _fullPermissionLabel(
    BuildContext context,
    NamedOption option, {
    required bool policy,
  }) {
    final s = context.strings;
    final locale = Localizations.localeOf(context);
    if (policy) return policyLabel(option.id, locale)?.name ?? option.name;
    if (_agent == 'claude-code') {
      return claudePermissionLabel(option.id, locale) ?? option.name;
    }
    if (_agent == 'devin') return s.devinPermissionName(option.id);
    if (_agent == 'antigravity') return s.antigravityPermissionName(option.id);
    return option.name;
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider);
    final account = ref.watch(accountProvider);
    final prefs = ref.watch(preferencesProvider);
    final enabledAgents = _enabledNewSessionAgents(host);
    if (enabledAgents.isEmpty) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              AppPageHeader(
                title: context.strings.newSession,
                actions: (_) => const [],
              ),
              Expanded(
                child: EmptyState(
                  icon: Icons.power_settings_new,
                  title: context.strings.allAgentsDisabled,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (!enabledAgents.contains(_agent)) {
      final remembered = prefs.newSessionDefaultsFor(host.current?.address);
      _recoveringAgent = true;
      _unavailableDefaults.clear();
      _agent = _resolveAgent(host, remembered)!;
      _applyRememberedAgentDefaults(remembered?.forAgent(_agent));
    }
    return FutureBuilder<ManagedOptions>(
      key: ValueKey((_epoch, _agent)),
      future: _load(host, _agent),
      builder: (context, snapshot) {
        if (snapshot.data?.available == true) _recoveringAgent = false;
        final bootstrap = snapshot.data ?? host.cachedManagedOptions(_agent);
        final workspaces =
            bootstrap?.workspaces ??
            host.catalog?.workspaces ??
            const <WorkspaceSummary>[];
        final remembered = prefs.newSessionDefaultsFor(host.current?.address);
        final checkingAlternate =
            snapshot.connectionState == ConnectionState.done &&
            (snapshot.data?.available == false ||
                snapshot.error is ApiException &&
                    (snapshot.error! as ApiException).code ==
                        'invalid_agent') &&
            _tryNextDefault(host, remembered, enabledAgents);
        final chosenWorkspace = resolveNewSessionWorkspace(
          workspaces,
          explicitWorkspace: _explicitWorkspace,
          contextWorkspace: _initialContextActive
              ? widget.initialWorkspace
              : null,
          rememberedWorkspace: remembered?.workspaceId,
        );
        if (bootstrap?.create?.workspaceScoped == true &&
            chosenWorkspace != null) {
          return FutureBuilder<ManagedOptions>(
            key: ValueKey((_epoch, _agent, chosenWorkspace)),
            future: _load(host, _agent, chosenWorkspace),
            builder: (context, scoped) => _buildPage(
              context,
              host: host,
              account: account,
              snapshot: scoped,
              workspaces: workspaces,
              chosenWorkspace: chosenWorkspace,
              optionsWorkspace: chosenWorkspace,
            ),
          );
        }
        return _buildPage(
          context,
          host: host,
          account: account,
          snapshot: checkingAlternate
              ? const AsyncSnapshot<ManagedOptions>.waiting()
              : snapshot,
          workspaces: workspaces,
          chosenWorkspace: chosenWorkspace,
          fallback: bootstrap?.create?.workspaceScoped == true
              ? null
              : bootstrap,
          chooseWorkspaceFirst: bootstrap?.create?.workspaceScoped == true,
        );
      },
    );
  }

  Widget _buildPage(
    BuildContext context, {
    required HostRepository host,
    required AccountRepository account,
    required AsyncSnapshot<ManagedOptions> snapshot,
    required List<WorkspaceSummary> workspaces,
    required String? chosenWorkspace,
    ManagedOptions? fallback,
    String? optionsWorkspace,
    bool chooseWorkspaceFirst = false,
  }) {
    final s = context.strings;
    final options = snapshot.data ?? fallback;
    final reading = snapshot.connectionState != ConnectionState.done;
    final failed =
        snapshot.hasError &&
        !(snapshot.error is ApiException &&
            (snapshot.error! as ApiException).code == 'invalid_agent');
    final ownsHost = _owns(host);
    final hostReady = ownsHost && canCreateConversation(host);
    final canChoose = !_submitting && hostReady;
    final available =
        canChoose &&
        !reading &&
        !failed &&
        !chooseWorkspaceFirst &&
        options?.available == true;
    final withFirstMessage =
        options?.create?.withFirstMessage ?? promptAtCreateAgent(_agent);
    final canAttachImages =
        host.access?.device?.attachments == true &&
        options?.create?.attachments == true &&
        !withFirstMessage;

    // Permission options: include registered choices so unavailable ones show
    // dimmed (U16) rather than vanishing with explanatory prose.
    final fullAccess = host.access?.device?.accessMode == 'full';
    final policy = options?.policies.isNotEmpty == true;
    final rawPermissions = options?.create?.permissionPicker == false
        ? const <NamedOption>[]
        : (policy
                  ? options!.policies
                  : options?.permissionModes ?? const <NamedOption>[])
              .where((v) {
                if (policy) {
                  return _agent != 'codex' || _codexPolicies.contains(v.id);
                }
                return (_agent == 'devin'
                        ? _devinPermissions
                        : _agent == 'antigravity'
                        ? _antigravityPermissions
                        : _claudePermissions)
                    .contains(v.id);
              })
              .toList();
    final permissionEntries = [
      for (final item in rawPermissions)
        (
          option: item,
          enabled:
              item.available &&
              (fullAccess ||
                  !newSessionRequiresFullAccess(
                    _agent,
                    policy ? item.id : null,
                    policy ? null : item.id,
                  )),
          name: _fullPermissionLabel(context, item, policy: policy),
        ),
    ];
    final selectablePermissions = [
      for (final entry in permissionEntries)
        if (entry.enabled) entry.option,
    ];
    // Remembered permission that is no longer valid falls back cleanly;
    // a user-chosen permission rejected by the host stays visibly invalid
    // until re-selected.
    final effectivePermission = _permission == null
        ? null
        : (!_permissionUserChosen &&
                  !reading &&
                  options != null &&
                  !selectablePermissions.any((v) => v.id == _permission))
        ? null
        : _permission;
    final permissionValid =
        effectivePermission == null ||
        selectablePermissions.any((v) => v.id == effectivePermission);
    final showPermissionCapsule =
        options?.create?.permissionPicker != false &&
        (permissionEntries.isNotEmpty || effectivePermission != null);
    final permissionLabel = showPermissionCapsule
        ? _shortPermissionLabel(
            context,
            id: effectivePermission,
            policy: policy,
            rawOptions: rawPermissions,
          )
        : null;

    // Model & effort in composer toolbar.
    final models = options?.models ?? const <ModelOption>[];
    final effectiveModel =
        _model != null && models.any((item) => item.id == _model)
        ? _model
        : null;
    final selectedModelOption = effectiveModel == null
        ? null
        : models.where((item) => item.id == effectiveModel).firstOrNull;
    final efforts = selectedModelOption?.efforts ?? const <String>[];
    final effectiveEffort = _effort != null && efforts.contains(_effort)
        ? _effort
        : null;
    final showModelCapsule =
        _agent == 'codex' ||
        options?.create?.modelPicker == true ||
        models.isNotEmpty;
    final canChooseModel =
        available && options?.create?.modelPicker != false && models.isNotEmpty;
    final modelLabel = !showModelCapsule
        ? null
        : [
            selectedModelOption?.name ?? s.model,
            if (effectiveEffort != null) s.effortLabel(effectiveEffort),
          ].join(' · ');

    // DeepSeek Harness presets folded directly into the Agent capsule menu.
    final dshOptions = _agent == 'deepseek-harness'
        ? options
        : host.cachedManagedOptions('deepseek-harness');
    final dshPresets = (dshOptions?.agentPresets ?? const <AgentPreset>[])
        .where((v) => v.broken == null)
        .toList();
    final defaultPreset = dshPresets.where((v) => v.isDefault).firstOrNull?.id;
    final effectivePreset = _agent == 'deepseek-harness' && dshPresets.isNotEmpty
        ? (dshPresets.any((v) => v.id == _preset)
              ? _preset
              : defaultPreset ?? dshPresets.first.id)
        : null;
    final activePresetOption = effectivePreset == null
        ? null
        : dshPresets.where((v) => v.id == effectivePreset).firstOrNull;

    // Multiple computers capsule (hidden when only 1 computer).
    final computers = _computers(context, host, account);
    final showComputerCapsule = computers.length > 1;
    final currentComputerName = host.current == null
        ? s.noComputer
        : context.computerName(host.current!);
    final currentComputerKey = host.current == null
        ? null
        : normalizeComputerPreferenceKey(host.current!.address);

    final chosenWorkspaceName = chosenWorkspace == null
        ? null
        : workspaces
              .where((item) => item.id == chosenWorkspace)
              .firstOrNull
              ?.name;

    final hasPayload =
        _message.text.trim().isNotEmpty ||
        (!withFirstMessage && _images.isNotEmpty);
    final canSend =
        available &&
        chosenWorkspace != null &&
        permissionValid &&
        (!canAttachImages ? _images.isEmpty : true) &&
        (!withFirstMessage || _message.text.trim().isNotEmpty) &&
        validMessage(
          _message.text,
          access: host.access,
          routeLimitBytes: options?.messageTextLimitBytes,
        ) &&
        hasPayload;

    void sendAction() {
      if (!canSend) return;
      final values = _NewConversation(
        agent: _agent,
        workspace: chosenWorkspace,
        message: _message.text,
        model: effectiveModel,
        effort: effectiveEffort,
        permission: policy ? null : effectivePermission,
        messageTextLimitBytes: options?.messageTextLimitBytes,
        policyId: policy ? effectivePermission : null,
        withFirstMessage: withFirstMessage,
        preset: effectivePreset == defaultPreset ? null : effectivePreset,
        images: List.unmodifiable(_images.map((item) => item.file)),
      );
      unawaited(
        _submit(
          host,
          values,
          rememberPermission: effectivePermission,
          rememberPreset: effectivePreset,
        ),
      );
    }

    // Single short status line above composer on failure / unknown outcome /
    // offline state (U68: no explanatory prose; U35: never tell user to return
    // to the computer).
    Widget? statusLine;
    if (_outcomeUnknown) {
      statusLine = _NewSessionStatusLine(
        key: const ValueKey('create-verify'),
        tone: StatusTone.verify,
        text: s.uncertain,
      );
    } else if (_submitError case final error?) {
      statusLine = _NewSessionStatusLine(
        key: const ValueKey('create-error'),
        tone: StatusTone.failed,
        text: s.errorText(error),
        actionLabel: canSend ? s.retry : null,
        actionKey: const ValueKey('create-retry'),
        onAction: canSend ? sendAction : null,
      );
    } else if (failed) {
      statusLine = _NewSessionStatusLine(
        key: const ValueKey('create-options-error'),
        tone: StatusTone.failed,
        text: s.errorText(snapshot.error!),
        actionLabel: s.retry,
        actionKey: const ValueKey('create-options-retry'),
        onAction: () =>
            setState(() => _options.remove((_agent, optionsWorkspace))),
      );
    } else if (!hostReady && !_switchingComputer) {
      statusLine = _NewSessionStatusLine(
        key: const ValueKey('create-unavailable'),
        tone: StatusTone.neutral,
        text: !ownsHost ? s.offline : s.unavailable,
      );
    }

    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return PopScope(
      canPop: !_submitting,
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              AppPageHeader(title: s.newSession, actions: (_) => const []),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                  child: const SizedBox.expand(),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  12,
                  0,
                  12,
                  math.max(8.0, bottomInset),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (statusLine != null) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                        child: statusLine,
                      ),
                    ],
                    // Capsules above the composer: optional Computer (only
                    // when >1 computer), Workspace, and Agent (with presets).
                    Padding(
                      key: const ValueKey('create-capsules'),
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (showComputerCapsule)
                            LiquidGlassMenuButton<String>(
                              key: const ValueKey('create-computer'),
                              id: 'create-computer',
                              label: currentComputerName,
                              icon: Icons.computer,
                              sfSymbol: 'desktopcomputer',
                              semanticLabel: s.computer,
                              menuIndicator: true,
                              enabled: !_submitting && !_switchingComputer,
                              onSelected: (address) {
                                final target = computers
                                    .where((c) => c.address == address)
                                    .firstOrNull;
                                if (target != null) {
                                  unawaited(_switchComputer(host, target));
                                }
                              },
                              items: [
                                for (final item in computers)
                                  LiquidGlassMenuItem<String>(
                                    value: item.address,
                                    label: item.name,
                                    selected:
                                        normalizeComputerPreferenceKey(
                                          item.address,
                                        ) ==
                                        currentComputerKey,
                                  ),
                              ],
                            ),
                          LiquidGlassMenuButton<String>(
                            key: const ValueKey('create-workspace'),
                            id: 'create-workspace',
                            label: chosenWorkspaceName ?? s.workspace,
                            icon: Icons.folder_outlined,
                            sfSymbol: 'folder',
                            semanticLabel: s.workspace,
                            menuIndicator: true,
                            enabled: canChoose && workspaces.isNotEmpty,
                            onSelected: _selectWorkspace,
                            items: [
                              for (final item in workspaces)
                                LiquidGlassMenuItem<String>(
                                  value: item.id,
                                  label: item.name,
                                  selected: item.id == chosenWorkspace,
                                ),
                            ],
                          ),
                          LiquidGlassMenuButton<String>(
                            key: const ValueKey('create-agent'),
                            id: 'create-agent',
                            label: agentName(_agent),
                            detail: activePresetOption == null
                                ? null
                                : s.agentPresetName(activePresetOption),
                            icon: Icons.auto_awesome_outlined,
                            sfSymbol: 'sparkles',
                            semanticLabel: s.agent,
                            menuIndicator: true,
                            enabled: canChoose,
                            onSelected: (value) {
                              if (value.startsWith('preset:')) {
                                _selectAgent(
                                  host,
                                  'deepseek-harness',
                                  preset: value.substring('preset:'.length),
                                );
                              } else if (value.startsWith('agent:')) {
                                final next = value.substring('agent:'.length);
                                if (next != _agent) _selectAgent(host, next);
                              }
                            },
                            items: [
                              for (final name in _enabledNewSessionAgents(host))
                                if (name == 'deepseek-harness' &&
                                    dshPresets.isNotEmpty)
                                  LiquidGlassMenuItem<String>(
                                    value: 'agent:$name',
                                    label: agentName(name),
                                    selected: _agent == name,
                                    children: [
                                      for (final preset in dshPresets)
                                        LiquidGlassMenuItem<String>(
                                          value: 'preset:${preset.id}',
                                          label: s.agentPresetName(preset),
                                          selected:
                                              _agent == 'deepseek-harness' &&
                                              effectivePreset == preset.id,
                                        ),
                                    ],
                                  )
                                else
                                  LiquidGlassMenuItem<String>(
                                    value: 'agent:$name',
                                    label: agentName(name),
                                    selected: _agent == name,
                                  ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    ChatComposer(
                      key: const ValueKey('create-composer'),
                      fieldKey: const ValueKey('create-message'),
                      alwaysExpanded: true,
                      text: _message,
                      hint: s.newSessionHint,
                      enabled: !_submitting && !_outcomeUnknown && hostReady,
                      attachments: [
                        for (final item in _images)
                          ComposerAttachment(
                            keyId: item.file.name,
                            label: item.file.name,
                            mime:
                                item.file.mimeType ??
                                attachmentMime(item.file.name),
                            icon: Icons.image_outlined,
                            previewFilePath:
                                item.file.path.isNotEmpty &&
                                    File(item.file.path).existsSync()
                                ? item.file.path
                                : null,
                            previewBytes: item.previewBytes,
                            removeKey: ValueKey(
                              'create-remove-${item.file.name}',
                            ),
                            onRemove: _submitting
                                ? null
                                : () {
                                    setState(() => _images.remove(item));
                                    unawaited(
                                      PhotoCopies.release(item.file.path),
                                    );
                                  },
                          ),
                      ],
                      onChanged: (_) => setState(() {}),
                      onAdd: canAttachImages && _images.length < _maxImages
                          ? _addImages
                          : null,
                      permission: permissionLabel,
                      permissionRisky: isRiskyPermission(
                        _agent,
                        effectivePermission,
                      ),
                      permissionDimmed:
                          !available ||
                          !permissionValid ||
                          selectablePermissions.isEmpty,
                      onPermissionAnchor:
                          available &&
                              (permissionEntries.isNotEmpty ||
                                  effectivePermission != null)
                          ? (anchor) => _openPermissionMenu(
                              anchor,
                              entries: permissionEntries,
                              current: effectivePermission,
                            )
                          : null,
                      model: modelLabel,
                      modelDimmed: !canChooseModel,
                      onModelAnchor: canChooseModel && options != null
                          ? (anchor) => _openModelMenu(
                              anchor,
                              options: options,
                              effectiveModel: effectiveModel,
                              effectiveEffort: effectiveEffort,
                              efforts: efforts,
                            )
                          : null,
                      onSend: canSend ? (_) => sendAction() : null,
                      busy: _submitting,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NewSessionStatusLine extends StatelessWidget {
  const _NewSessionStatusLine({
    super.key,
    required this.tone,
    required this.text,
    this.actionLabel,
    this.actionKey,
    this.onAction,
  });

  final StatusTone tone;
  final String text;
  final String? actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final status = colors.status(tone);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Row(
        children: [
          StatusMark(tone, size: 7, spinning: false),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppText.rowSubtitle.copyWith(color: status.text),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: 8),
            TextButton(
              key: actionKey,
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 36),
                padding: const EdgeInsets.symmetric(horizontal: 10),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}
