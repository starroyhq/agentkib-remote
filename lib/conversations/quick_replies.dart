import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/quick_reply.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';

/// The quick replies above the composer, kept on this device for every
/// conversation. Until the person edits them they are the defaults in the
/// app's language; restoring the defaults returns to that.
class QuickReplies extends ChangeNotifier {
  QuickReplies({Future<SharedPreferences> Function()? loadStore})
    : _loadStore = loadStore ?? SharedPreferences.getInstance;

  static const storageKey = 'quickReplies';
  static const maxCount = 12;
  static const maxLength = 200;

  final Future<SharedPreferences> Function() _loadStore;
  List<String>? _custom;
  bool _disposed = false;
  int _revision = 0;
  Future<void> _writes = Future<void>.value();

  /// The last failure to read or save, cleared by the next save.
  Object? error;

  /// Whether the person has changed the list.
  bool get customized => _custom != null;

  /// The replies to offer, in order.
  List<String> items(AppLocalizations s) => _custom ?? defaults(s);

  static List<String> defaults(AppLocalizations s) => [
    s.quickReplyContinue,
    s.quickReplyRunTests,
    s.quickReplyExplain,
    s.quickReplySummarize,
  ];

  /// [items] without blank or repeated entries, each trimmed and cut to
  /// [maxLength], at most [maxCount].
  static List<String> normalize(Iterable<String> items) {
    final result = <String>[];
    for (final item in items) {
      final text = String.fromCharCodes(item.trim().runes.take(maxLength));
      if (text.isEmpty || result.contains(text)) continue;
      result.add(text);
      if (result.length == maxCount) break;
    }
    return result;
  }

  Future<void> initialize() async {
    final revision = _revision;
    try {
      final store = await _loadStore();
      if (_disposed || revision != _revision) return;
      final saved = store.getString(storageKey);
      final decoded = saved == null ? null : jsonDecode(saved);
      _custom = decoded is List ? normalize(decoded.whereType<String>()) : null;
      notifyListeners();
    } catch (e) {
      if (!_disposed && revision == _revision) {
        error = e;
        notifyListeners();
      }
    }
  }

  /// Keeps [items] as the person's list.
  Future<void> save(List<String> items) => _write(normalize(items));

  /// Returns to the defaults in the app's language.
  Future<void> restoreDefaults() => _write(null);

  Future<void> _write(List<String>? items) {
    if (_disposed) return Future<void>.value();
    final revision = ++_revision;
    _custom = items;
    error = null;
    notifyListeners();
    final operation = _writes
        .then((_) async {
          final store = await _loadStore();
          if (items == null) {
            await store.remove(storageKey);
          } else {
            await store.setString(storageKey, jsonEncode(items));
          }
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

final quickRepliesProvider = ChangeNotifierProvider((ref) {
  final replies = QuickReplies();
  unawaited(replies.initialize());
  return replies;
});

/// Opens the quick reply editor. Each change is saved at once.
Future<void> showQuickReplyEditor(BuildContext context) => showAppSheet<void>(
  context,
  title: context.strings.quickReplies,
  builder: (_) => const _QuickReplyEditor(),
);

class _QuickReplyEditor extends ConsumerStatefulWidget {
  const _QuickReplyEditor();

  @override
  ConsumerState<_QuickReplyEditor> createState() => _QuickReplyEditorState();
}

class _QuickReplyEditorState extends ConsumerState<_QuickReplyEditor> {
  final _field = TextEditingController();
  final _focus = FocusNode();
  bool _adding = false;

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  QuickReplies get _store => ref.read(quickRepliesProvider);
  List<String> get _items => _store.items(context.strings);

  void _remove(int index) =>
      unawaited(_store.save([..._items]..removeAt(index)));

  void _move(int from, int to) {
    final items = [..._items];
    final item = items.removeAt(from);
    items.insert(to > from ? to - 1 : to, item);
    unawaited(_store.save(items));
  }

  /// Adds what was typed, if anything. Returns false when the list is full.
  bool _commit() {
    final text = _field.text.trim();
    if (text.isEmpty) return true;
    if (_items.length >= QuickReplies.maxCount) return false;
    unawaited(_store.save([..._items, text]));
    _field.clear();
    return true;
  }

  Future<void> _restore() async {
    final s = context.strings;
    if (!await confirmAction(
          context,
          s.quickRepliesRestore,
          s.quickRepliesRestoreHint,
        ) ||
        !mounted) {
      return;
    }
    _field.clear();
    setState(() => _adding = false);
    await _store.restoreDefaults();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final items = ref.watch(quickRepliesProvider).items(s);
    final full = items.length >= QuickReplies.maxCount;
    final addRow = ConstrainedBox(
      key: const ValueKey('quick-reply-add'),
      constraints: const BoxConstraints(minHeight: 52),
      child: Row(
        children: [
          IconButton(
            onPressed: full
                ? null
                : () {
                    if (_adding) {
                      _commit();
                    } else {
                      setState(() => _adding = true);
                    }
                    _focus.requestFocus();
                  },
            tooltip: s.quickReplyAdd,
            icon: Icon(
              Icons.add_circle_outline,
              color: full ? colors.textTertiary : colors.completed.main,
              semanticLabel: s.quickReplyAdd,
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _adding
                ? TextField(
                    key: const ValueKey('quick-reply-field'),
                    controller: _field,
                    focusNode: _focus,
                    autofocus: true,
                    maxLength: QuickReplies.maxLength,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      hintText: s.quickReplyNew,
                      counterText: '',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                    onSubmitted: (_) {
                      _commit();
                      setState(() => _adding = false);
                    },
                  )
                : InkWell(
                    onTap: full
                        ? null
                        : () {
                            setState(() => _adding = true);
                            _focus.requestFocus();
                          },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Text(
                        full
                            ? s.quickRepliesFull(QuickReplies.maxCount)
                            : s.quickReplyAdd,
                        style: AppText.rowTitle.copyWith(
                          fontWeight: FontWeight.w400,
                          fontSize: 17,
                          color: full
                              ? colors.textTertiary
                              : colors.textPrimary,
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
    return AppSheetPage(
      title: s.quickReplies,
      actions: [
        LiquidGlassAction(
          id: 'quick-replies-restore',
          label: s.quickRepliesRestore,
          onPressed: _restore,
        ),
        LiquidGlassAction(
          id: 'quick-replies-done',
          label: s.done,
          onPressed: () {
            _commit();
            Navigator.pop(context);
          },
        ),
      ],
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(
            s.quickRepliesHint,
            style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
          ),
        ),
        Material(
          color: colors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.lg),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ReorderableListView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                onReorder: _move,
                children: [
                  for (var i = 0; i < items.length; i++)
                    Column(
                      key: ValueKey(('quick-reply-row', items[i])),
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        QuickReplyEditRow(
                          text: items[i],
                          index: i,
                          onRemove: () => _remove(i),
                        ),
                        Divider(
                          height: 1,
                          thickness: 1 / MediaQuery.devicePixelRatioOf(context),
                          indent: 56,
                          color: colors.separator,
                        ),
                      ],
                    ),
                ],
              ),
              addRow,
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 14, 4, 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline,
                size: AppIconSize.tiny,
                color: colors.textTertiary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.quickRepliesNote,
                  style: AppText.meta.copyWith(
                    height: 1.45,
                    color: colors.textTertiary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
