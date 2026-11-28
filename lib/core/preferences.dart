import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Last-used per-agent options for starting a session on one computer.
@immutable
class NewSessionAgentDefaults {
  const NewSessionAgentDefaults({
    this.permission,
    this.model,
    this.effort,
    this.preset,
  });

  final String? permission;
  final String? model;
  final String? effort;
  final String? preset;

  factory NewSessionAgentDefaults.fromJson(Map<String, Object?> json) =>
      NewSessionAgentDefaults(
        permission: _nonEmptyString(json['permission']),
        model: _nonEmptyString(json['model']),
        effort: _nonEmptyString(json['effort']),
        preset: _nonEmptyString(json['preset']),
      );

  Map<String, Object?> toJson() => {
    if (permission != null) 'permission': permission,
    if (model != null) 'model': model,
    if (effort != null) 'effort': effort,
    if (preset != null) 'preset': preset,
  };
}

/// Last-used new-session choices persisted per computer.
@immutable
class NewSessionDefaults {
  const NewSessionDefaults({
    this.agent,
    this.workspaceId,
    this.byAgent = const {},
  });

  final String? agent;
  final String? workspaceId;
  final Map<String, NewSessionAgentDefaults> byAgent;

  NewSessionAgentDefaults? forAgent(String agentId) => byAgent[agentId];

  factory NewSessionDefaults.fromJson(Map<String, Object?> json) {
    final rawByAgent = json['byAgent'];
    final byAgent = <String, NewSessionAgentDefaults>{};
    if (rawByAgent is Map) {
      for (final entry in rawByAgent.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && key.isNotEmpty && value is Map) {
          byAgent[key] = NewSessionAgentDefaults.fromJson(
            value.cast<String, Object?>(),
          );
        }
      }
    }
    return NewSessionDefaults(
      agent: _nonEmptyString(json['agent']),
      workspaceId: _nonEmptyString(json['workspaceId']),
      byAgent: Map.unmodifiable(byAgent),
    );
  }

  Map<String, Object?> toJson() => {
    if (agent != null) 'agent': agent,
    if (workspaceId != null) 'workspaceId': workspaceId,
    if (byAgent.isNotEmpty)
      'byAgent': {
        for (final entry in byAgent.entries) entry.key: entry.value.toJson(),
      },
  };
}

String? _nonEmptyString(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

String normalizeComputerPreferenceKey(String address) {
  final trimmed = address.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri != null && uri.hasScheme && uri.host.isNotEmpty) {
    return uri.origin;
  }
  return trimmed;
}

class Preferences extends ChangeNotifier {
  Preferences({Future<SharedPreferences> Function()? loadStore})
    : _loadStore = loadStore ?? SharedPreferences.getInstance;
  final Future<SharedPreferences> Function() _loadStore;
  bool _disposed = false;
  int _revision = 0;
  Future<void> _writes = Future<void>.value();
  Object? error;
  ThemeMode theme = ThemeMode.system;
  Locale? locale;
  bool reduceTransparency = false;
  bool reduceMotion = false;

  /// What the send button does while the agent is running: `steer`, the
  /// default, adds the message to the running turn, so the agent takes it at
  /// its next step; `queue` sends it when the turn ends. A long press offers
  /// both.
  String sendWhileRunning = 'steer';
  static const sendModes = ['queue', 'steer'];

  /// Notifications from computers (iOS): an alert when a session waits for
  /// the person or ends, and a Live Activity while sessions work. iOS asks
  /// for permission once; these only say what this phone asks computers for.
  bool pushAlerts = true;
  bool pushLiveActivity = true;
  static const legacyQuickRepliesKey = 'quickReplies';
  static const newSessionDefaultsKey = 'newSessionDefaults.v1';

  final Map<String, NewSessionDefaults> _newSessionDefaults = {};

  /// Last choices used to create a session on the computer at [address].
  NewSessionDefaults? newSessionDefaultsFor(String? address) {
    if (address == null || address.trim().isEmpty) return null;
    return _newSessionDefaults[normalizeComputerPreferenceKey(address)];
  }

  Future<void> initialize() async {
    final revision = _revision;
    try {
      final store = await _loadStore();
      if (_disposed) return;
      if (store.containsKey(legacyQuickRepliesKey)) {
        try {
          await store.remove(legacyQuickRepliesKey);
        } catch (_) {
          // Legacy cleanup must not block loading preferences.
        }
      }
      if (_disposed || revision != _revision) return;
      theme =
          ThemeMode.values
              .where((v) => v.name == store.getString('theme'))
              .firstOrNull ??
          ThemeMode.system;
      final language = store.getString('language');
      locale = language == null ? null : parseLocale(language);
      reduceTransparency = store.getBool('opaque') ?? false;
      reduceMotion = store.getBool('reduceMotion') ?? false;
      final mode = store.getString('sendWhileRunning');
      sendWhileRunning = sendModes.contains(mode) ? mode! : 'steer';
      pushAlerts = store.getBool('pushAlerts') ?? true;
      pushLiveActivity = store.getBool('pushLiveActivity') ?? true;
      _loadNewSessionDefaults(store.getString(newSessionDefaultsKey));
      notifyListeners();
    } catch (e) {
      if (!_disposed && revision == _revision) {
        error = e;
        notifyListeners();
      }
    }
  }

