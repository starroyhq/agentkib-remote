import 'dart:io';

import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

/// The scaled-down copies the photo picker writes into the app's temporary
/// directory so a photo can be sent.
///
/// Right after a pick, [adopt] moves each copy into AgentKib's own folder in
/// the temporary directory; only files in that folder are ever deleted, so a
/// file imported from Files (which the file picker also leaves in the
/// temporary directory, under its own name) is never touched.
///
/// Everything that still needs a copy holds it: the new session form, an
/// upload on the composer strip, an attachment in a draft. The copy is deleted
/// when the last hold is let go: the photo was sent and accepted, removed from
/// the draft or the form, or its failed upload card was closed. A failed or
/// unconfirmed send keeps its hold so the photo can be retried. Copies left
/// behind (a closed draft, a crash) are swept at launch once they are a day
/// old.
abstract final class PhotoCopies {
  static const folderName = 'agentkib-photo-copies';
  static const maxAge = Duration(hours: 24);

  static final _holds = <String, int>{};
  static final _handedOff = <String>{};
  // Paths handed out in this run: a later photo with the same name gets its
  // own path, so a stray release can never delete another photo's copy.
  static final _used = <String>{};

  /// Moves a copy the photo picker made into AgentKib's folder and takes the
  /// first hold on it. A photo outside the temporary directory, or one that
  /// cannot be moved, is returned as it is and never deleted.
  static Future<XFile> adopt(XFile photo, {Directory? temporary}) async {
    if (photo.path.isEmpty) return photo;
    try {
      final root = await (temporary ?? await getTemporaryDirectory())
          .resolveSymbolicLinks();
      final source = await File(photo.path).resolveSymbolicLinks();
      if (!source.startsWith('$root/')) return photo;
      final path = '$root/$folderName';
      // Only a real folder: a link could point anywhere.
      if (await FileSystemEntity.isLink(path)) return photo;
      final folder = await Directory(path).create();
      final name = source.split('/').last;
      var target = File('${folder.path}/$name');
      for (
        var i = 1;
        await target.exists() || _used.contains(target.path);
        i++
      ) {
        target = File('${folder.path}/$i-$name');
      }
      final moved = await File(source).rename(target.path);
      _holds[moved.path] = 1;
      _used.add(moved.path);
      return XFile(moved.path, mimeType: photo.mimeType);
    } on Object {
      return photo;
    }
  }

  /// Whether [path] is a copy [adopt] moved in and something still holds.
  static bool owns(String? path) => path != null && _holds.containsKey(path);

  /// Takes one more hold on an adopted copy; anything else is ignored.
  static void hold(String? path) {
    if (owns(path)) _holds[path!] = _holds[path]! + 1;
  }

  /// Lets go of one hold; the copy is deleted once none is left.
  static Future<void> release(String? path) async {
    if (!owns(path)) return;
    final left = _holds[path!]! - 1;
    if (left > 0) {
      _holds[path] = left;
      return;
    }
    _holds.remove(path);
    _handedOff.remove(path);
    try {
      await File(path).delete();
    } on FileSystemException {
      // Already gone, or the system cleaned the temporary directory.
    }
  }

  /// The new session form passes its holds on to the conversation it opens,
  /// which ends them with [takeOver] once its uploads hold the copies.
  static void handOff(String? path) {
    if (owns(path)) _handedOff.add(path!);
  }

  /// Ends a hold [handOff] passed on, once, however often it is asked.
  static Future<void> takeOver(String? path) async {
    if (path != null && _handedOff.remove(path)) await release(path);
  }

  /// Deletes copies older than [maxAge] in AgentKib's folder that nothing in
  /// this run holds. Nothing outside the folder is looked at.
  static Future<void> sweep({Directory? temporary, DateTime? now}) async {
    try {
      final root = await (temporary ?? await getTemporaryDirectory())
          .resolveSymbolicLinks();
      final folder = Directory('$root/$folderName');
      if (await FileSystemEntity.isLink(folder.path) ||
          !await folder.exists()) {
        return;
      }
      final cutoff = (now ?? DateTime.now()).subtract(maxAge);
      await for (final entry in folder.list(followLinks: false)) {
        if (entry is! File || _holds.containsKey(entry.path)) continue;
        try {
          if ((await entry.lastModified()).isBefore(cutoff)) {
            await entry.delete();
          }
        } on FileSystemException {
          // Deleted meanwhile.
        }
      }
    } on Object {
      // A sweep that cannot read the folder waits for the next launch.
    }
  }
}
