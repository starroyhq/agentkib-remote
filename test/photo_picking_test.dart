import 'dart:io';

import 'package:agentkib_remote/conversations/photo_picking.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

import 'support/images.dart';

XFile _photo(Uint8List bytes) =>
    XFile.fromData(bytes, path: '/synthetic/photo', length: bytes.length);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('imageDimensions', () {
    test('reads the size in PNG, GIF and JPEG headers', () {
      expect(imageDimensions(png(2048, 1536)), (width: 2048, height: 1536));
      expect(imageDimensions([...'GIF89a'.codeUnits, 0x00, 0x08, 0x00, 0x06]), (
        width: 2048,
        height: 1536,
      ));
      expect(imageDimensions(jpeg(1536, 2048)), (width: 1536, height: 2048));
      // Progressive JPEG.
      expect(imageDimensions(jpeg(2048, 1152, frame: 0xC2)), (
        width: 2048,
        height: 1152,
      ));
    });

    test('anything else, or a header cut short, has no size', () {
      expect(imageDimensions(const []), isNull);
      expect(imageDimensions('not an image'.codeUnits), isNull);
      expect(imageDimensions(png(10, 10).sublist(0, 20)), isNull);
      final photo = jpeg(4000, 3000);
      expect(imageDimensions(photo.sublist(0, photo.length - 12)), isNull);
      // Scan data before any frame header.
      expect(
        imageDimensions([0xFF, 0xD8, 0xFF, 0xDA, ...u16(8), 0, 0, 0, 0]),
        isNull,
      );
    });
  });

  group('photoWasCompressed', () {
    test(
      'a photo the picker scaled down to the limit was compressed',
      () async {
        expect(await photoWasCompressed(_photo(png(2048, 1536))), isTrue);
        expect(await photoWasCompressed(_photo(jpeg(1152, 2048))), isTrue);
      },
    );

    test(
      'a smaller photo, or one whose size cannot be read, was not',
      () async {
        expect(await photoWasCompressed(_photo(png(1179, 2047))), isFalse);
        expect(
          await photoWasCompressed(_photo(Uint8List.fromList([1, 2, 3]))),
          isFalse,
        );
      },
    );

    test('reads a file on disk, past a photo\'s metadata', () async {
      final folder = Directory.systemTemp.createTempSync('photo-size');
      addTearDown(() => folder.deleteSync(recursive: true));
      final large = File('${folder.path}/large.jpg')
        ..writeAsBytesSync(jpeg(2048, 1536, exif: 65000));
      expect(await photoWasCompressed(XFile(large.path)), isTrue);
      expect(
        await photoWasCompressed(XFile('${folder.path}/missing.jpg')),
        isFalse,
      );
    });
  });

  group('pickPhotos', () {
    const channel = MethodChannel('plugins.flutter.io/image_picker');
    late List<MethodCall> calls;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'pickMultiImage'
            ? ['/synthetic/a.jpg', '/synthetic/b.jpg']
            : '/synthetic/c.jpg';
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('the picker scales library photos down and compresses them', () async {
      final photos = await pickPhotos(ImagePicker(), camera: false, limit: 3);
      expect(photos.map((photo) => photo.path), [
        '/synthetic/a.jpg',
        '/synthetic/b.jpg',
      ]);
      expect(calls.single.method, 'pickMultiImage');
      expect(
        calls.single.arguments,
        allOf(
          containsPair('maxWidth', 2048.0),
          containsPair('maxHeight', 2048.0),
          containsPair('imageQuality', 85),
          containsPair('limit', 3),
        ),
      );
    });

    test('and a photo taken with the camera', () async {
      final photos = await pickPhotos(ImagePicker(), camera: true);
      expect(photos.single.path, '/synthetic/c.jpg');
      expect(calls.single.method, 'pickImage');
      expect(
        calls.single.arguments,
        allOf(
          containsPair('source', ImageSource.camera.index),
          containsPair('maxWidth', 2048.0),
          containsPair('maxHeight', 2048.0),
          containsPair('imageQuality', 85),
        ),
      );
    });
  });
}
