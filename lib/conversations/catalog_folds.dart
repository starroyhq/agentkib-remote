import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Which workspace groups of the conversation list are folded, per computer.
/// Groups start unfolded. The choice is kept on this phone as digests, so the
/// computer's address and its workspace IDs are not stored in plain text.
class CatalogFolds extends ChangeNotifier {
  CatalogFolds({Future<SharedPreferences> Function()? loadStore})
    : _loadStore = loadStore ?? SharedPreferences.getInstance;
  static const _storageKey = 'catalogFolds.v1';

  /// The most recent folds kept; older ones open again.
  static const limit = 200;
  final Future<SharedPreferences> Function() _loadStore;

  /// Oldest first.
  final _folded = <String>{};

  /// Folds changed before the saved ones were read.
  final _early = <String, bool>{};
  bool _loaded = false, _disposed = false;
  Future<void> _writes = Future<void>.value();

  static String _key(String computer, String group) => sha256
      .convert(utf8.encode('$computer\n$group'))
      .toString()
      .substring(0, 32);

  bool isFolded(String computer, String group) =>
      _folded.contains(_key(computer, group));

  Future<void> initialize() async {
    var saved = const <String>[];
    try {
      saved = (await _loadStore()).getStringList(_storageKey) ?? const [];
    } catch (_) {
      // Unreadable: every group starts unfolded.
    }
    if (_disposed || _loaded) return;
    _folded.clear();
    for (final key in saved) {
      if (RegExp(r'^[0-9a-f]{32}$').hasMatch(key)) _add(key);
    }
    final early = Map.of(_early);
    _early.clear();
    early.forEach((key, folded) => folded ? _add(key) : _folded.remove(key));
    _loaded = true;
    if (early.isNotEmpty) _save();
    notifyListeners();
  }

  void setFolded(String computer, String group, bool folded) {
    if (_disposed) return;
    final key = _key(computer, group);
    // An explicit unfold must win over a saved fold even when the initial
    // in-memory value is already unfolded while storage is still loading.
    if (!_loaded) _early[key] = folded;
    if (folded == _folded.contains(key)) return;
    folded ? _add(key) : _folded.remove(key);
    if (_loaded) {
      _save();
    }
    notifyListeners();
  }

  /// Folds or unfolds every group in [groups] at once, as for "collapse
  /// all" and "expand all".
  void setFoldedAll(String computer, Iterable<String> groups, bool folded) {
    if (_disposed) return;
    var changed = false;
    for (final group in groups) {
      final key = _key(computer, group);
      if (!_loaded) _early[key] = folded;
      if (folded == _folded.contains(key)) continue;
      folded ? _add(key) : _folded.remove(key);
      changed = true;
    }
    if (!changed) return;
    if (_loaded) _save();
    notifyListeners();
  }

  void _add(String key) {
    _folded
      ..remove(key)
      ..add(key);
    while (_folded.length > limit) {
      _folded.remove(_folded.first);
    }
  }

  void _save() {
    final value = _folded.toList();
    _writes = _writes
        .then((_) async {
          await (await _loadStore()).setStringList(_storageKey, value);
        })
        // Only a view: a fold that was not saved opens again next time.
        .catchError((Object _) {});
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

final catalogFoldsProvider = ChangeNotifierProvider((ref) {
  final folds = CatalogFolds();
  unawaited(folds.initialize());
  return folds;
});
