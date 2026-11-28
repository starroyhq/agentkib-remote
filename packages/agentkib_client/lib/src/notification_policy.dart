import 'models.dart';

enum NotificationCategory { approval, question, completed, failed }

/// Wall times on the computer, inclusive at the start and exclusive at the end.
/// A start later than the end covers an interval across midnight.
class NotificationQuietHours {
  factory NotificationQuietHours({
    required String start,
    required String end,
  }) => NotificationQuietHours.fromJson({'start': start, 'end': end});

  factory NotificationQuietHours.fromJson(JsonMap data) {
    final start = data['start'], end = data['end'];
    if (start is! String ||
        end is! String ||
        !_time.hasMatch(start) ||
        !_time.hasMatch(end) ||
        start == end) {
      throw const FormatException('Invalid notification quiet hours');
    }
    return NotificationQuietHours._(start, end);
  }

  const NotificationQuietHours._(this.start, this.end);

  static final _time = RegExp(r'^(?:[01][0-9]|2[0-3]):[0-5][0-9]$');
  final String start, end;

  JsonMap toJson() => {'start': start, 'end': end};
}

/// Notification delivery settings shared by all devices paired to a computer.
class NotificationPolicy {
  factory NotificationPolicy.fromJson(JsonMap data) {
    final enabled = data['enabled'], onlyAway = data['onlyAway'];
    if (enabled is! bool ||
        onlyAway is! bool ||
        !data.containsKey('quietHours')) {
      throw const FormatException('Invalid notification policy');
    }
    final rawCategories = jsonObject(data['categories']);
    final categories = <NotificationCategory, bool>{};
    for (final category in NotificationCategory.values) {
      final value = rawCategories[category.name];
      if (value is! bool) {
        throw const FormatException('Invalid notification policy category');
      }
      categories[category] = value;
    }
    final workerResults = data['workerResults'];
    if (workerResults != null && workerResults is! bool) {
      throw const FormatException('Invalid notification policy workerResults');
    }
    final quietHours = data['quietHours'];
    return NotificationPolicy._(
      enabled: enabled,
      onlyAway: onlyAway,
      categories: Map.unmodifiable(categories),
      quietHours: quietHours == null
          ? null
          : NotificationQuietHours.fromJson(jsonObject(quietHours)),
      workerResults: workerResults as bool? ?? false,
    );
  }

  const NotificationPolicy._({
    required this.enabled,
    required this.onlyAway,
    required this.categories,
    required this.quietHours,
    required this.workerResults,
  });

  final bool enabled, onlyAway, workerResults;
  final Map<NotificationCategory, bool> categories;
  final NotificationQuietHours? quietHours;
}

/// Only supplied values replace settings. To turn off quiet hours, set
/// [clearQuietHours]. Omitting both quiet-hours fields leaves them untouched.
class NotificationPolicyPatch {
  NotificationPolicyPatch({
    this.enabled,
    Map<NotificationCategory, bool>? categories,
    this.onlyAway,
    this.quietHours,
    this.clearQuietHours = false,
    this.workerResults,
  }) : categories = categories == null ? null : Map.unmodifiable(categories) {
    if (clearQuietHours && quietHours != null) {
      throw ArgumentError('Cannot set and clear notification quiet hours');
    }
  }

  final bool? enabled, onlyAway, workerResults;
  final Map<NotificationCategory, bool>? categories;
  final NotificationQuietHours? quietHours;
  final bool clearQuietHours;

  JsonMap toJson() => {
    'enabled': ?enabled,
    if (categories case final categories?)
      'categories': {
        for (final entry in categories.entries) entry.key.name: entry.value,
      },
    'onlyAway': ?onlyAway,
    if (quietHours != null || clearQuietHours)
      'quietHours': quietHours?.toJson(),
    'workerResults': ?workerResults,
  };
}
