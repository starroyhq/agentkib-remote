import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';

import 'composer_attachments.dart';
import 'conversation_controller.dart';
import 'conversation_screen.dart' show attachmentMime;
import 'photo_copies.dart';
import 'photo_picking.dart';

/// Uploads [photos] one at a time until one is not taken or [proceed] says to
/// stop, and returns whether every photo was taken. Each upload holds its own
/// copy; failed photos stay on the strip to retry.
Future<bool> uploadPhotos(
  ConversationController controller,
  List<XFile> photos, {
  required bool Function() proceed,
}) async {
  for (final photo in photos) {
    if (!proceed()) return false;
    final compressed = await photoWasCompressed(photo);
    final length = await photo.length();
    final preview = await imagePreviewForXFile(photo);
    if (!proceed()) return false;
    final uploaded = await controller.startUpload(
      photo.name,
      photo.mimeType ?? attachmentMime(photo.name),
      openStream: () => photo.openRead(),
      size: length,
      compressed: compressed,
      previewFilePath: preview.filePath,
      previewBytes: preview.bytes,
      photoCopy: photo.path,
    );
    if (!uploaded) return false;
  }
  return true;
}

/// Uploads photos just picked in a conversation, then lets go of the picker's
/// hold on every copy: the uploads hold the ones they started.
Future<bool> uploadPickedPhotos(
  ConversationController controller,
  List<XFile> photos, {
  required bool Function() proceed,
}) async {
  try {
    return await uploadPhotos(controller, photos, proceed: proceed);
  } finally {
    for (final photo in photos) {
      unawaited(PhotoCopies.release(photo.path));
    }
  }
}

/// Uploads the photos the new session form handed off once the conversation
/// is [ready], then ends the holds the form passed on.
Future<bool> uploadHandedOffPhotos(
  ConversationController controller,
  List<XFile> photos, {
  required Future<bool> Function() ready,
  required bool Function() proceed,
}) async {
  try {
    if (!await ready()) return false;
    return await uploadPhotos(controller, photos, proceed: proceed);
  } finally {
    for (final photo in photos) {
      unawaited(PhotoCopies.takeOver(photo.path));
    }
  }
}

/// Opens the conversation the new session form created with [open], which
/// calls `launched` once the conversation page has taken the photos on. If it
/// never does, the holds the form handed off for [photos] end here.
Future<void> openWithHandedOffPhotos(
  List<XFile> photos,
  Future<void> Function(void Function() launched) open,
) async {
  var launched = false;
  try {
    await open(() => launched = true);
  } finally {
    if (!launched) {
      await Future.wait([
        for (final photo in photos) PhotoCopies.takeOver(photo.path),
      ]);
    }
  }
}

/// Resolves a memory-safe thumbnail source for [image]: uses its file path
/// directly when the file exists on disk so full photo bytes are never held
/// in Dart memory, and falls back to a downscaled thumbnail PNG only for
/// in-memory [XFile] instances without an on-disk path.
Future<({String? filePath, Uint8List? bytes})> imagePreviewForXFile(
  XFile image,
) async {
  final path = image.path;
  if (path.isNotEmpty && File(path).existsSync()) {
    return (filePath: path, bytes: null);
  }
  try {
    final raw = await image.readAsBytes();
    if (raw.length <= 256 * 1024) {
      return (filePath: null, bytes: raw);
    }
    final thumb = await buildAttachmentImageThumbnailBytes(raw);
    return (filePath: null, bytes: thumb);
  } catch (_) {
    return (filePath: null, bytes: null);
  }
}
