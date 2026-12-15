import 'dart:math';

import 'diagnostic_revocation_facts.dart';

typedef DiagnosticRevocationState = ({
  int cut,
  int? frozenThrough,
  int? settledCount,
  bool isolatePreviousBoot,
  bool mayBind,
});

class _RevokeOperation {
  _RevokeOperation(this.token, this.position);

  final Object token;
  final int position;
  DiagnosticRevokeOutcome? outcome;
  int? unknownThroughRead;
}

class _DeviceEvidence {
  bool wasActive = false;
  int? firstDirectoryRevocation;
  int? confirmedPosition;
  int? confirmedThroughRead;
  bool knownNew = false;
  _RevokeOperation? operation, unknownOperation, directoryCoverage;

  int? get revokedAt => revocationPosition(allowPendingCoverage: true);

  // An in-flight dispatch can provisionally cover its matching directory
  // evidence. If it is refused, the original directory position still owns
  // that evidence. A previously confirmed or unknown dispatch can cover it
  // independently of the in-flight one.
  int? revocationPosition({required bool allowPendingCoverage}) {
    final directory = firstDirectoryRevocation;
    final receipt = confirmedPosition;
    if (directory == null) return receipt;
    final coverage = directoryCoverage;
    final coveredByDispatch =
        coverage != null &&
        (coverage.outcome != null || allowPendingCoverage) &&
        coverage.outcome != DiagnosticRevokeOutcome.refused;
    final observed = coveredByDispatch ? coverage.position : directory;
    return receipt == null ? observed : min(receipt, observed);
  }
}

typedef _HistoricalDirectory = ({
  Set<String> revoked,
  Set<String> provenNew,
  int count,
});

/// Owns one accepted login's evidence. Storage and networking supply facts;
/// neither their callbacks nor their completion times decide what to clear.
class DiagnosticRevocationReconciler {
  final _devices = <String, _DeviceEvidence>{};
  Set<String>? _firstCompleteRevoked, _checkpointDevices;
  DiagnosticDirectoryFact? _firstComplete, _checkpointDirectory;
  DiagnosticDirectoryFact? rejectedComparison;
  bool _historyRead = false;
  bool _comparisonLost = false;
  bool _hadBoundRead = false;
  bool _firstCompleteHasHistory = false;
  bool _isolate = false;
  int? _historicalCount;
  int _cut = -1;

  DiagnosticDirectoryFact? get bindingDirectory => _checkpointDirectory;

  _DeviceEvidence _device(String id) =>
      _devices.putIfAbsent(id, _DeviceEvidence.new);

  bool isRetired(String id) {
    final evidence = _devices[id];
    return evidence != null &&
        (evidence.revokedAt != null ||
            evidence.operation != null ||
            evidence.unknownOperation != null);
  }

  void clearThrough(int position) => _cut = max(_cut, position);

  /// The startup scalar is immutable even if a receipt or clear was accepted
  /// while the secure read was pending. Null means there is no usable proof.
  void restoreHistory(int? count) {
    if (_historyRead) return;
    _historyRead = true;
    _historicalCount = count;
  }

  void accept(DiagnosticRevocationFact fact, int position) {
    switch (fact) {
      case DiagnosticDirectoryFact():
        _acceptDirectory(fact, position);
      case DiagnosticDeviceActive(:final deviceId):
        final device = _device(deviceId);
        if (device.revokedAt == null) device.wasActive = true;
      case DiagnosticRevokeDispatch(:final deviceId, :final operation):
        final device = _device(deviceId);
        device.operation = _RevokeOperation(operation, position);
        clearThrough(position);
      case DiagnosticRevokeCompletion(
        :final deviceId,
        :final operation,
        :final readsStarted,
        :final outcome,
      ):
        final device = _device(deviceId);
        final active = device.operation;
        if (active == null || !identical(active.token, operation)) return;
        active.outcome = outcome;
        switch (outcome) {
          case DiagnosticRevokeOutcome.confirmed:
            device.confirmedPosition ??= active.position;
            device.confirmedThroughRead ??= readsStarted;
            device.unknownOperation = null;
          case DiagnosticRevokeOutcome.unknown:
            if (device.revokedAt == null) {
              active.unknownThroughRead = readsStarted;
              device.unknownOperation = active;
            }
          case DiagnosticRevokeOutcome.refused:
            // A matching directory observation keeps its original position
            // even if it arrived while this now-refused dispatch was pending.
            break;
        }
        device.operation = null;
    }
  }

