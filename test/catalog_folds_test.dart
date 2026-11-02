import 'dart:async';

import 'package:agentkib_remote/conversations/catalog_folds.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _storageKey = 'catalogFolds.v1';
const _computer = 'https://synthetic.control.remote.agentkib.com';

Future<void> _flushWrites() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'folds are isolated by computer and workspace and persist as digests',
    () async {
      final store = await SharedPreferences.getInstance();
      final folds = CatalogFolds(loadStore: () async => store);
      addTearDown(folds.dispose);
      await folds.initialize();
      const otherComputer = 'https://other.example.test';
      const workspace = '/Users/synthetic/private-project';
      folds.setFolded(_computer, workspace, true);
      folds.setFolded(otherComputer, 'another-workspace', true);

      expect(folds.isFolded(_computer, workspace), isTrue);
      expect(folds.isFolded(otherComputer, workspace), isFalse);
      expect(folds.isFolded(_computer, 'another-workspace'), isFalse);
      await _flushWrites();
      final saved = store.getStringList(_storageKey)!;
      expect(saved, hasLength(2));
      expect(saved, everyElement(matches(RegExp(r'^[0-9a-f]{32}$'))));
      expect(saved.join(), isNot(contains('synthetic')));
      expect(saved.join(), isNot(contains('private-project')));

      final restored = CatalogFolds(loadStore: () async => store);
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(restored.isFolded(_computer, workspace), isTrue);
      expect(restored.isFolded(otherComputer, workspace), isFalse);
      expect(restored.isFolded(otherComputer, 'another-workspace'), isTrue);
    },
  );

  test(
    'an explicit unfold during initialization overrides the saved fold',
    () async {
      final store = await SharedPreferences.getInstance();
      final previous = CatalogFolds(loadStore: () async => store);
      await previous.initialize();
      previous.setFolded(_computer, 'workspace', true);
      await _flushWrites();
      previous.dispose();

      final load = Completer<SharedPreferences>();
      final folds = CatalogFolds(loadStore: () => load.future);
      addTearDown(folds.dispose);
      final initialization = folds.initialize();
      // The initial in-memory value is already false. It still represents an
      // explicit user choice that must win over the delayed saved value.
      folds.setFolded(_computer, 'workspace', false);
      load.complete(store);
      await initialization;
      expect(folds.isFolded(_computer, 'workspace'), isFalse);
      await _flushWrites();
      expect(store.getStringList(_storageKey), isEmpty);
    },
  );

  test(
    'expand all during initialization preserves other early selections',
    () async {
      final store = await SharedPreferences.getInstance();
      final previous = CatalogFolds(loadStore: () async => store);
      await previous.initialize();
      previous.setFoldedAll(_computer, ['first', 'second', 'untouched'], true);
      await _flushWrites();
      previous.dispose();

      final load = Completer<SharedPreferences>();
      final folds = CatalogFolds(loadStore: () => load.future);
      addTearDown(folds.dispose);
      final initialization = folds.initialize();
      folds.setFoldedAll(_computer, ['first', 'second'], false);
      folds.setFolded(_computer, 'new-workspace', true);
      load.complete(store);
      await initialization;
      expect(folds.isFolded(_computer, 'first'), isFalse);
      expect(folds.isFolded(_computer, 'second'), isFalse);
      expect(folds.isFolded(_computer, 'untouched'), isTrue);
      expect(folds.isFolded(_computer, 'new-workspace'), isTrue);
      await _flushWrites();

      final restored = CatalogFolds(loadStore: () async => store);
      addTearDown(restored.dispose);
      await restored.initialize();
      expect(restored.isFolded(_computer, 'first'), isFalse);
      expect(restored.isFolded(_computer, 'second'), isFalse);
      expect(restored.isFolded(_computer, 'untouched'), isTrue);
      expect(restored.isFolded(_computer, 'new-workspace'), isTrue);
    },
  );

  test(
    'only the most recent bounded set of workspace folds is restored',
    () async {
      final store = await SharedPreferences.getInstance();
      final folds = CatalogFolds(loadStore: () async => store);
      addTearDown(folds.dispose);
      await folds.initialize();
      folds.setFoldedAll(
        _computer,
        List.generate(CatalogFolds.limit + 3, (index) => 'workspace-$index'),
        true,
      );
      await _flushWrites();
      expect(store.getStringList(_storageKey), hasLength(CatalogFolds.limit));

      final restored = CatalogFolds(loadStore: () async => store);
      addTearDown(restored.dispose);
      await restored.initialize();
      for (var index = 0; index < CatalogFolds.limit + 3; index++) {
        expect(
          restored.isFolded(_computer, 'workspace-$index'),
          index >= 3,
          reason: 'workspace-$index should follow the bounded retention order',
        );
      }
    },
  );

  test(
    'invalid stored entries are ignored without dropping valid folds',
    () async {
      final store = await SharedPreferences.getInstance();
      final previous = CatalogFolds(loadStore: () async => store);
      await previous.initialize();
      previous.setFolded(_computer, 'workspace', true);
      await _flushWrites();
      final valid = store.getStringList(_storageKey)!.single;
      previous.dispose();
      await store.setStringList(_storageKey, [
        _computer,
        '',
        'z' * 32,
        'a' * 31,
        'a' * 33,
        valid.toUpperCase(),
        valid,
        valid,
      ]);

      final folds = CatalogFolds(loadStore: () async => store);
      addTearDown(folds.dispose);
      await folds.initialize();
      expect(folds.isFolded(_computer, 'workspace'), isTrue);
      expect(folds.isFolded(_computer, 'other-workspace'), isFalse);
      folds.setFolded(_computer, 'other-workspace', true);
      await _flushWrites();
      expect(store.getStringList(_storageKey), hasLength(2));
      expect(
        store.getStringList(_storageKey),
        everyElement(matches(RegExp(r'^[0-9a-f]{32}$'))),
      );
    },
  );

  test(
    'unreadable persisted data starts unfolded and can be replaced',
    () async {
      SharedPreferences.setMockInitialValues({_storageKey: 'wrong-value-type'});
      final store = await SharedPreferences.getInstance();
      final folds = CatalogFolds(loadStore: () async => store);
      addTearDown(folds.dispose);
      await folds.initialize();
      expect(folds.isFolded(_computer, 'workspace'), isFalse);
      folds.setFolded(_computer, 'workspace', true);
      await _flushWrites();
      expect(store.getStringList(_storageKey), hasLength(1));
    },
  );
}
