import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  Future<void> initialize() async {
    final revision = _revision;
    try {
      final store = await _loadStore();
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
      notifyListeners();
    } catch (e) {
      if (!_disposed && revision == _revision) {
        error = e;
        notifyListeners();
      }
    }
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
  Future<void> update({
    ThemeMode? theme,
    String? language,
    bool? opaque,
    bool? motion,
  }) {
    if (_disposed) return Future<void>.value();
    final revision = ++_revision;
    if (theme != null) this.theme = theme;
    if (language != null) {
      locale = language == 'system' ? null : parseLocale(language);
    }
    if (opaque != null) reduceTransparency = opaque;
    if (motion != null) reduceMotion = motion;
    error = null;
    notifyListeners();
    final themeValue = this.theme.name, languageValue = locale?.toLanguageTag();
    final opaqueValue = reduceTransparency, motionValue = reduceMotion;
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