  void _acceptDirectory(DiagnosticDirectoryFact fact, int position) {
    final revoked = {
      for (final row in fact.rows.entries)
        if (row.value) row.key,
    };
    final previous = _firstCompleteRevoked;
    final complete = fact.complete;
    final comparable = complete && fact.compatibleRelay;
    _hadBoundRead |= fact.bound && fact.compatibleRelay;
    var coversReceipts = true;
    var contradictsHistory = false;
    if (complete) {
      for (final entry in _devices.entries) {
        if (entry.value.revokedAt == null || revoked.contains(entry.key)) {
          continue;
        }
        final receipt = entry.value.confirmedThroughRead;
        if (entry.value.firstDirectoryRevocation == null &&
            receipt != null &&
            fact.request <= receipt) {
          coversReceipts = false;
        } else {
          contradictsHistory = true;
        }
      }
    }

    // Even a stale or partial directory can prove a separate positive. A
    // partial active row cannot settle an operation with unknown outcome.
    for (final row in fact.rows.entries) {
      final device = _device(row.key);
      if (row.value) {
        if (device.firstDirectoryRevocation == null) {
          device.firstDirectoryRevocation = position;
          // An earlier unknown operation remains an independent reason for
          // coverage even if a second dispatch later comes back refused.
          device.directoryCoverage =
              device.unknownOperation ?? device.operation;
          device.knownNew =
              device.wasActive ||
              previous != null && !previous.contains(row.key);
        }
        device.unknownOperation = null;
      } else {
        final receipt = device.confirmedThroughRead;
        if (device.revokedAt == null ||
            receipt != null &&
                fact.request <= receipt &&
                device.firstDirectoryRevocation == null) {
          device.wasActive = true;
        }
        final unknown = device.unknownOperation?.unknownThroughRead;
        if (complete &&
            !contradictsHistory &&
            unknown != null &&
            fact.request > unknown) {
          device.unknownOperation = null;
        }
      }
    }

    if (!comparable || contradictsHistory) {
      _loseComparison(fact);
      return;
    }

    // Keep the original set as admitted, including when a local receipt makes
    // its count stale. It can still prove an unrelated revoke against h.
    if (previous == null) {
      // A partial page revokes permission to persist a cross-launch count.
      // A later full view still proves which devices can be new this boot.
      _firstCompleteRevoked = Set.unmodifiable(revoked);
      _firstComplete = fact;
      _firstCompleteHasHistory = _hadBoundRead;
      if (!fact.bound && fact.mayBind) _isolate = true;
    }
    if (_comparisonLost) return;
    if (coversReceipts) {
      _checkpointDevices = revoked;
      _checkpointDirectory = fact;
    } else if (_checkpointDevices case final anchored?) {
      // This read cannot replace the complete baseline. Its independent
      // positives can extend an existing one after checking the raw rows.
      anchored.addAll(revoked);
    }
  }

  void _loseComparison(DiagnosticDirectoryFact fact) {
    _isolate = true;
    _comparisonLost = true;
    rejectedComparison ??= fact;
  }

  /// Equivalent to enumerating every size-h subset of Y disjoint from V,
  /// provided |Y − V| >= h. W contains the targets already covered by a cut.
  static bool allNewCovered(
    int history,
    Set<String> revoked,
    Set<String> provenNew,
    Set<String> covered,
  ) {
    final possibleOld = revoked.difference(provenNew).length;
    return possibleOld >= history &&
        (covered.containsAll(revoked) ||
            possibleOld == history && covered.containsAll(provenNew));
  }

