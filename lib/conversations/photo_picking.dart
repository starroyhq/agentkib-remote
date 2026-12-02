import 'dart:io' show IOException;
import 'dart:math' as math;

import 'package:image_picker/image_picker.dart';

import 'photo_copies.dart';

/// The longest side, in pixels, of a photo the phone sends. The picker scales
/// a larger photo down to it and saves it as JPEG before it uploads: a
/// full-size phone photo is often around 10 MB as JPEG, while Claude Code
/// takes at most 4 MB per image and 12 MB per message, and agents look at
/// images no larger than this anyway.
const photoMaxSide = 2048;

/// The JPEG quality photos are saved at.
const photoQuality = 85;

/// How many photos one pick may add.
const photoPickLimit = 10;

/// Photos chosen in the library (up to [limit]), or one taken with the
/// camera, already scaled down and compressed for sending by the platform's
/// picker, which does it natively and fast. Each copy is adopted by
/// [PhotoCopies] and held for the caller, which lets go of it.
Future<List<XFile>> pickPhotos(
  ImagePicker picker, {
  required bool camera,
  int limit = photoPickLimit,
}) async {
  const side = photoMaxSide * 1.0;
  if (camera) {
    final photo = await picker.pickImage(
      source: ImageSource.camera,
      maxWidth: side,
      maxHeight: side,
      imageQuality: photoQuality,
    );
    return [if (photo != null) await PhotoCopies.adopt(photo)];
  }
  final photos = await picker.pickMultiImage(
    maxWidth: side,
    maxHeight: side,
    imageQuality: photoQuality,
    limit: limit,
  );
  return [for (final photo in photos) await PhotoCopies.adopt(photo)];
}

/// Whether [photo], picked by [pickPhotos], was larger than [photoMaxSide]
/// and so was scaled down: the picker leaves the longest side of such a
/// photo at exactly that size. A photo whose size cannot be read counts as
/// not compressed; this only decides whether to say so.
Future<bool> photoWasCompressed(XFile photo) async {
  final head = <int>[];
  try {
    final end = math.min(await photo.length(), _headBytes);
    await for (final chunk in photo.openRead(0, end)) {
      head.addAll(chunk);
    }
  } on IOException {
    return false;
  }
  final size = imageDimensions(head);
  return size != null && math.max(size.width, size.height) >= photoMaxSide;
}

// A JPEG's frame header follows its metadata, which may hold a thumbnail.
const _headBytes = 512 * 1024;

/// The pixel size in the header of a PNG, GIF or JPEG, or null for any other
/// format or a header cut short.
({int width, int height})? imageDimensions(List<int> bytes) {
  int u16(int at) => bytes[at] << 8 | bytes[at + 1];
  int u32(int at) => u16(at) << 16 | u16(at + 2);
  if (bytes.length >= 24 && _startsWith(bytes, _pngSignature)) {
    return (width: u32(16), height: u32(20));
  }
  if (bytes.length >= 10 &&
      (_startsWith(bytes, 'GIF87a'.codeUnits) ||
          _startsWith(bytes, 'GIF89a'.codeUnits))) {
    return (width: bytes[6] | bytes[7] << 8, height: bytes[8] | bytes[9] << 8);
  }
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
  var at = 2;
  while (at + 3 < bytes.length) {
    if (bytes[at] != 0xFF) return null;
    final marker = bytes[at + 1];
    if (marker == 0xFF) {
      at += 1;
    } else if (marker == 0x01 || marker >= 0xD0 && marker <= 0xD7) {
      at += 2;
    } else if (marker == 0xD9 || marker == 0xDA) {
      // The image ends, or its data starts, before any frame header.
      return null;
    } else if (_jpegFrames.contains(marker)) {
      if (at + 8 >= bytes.length) return null;
      return (width: u16(at + 7), height: u16(at + 5));
    } else {
      at += 2 + u16(at + 2);
    }
  }
  return null;
}

const _pngSignature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

// Start-of-frame markers: every SOFn except DHT (C4), JPG (C8) and DAC (CC).
const _jpegFrames = {
  0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, //
  0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF,
};

bool _startsWith(List<int> bytes, List<int> prefix) {
  for (var index = 0; index < prefix.length; index++) {
    if (bytes[index] != prefix[index]) return false;
  }
  return true;
}