  void _loadNewSessionDefaults(String? raw) {
    _newSessionDefaults.clear();
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      for (final entry in decoded.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && key.isNotEmpty && value is Map) {
          _newSessionDefaults[key] = NewSessionDefaults.fromJson(
            value.cast<String, Object?>(),
          );
        }
      }
    } catch (_) {
      // Malformed stored defaults never block startup.
    }
  }

  /// Remembers the choices used when creating a session on [address].
  Future<void> rememberNewSession({
    required String address,
    required String agent,
    required String workspaceId,
    String? permission,
    String? model,
    String? effort,
    String? preset,
  }) {
    if (_disposed) return Future<void>.value();
    final key = normalizeComputerPreferenceKey(address);
    if (key.isEmpty) return Future<void>.value();
    final previous = _newSessionDefaults[key];
    final nextByAgent = <String, NewSessionAgentDefaults>{
      ...?previous?.byAgent,
      agent: NewSessionAgentDefaults(
        permission: _nonEmptyString(permission),
        model: _nonEmptyString(model),
        effort: _nonEmptyString(effort),
        preset: _nonEmptyString(preset),
      ),
    };
    _newSessionDefaults[key] = NewSessionDefaults(
      agent: agent,
      workspaceId: workspaceId,
      byAgent: Map.unmodifiable(nextByAgent),
    );
    notifyListeners();
    final encoded = jsonEncode({
      for (final entry in _newSessionDefaults.entries)
        entry.key: entry.value.toJson(),
    });
    final operation = _writes
        .then((_) async {
          final store = await _loadStore();
          await store.setString(newSessionDefaultsKey, encoded);
        })
        .catchError((Object _) {
          // Persistence failure should not break session creation.
        });
    _writes = operation;
    return operation;
  }

  static Locale parseLocale(String code) => switch (code) {
    'zh-Hans' => const Locale.fromSubtags(
      languageCode: 'zh',
      scriptCode: 'Hans',
    ),
    'zh-Hant' => const Locale.fromSubtags(
      languageCode: 'zh',
      scriptCode: 'Hant',
    ),
    'ja' => const Locale('ja'),
    _ => const Locale('en'),
  };

  /// The languages the app speaks, in the order a bare `zh` falls to.
  static const supportedLocales = [
    Locale('en'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
  ];

  /// The app's language for the system's preferred [locales]. Chinese as
  /// Taiwan, Hong Kong or Macau write it is Traditional (zh-Hant) even when
  /// the system names no script, as on AgentKib's computers.
  static Locale resolveLocale(
    List<Locale>? locales,
    Iterable<Locale> supported,
  ) => basicLocaleListResolution(
    locales
        ?.map(
          (locale) =>
              locale.languageCode == 'zh' &&
                  locale.scriptCode == null &&
                  const {'TW', 'HK', 'MO'}.contains(locale.countryCode)
              ? Locale.fromSubtags(
                  languageCode: 'zh',
                  scriptCode: 'Hant',
                  countryCode: locale.countryCode,
                )
              : locale,
        )
        .toList(),
    supported,
  );
  Future<void> update({
    ThemeMode? theme,
    String? language,
    bool? opaque,
    bool? motion,
    String? sendWhileRunning,
    bool? pushAlerts,
    bool? pushLiveActivity,
  }) {
    if (_disposed) return Future<void>.value();
    final revision = ++_revision;
    if (theme != null) this.theme = theme;
    if (language != null) {
      locale = language == 'system' ? null : parseLocale(language);
    }
    if (opaque != null) reduceTransparency = opaque;
    if (motion != null) reduceMotion = motion;
    if (sendWhileRunning != null && sendModes.contains(sendWhileRunning)) {
      this.sendWhileRunning = sendWhileRunning;
    }
    if (pushAlerts != null) this.pushAlerts = pushAlerts;
    if (pushLiveActivity != null) this.pushLiveActivity = pushLiveActivity;
    error = null;
    notifyListeners();
    final themeValue = this.theme.name, languageValue = locale?.toLanguageTag();
    final opaqueValue = reduceTransparency, motionValue = reduceMotion;
    final sendValue = this.sendWhileRunning;
    final alertsValue = this.pushAlerts, liveValue = this.pushLiveActivity;
    final operation = _writes
        .then((_) async {
          final store = await _loadStore();
          await store.setString('theme', themeValue);
          if (languageValue == null) {
            await store.remove('language');
          } else {
            await store.setString('language', languageValue);
          }
          await store.setBool('opaque', opaqueValue);
          await store.setBool('reduceMotion', motionValue);
          await store.setString('sendWhileRunning', sendValue);
          await store.setBool('pushAlerts', alertsValue);
          await store.setBool('pushLiveActivity', liveValue);
        })
        .catchError((Object e) {
          if (!_disposed && revision == _revision) {
            error = e;
            notifyListeners();
          }
        });
    _writes = operation;
    return operation;
  }

  @override
  void dispose() {
    _disposed = true;
    ++_revision;
    super.dispose();
  }
}
