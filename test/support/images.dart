import 'dart:typed_data';

List<int> u16(int value) => [value >> 8 & 255, value & 255];
List<int> u32(int value) => [...u16(value >> 16), ...u16(value & 0xFFFF)];

/// The start of a PNG [width] × [height]; nothing after its header is read.
Uint8List png(int width, int height) => Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  ...u32(13), ...'IHDR'.codeUnits, ...u32(width), ...u32(height),
  8, 2, 0, 0, 0,
]);

/// The start of a JPEG [width] × [height] whose frame header ([frame]) comes
/// after JFIF, [exif] bytes of metadata and a quantization table, as a
/// photo's does.
Uint8List jpeg(int width, int height, {int frame = 0xC0, int exif = 30000}) =>
    Uint8List.fromList([
      0xFF, 0xD8, //
      0xFF, 0xE0, ...u16(16), ...'JFIF'.codeUnits, 0, 1, 1, 0, 0, 1, 0, 1,
      0, 0, //
      0xFF, 0xE1, ...u16(exif + 2), ...List.filled(exif, 0), //
      0xFF, 0xFF, // a fill byte before the next marker
      0xFF, 0xDB, ...u16(67), ...List.filled(65, 1), //
      0xFF, frame, ...u16(17), 8, ...u16(height), ...u16(width), 3,
      ...List.filled(9, 0),
    ]);
