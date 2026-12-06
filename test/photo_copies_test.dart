import 'dart:io';

import 'package:agentkib_remote/conversations/photo_copies.dart';
import 'package:agentkib_remote/conversations/photo_uploads.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('photo-sweep-'));
  tearDown(() => folder.deleteSync(recursive: true));

  File file(String path, {DateTime? modified}) {
    final made = File('${folder.path}/$path')
      ..createSync(recursive: true)
      ..writeAsBytesSync([1]);
    if (modified != null) made.setLastModifiedSync(modified);
    return made;
  }

  test('adopts a picker copy into its own folder under the same name', () async {
    final picked = file('image_picker_A1B2.jpg');
    final adopted = await PhotoCopies.adopt(
      XFile(picked.path, mimeType: 'image/jpeg'),
      temporary: folder,
    );
    expect(picked.existsSync(), isFalse);
    expect(
      adopted.path,
      endsWith('/${PhotoCopies.folderName}/image_picker_A1B2.jpg'),
    );
    expect(adopted.name, 'image_picker_A1B2.jpg');
    expect(adopted.mimeType, 'image/jpeg');
    expect(PhotoCopies.owns(adopted.path), isTrue);
    await PhotoCopies.release(adopted.path);
    expect(File(adopted.path).existsSync(), isFalse);
  });

  test('never hands out the same path twice in a run', () async {
    final first = await PhotoCopies.adopt(
      XFile(file('IMG_0001.jpg').path),
      temporary: folder,
    );
    await PhotoCopies.release(first.path);
    expect(File(first.path).existsSync(), isFalse);
    final second = await PhotoCopies.adopt(
      XFile(file('IMG_0001.jpg').path),
      temporary: folder,
    );
    expect(second.path, isNot(first.path));
    // A stray release of the first copy leaves the second alone.
    await PhotoCopies.release(first.path);
    expect(File(second.path).existsSync(), isTrue);
    await PhotoCopies.release(second.path);
  });

  test('neither moves into nor sweeps a folder that is a link', () async {
    final elsewhere = Directory.systemTemp.createTempSync('photo-elsewhere-');
    addTearDown(() => elsewhere.deleteSync(recursive: true));
    final old = File('${elsewhere.path}/old.jpg')..writeAsBytesSync([1]);
    old.setLastModifiedSync(DateTime(2020));
    Link('${folder.path}/${PhotoCopies.folderName}').createSync(elsewhere.path);
    final picked = file('image_picker_LINK.jpg');
    final adopted = await PhotoCopies.adopt(
      XFile(picked.path),
      temporary: folder,
    );
    expect(adopted.path, picked.path);
    expect(PhotoCopies.owns(adopted.path), isFalse);
    await PhotoCopies.sweep(temporary: folder);
    expect(old.existsSync(), isTrue);
  });

  group('a conversation created with photos', () {
    Future<XFile> handedOff(String name) async {
      final adopted = await PhotoCopies.adopt(
        XFile(file(name).path),
        temporary: folder,
      );
      PhotoCopies.handOff(adopted.path);
      return adopted;
    }

    test('lets go of the photos when its page never opens', () async {
      final photo = await handedOff('never-opened.jpg');
      await openWithHandedOffPhotos([photo], (launched) async {});
      expect(File(photo.path).existsSync(), isFalse);
    });

    test('lets go of the photos when opening its page fails', () async {
      final photo = await handedOff('failed-open.jpg');
      await expectLater(
        openWithHandedOffPhotos([photo], (launched) async => throw StateError('gone')),
        throwsStateError,
      );
      expect(File(photo.path).existsSync(), isFalse);
    });

    test('leaves the photos to its page once it opens', () async {
      final photo = await handedOff('opened.jpg');
      await openWithHandedOffPhotos([photo], (launched) async => launched());
      expect(File(photo.path).existsSync(), isTrue);
      await PhotoCopies.takeOver(photo.path);
      expect(File(photo.path).existsSync(), isFalse);
    });
  });

  test('leaves a photo outside the temporary directory where it is', () async {
    final elsewhere = Directory.systemTemp.createTempSync('photo-elsewhere-');
    addTearDown(() => elsewhere.deleteSync(recursive: true));
    final photo = File('${elsewhere.path}/image_picker_X.jpg')
      ..writeAsBytesSync([1]);
    final adopted = await PhotoCopies.adopt(
      XFile(photo.path),
      temporary: folder,
    );
    expect(adopted.path, photo.path);
    expect(PhotoCopies.owns(photo.path), isFalse);
    await PhotoCopies.release(photo.path);
    expect(photo.existsSync(), isTrue);
  });

  test('deletes a copy only when its last hold ends', () async {
    final adopted = await PhotoCopies.adopt(
      XFile(file('image_picker_S.jpg').path),
      temporary: folder,
    );
    PhotoCopies.hold(adopted.path);
    await PhotoCopies.release(adopted.path);
    expect(File(adopted.path).existsSync(), isTrue);
    await PhotoCopies.release(adopted.path);
    expect(File(adopted.path).existsSync(), isFalse);
  });

  test('a handed-off hold ends once, however often it is taken over', () async {
    final adopted = await PhotoCopies.adopt(
      XFile(file('image_picker_H.jpg').path),
      temporary: folder,
    );
    PhotoCopies.hold(adopted.path);
    PhotoCopies.handOff(adopted.path);
    await PhotoCopies.takeOver(adopted.path);
    await PhotoCopies.takeOver(adopted.path);
    expect(File(adopted.path).existsSync(), isTrue);
    await PhotoCopies.release(adopted.path);
    expect(File(adopted.path).existsSync(), isFalse);
  });

  test('sweeps only its own folder', () async {
    final now = DateTime(2026, 12, 2, 9);
    final day = const Duration(hours: 25);
    final owned = '${PhotoCopies.folderName}/image_picker';
    final old = file('$owned-OLD.jpg', modified: now.subtract(day));
    final fresh = file(
      '$owned-NEW.jpg',
      modified: now.subtract(const Duration(hours: 23)),
    );
    // The file picker leaves a Files import in the temporary directory under
    // its own name, which can look like the photo picker's.
    final imported = file('image_picker_customer.jpg', modified: now.subtract(day));
    final other = file('agentkib-diagnostics.json', modified: now.subtract(day));
    await PhotoCopies.sweep(temporary: folder, now: now);
    expect(old.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
    expect(imported.existsSync(), isTrue);
    expect(other.existsSync(), isTrue);
  });
}
