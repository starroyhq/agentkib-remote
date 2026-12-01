import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// The scaled-down copies the photo picker writes into the temporary
/// directory (`image_picker_<GUID>.<ext>` on iOS) so a photo can be sent.
///
/// A copy is deleted once its photo was sent and accepted, or removed from the
/// draft. A failed or unconfirmed send keeps it so the photo can be retried.
/// Copies left behind (a closed draft, a crash) are swept at launch once they
/// are a day old.
abstract final class PhotoCopies {
  static final _name = RegExp(r'^image_picker_[^/\\]+$');
  static const maxAge = Duration(hours: 24);

  /// Only files the photo picker made; anything else is never deleted.
  static bool owns(String path) => _name.hasMatch(path.split('/').last);

  static Future<void> discard(String? path) async {
    if (path == null || !owns(path)) return;
    try {
      await File(path).delete();
    } on FileSystemException {
      // Already gone, or the system cleaned the temporary directory.
    }
  }

  /// Deletes picker copies older than [maxAge] from [directory] (the app's
  /// temporary directory by default).
  static Future<void> sweep({Directory? directory, DateTime? now}) async {
    try {
      final folder = directory ?? await getTemporaryDirectory();
      final cutoff = (now ?? DateTime.now()).subtract(maxAge);
      await for (final entry in folder.list(followLinks: false)) {
        if (entry is! File || !owns(entry.path)) continue;
        try {
          if ((await entry.lastModified()).isBefore(cutoff)) {
            await entry.delete();
          }
        } on FileSystemException {
          // Deleted meanwhile.
        }
      }
    } on Object {
      // A sweep that cannot read the directory waits for the next launch.
    }
  }
}