  _HistoricalDirectory? _compareFirstDirectory() {
    final first = _firstComplete;
    final revoked = _firstCompleteRevoked;
    if (first == null ||
        revoked == null ||
        !_firstCompleteHasHistory ||
        !_historyRead) {
      return null;
    }
    final count = _historicalCount;
    final provenNew = revoked.where((id) => _device(id).wasActive).toSet();
    // Compare the original raw set with the original history.
    if (count == null || revoked.length - provenNew.length < count) {
      _loseComparison(first);
      return null;
    }
    return (revoked: revoked, provenNew: provenNew, count: count);
  }

  int _requiredCut(
    _HistoricalDirectory? comparison, {
    required bool allowPendingCoverage,
  }) {
    var cut = _cut;
    int position(_DeviceEvidence device) =>
        device.revocationPosition(allowPendingCoverage: allowPendingCoverage)!;
    for (final device in _devices.values) {
      if (device.knownNew) cut = max(cut, position(device));
    }
    if (comparison != null) {
      final (:revoked, :provenNew, :count) = comparison;
      final covered = revoked
          .where((id) => position(_device(id)) <= cut)
          .toSet();
      if (!allNewCovered(count, revoked, provenNew, covered)) {
        final possiblyNew = revoked.length - provenNew.length == count
            ? provenNew
            : revoked;
        for (final id in possiblyNew) {
          cut = max(cut, position(_device(id)));
        }
      }
      return cut;
    }

    final history = _historicalCount;
    if (_firstComplete != null || !_hadBoundRead || history == null) return cut;

    // A partial page gives no bound on unseen historical rows. It can prove
    // another cut only when the still-uncovered ambiguous positives alone
    // exceed the old count. A known-new or already covered target cannot
    // consume a historical slot and make an unrelated row newly actionable.
    final uncovered = _devices.values
        .where((device) {
          final directory = device.firstDirectoryRevocation;
          return directory != null &&
              directory > cut &&
              directory == position(device);
        })
        .map((device) => device.firstDirectoryRevocation!)
        .toList();
    if (uncovered.length > history) {
      for (final position in uncovered) {
        cut = max(cut, position);
      }
    }
    return cut;
  }

  DiagnosticRevocationState get state {
    final comparison = _compareFirstDirectory();
    final cut = _requiredCut(comparison, allowPendingCoverage: true);
    final refusedCut = _requiredCut(comparison, allowPendingCoverage: false);

    // Under the refusal branch, records through this position would still
    // need scrubbing. Freeze that interval at the last share boundary and
    // hold the checkpoint until the initiating operation actually settles.
    var frozen = refusedCut;
    if (!_historyRead && _hadBoundRead) {
      for (final device in _devices.values) {
        final directory = device.firstDirectoryRevocation;
        if (directory != null &&
            device.revocationPosition(allowPendingCoverage: false) ==
                directory) {
          frozen = max(frozen, directory);
        }
      }
    }

    final checkpoint = _checkpointDevices;
    final directory = _checkpointDirectory;
    final canSettle =
        !_comparisonLost &&
        refusedCut <= cut &&
        _historyRead &&
        checkpoint != null &&
        directory != null &&
        (directory.bound || directory.mayBind || _historicalCount == 0);
    final count = canSettle
        ? checkpoint.length +
              _devices.entries.where((entry) {
                final device = entry.value;
                return device.confirmedThroughRead != null &&
                    device.wasActive &&
                    !checkpoint.contains(entry.key);
              }).length
        : null;
    return (
      cut: cut,
      frozenThrough: frozen > cut ? frozen : null,
      settledCount: count,
      isolatePreviousBoot: _isolate,
      mayBind: canSettle && directory.mayBind && !directory.bound,
    );
  }
}
