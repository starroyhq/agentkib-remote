import 'dart:io';

import 'package:agentkib_remote/conversations/photo_copies.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('photo-sweep-'));
  tearDown(() => folder.deleteSync(recursive: true));

  test('sweeps picker copies older than a day and nothing else', () async {
    final now = DateTime(2026, 12, 2, 9);
    File file(String name, Duration age) => File('${folder.path}/$name')
      ..writeAsBytesSync([1])
      ..setLastModifiedSync(now.subtract(age));
    final old = file('image_picker_OLD.jpg', const Duration(hours: 25));
    final fresh = file('image_picker_NEW.jpg', const Duration(hours: 23));
    final other = file('agentkib-diagnostics.json', const Duration(days: 3));
    await PhotoCopies.sweep(directory: folder, now: now);
    expect(old.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
    expect(other.existsSync(), isTrue);
  });

  test('only claims the photo picker file names', () {
    expect(PhotoCopies.owns('/tmp/image_picker_A1B2.jpg'), isTrue);
    expect(PhotoCopies.owns('/tmp/photo.jpg'), isFalse);
    expect(PhotoCopies.owns('/tmp/image_picker_x/photo.jpg'), isFalse);
  });
}
