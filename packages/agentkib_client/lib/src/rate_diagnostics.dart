enum HostRateCategory {
  stream,
  probe,
  catalog,
  history,
  status,
  receipt,
  files,
  control,
  pairing,
  preflight,
  api,
  other,
}

/// A bounded, device-scoped aggregate from the paired host.
final class HostRateDiagnostic {
  const HostRateDiagnostic._({
    required this.deviceId,
    required this.category,
    required this.requests,
    required this.rejected,
  });

  static final _alias = RegExp(
    r'^device-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  );
  static final _categories = {
    for (final category in HostRateCategory.values) category.name: category,
  };

  final String deviceId;
  final HostRateCategory category;
  final int requests;
  final int rejected;

  static List<HostRateDiagnostic> parse(Object? value) {
    if (value is! List || value.length > _categories.length) return const [];
    final rows = <HostRateDiagnostic>[];
    final categories = <HostRateCategory>{};
    String? deviceId;
    for (final row in value) {
      if (row is! Map) continue;
      final id = row['deviceId'];
      final category = _categories[row['category']];
      final requests = row['requests'], rejected = row['rejected'];
      if (id is! String ||
          id.length != 43 ||
          !_alias.hasMatch(id) ||
          category == null ||
          requests is! int ||
          rejected is! int ||
          requests < 0 ||
          requests > 9007199254740991 ||
          rejected < 0 ||
          rejected > requests) {
        continue;
      }
      if (deviceId != null && deviceId != id) return const [];
      deviceId = id;
      if (!categories.add(category)) continue;
      rows.add(
        HostRateDiagnostic._(
          deviceId: id,
          category: category,
          requests: requests,
          rejected: rejected,
        ),
      );
    }
    return List.unmodifiable(rows);
  }
}
