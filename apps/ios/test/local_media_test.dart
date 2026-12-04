import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:tapedeck_ios/local_media.dart';
import 'package:tapedeck_ios/tapedeck_core.dart';

void main() {
  late Directory scratch;
  late Directory docs;
  late TapeMedia media;

  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('tapedeck-ios-test-');
    docs = await Directory(p.join(scratch.path, 'Documents')).create();
    media = TapeMedia(documents: () async => docs);
  });
  tearDown(() => scratch.delete(recursive: true));

  test(
    'the Files picker accepts one or several audio files and copies the original names',
    () async {
      final picker = _FakeFilePicker();
      final importer = PlatformTapeDeckImporter(picker: picker);
      final first = File(p.join(scratch.path, 'provider-cache-1'))
        ..writeAsStringSync('audio one');
      final second = File(p.join(scratch.path, 'provider-cache-2'))
        ..writeAsStringSync('audio two');
      PlatformFile picked(String name, File file) =>
          PlatformFile(name: name, path: file.path, size: file.lengthSync());

      picker.selection = FilePickerResult([
        picked('Semi-Guided Session.MP3', first),
      ]);
      final single = (await importer.importFiles())!.single;
      final imported = await media.copy(single, 'Evening');
      expect(imported?.title, 'Semi-Guided Session');
      expect(imported?.category, 'Evening');
      expect(await File(imported!.filePath).readAsString(), 'audio one');

      picker.selection = FilePickerResult([
        picked('Semi-Guided Session.MP3', first),
        picked('Other.wav', second),
      ]);
      final batch = (await importer.importFiles())!;
      expect(batch.map((file) => file.displayPath), [
        'Semi-Guided Session.MP3',
        'Other.wav',
      ]);
      expect(
        await media.copy(batch.first, 'Evening', existing: [imported]),
        isNull,
      );
      final other = await media.copy(batch.last, '', existing: [imported]);
      expect(await File(other!.filePath).readAsString(), 'audio two');
      expect(await first.readAsString(), 'audio one');
      expect(await second.readAsString(), 'audio two');
    },
  );

  test('unreadable picker results and cache collisions are reported', () async {
    final picker = _FakeFilePicker();
    final importer = PlatformTapeDeckImporter(picker: picker);
    expect(await importer.importFiles(), isNull); // Cancelled.
    picker.selection = FilePickerResult([]);
    await expectLater(importer.importFiles(), throwsFormatException);
    picker.selection = FilePickerResult([
      PlatformFile(name: 'Unavailable.wav', size: 0),
      PlatformFile(
        name: 'Missing.wav',
        size: 10,
        path: p.join(scratch.path, 'gone'),
      ),
      PlatformFile(
        name: 'Dub.wav',
        size: 10,
        path: p.join(scratch.path, 'same'),
      ),
      PlatformFile(
        name: 'Dub.wav',
        size: 10,
        path: p.join(scratch.path, 'same'),
      ),
    ]);
    final files = (await importer.importFiles())!;
    for (final (index, file) in files.indexed) {
      await expectLater(
        media.copy(file, ''),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains(switch (index) {
              0 => 'could not read',
              1 => 'no longer available',
              _ => 'same name',
            }),
          ),
        ),
      );
    }
    expect(
      await Directory(p.join(docs.path, 'TapeDeckMedia')).list().isEmpty,
      isTrue,
    );
  });

  test(
    'folder copies preserve structure and names, never overwrite or delete originals',
    () async {
      final original = File(p.join(scratch.path, 'original.mp3'))
        ..writeAsStringSync('audio');
      ImportedAudioSource file(String path) => ImportedAudioSource(
        displayPath: path,
        copyTo: (path) async {
          await original.copy(path);
        },
      );
      final alice = await media.copy(
        file('Focus/Alice/Semi-Guided Andy 120 min.mp3'),
        'Calm',
      );
      final bob = await media.copy(
        file('Focus/Bob/Semi-Guided Andy 120 min.mp3'),
        '',
      );
      expect(alice?.title, 'Semi-Guided Andy 120 min');
      expect(alice?.category, 'Calm');
      expect(bob?.category, '');
      expect(
        alice?.filePath,
        p.join(
          docs.path,
          'TapeDeckMedia/Focus/Alice/Semi-Guided Andy 120 min.mp3',
        ),
      );
      await original.writeAsString('not the same');
      final changed = await media.copy(
        file('Focus/Alice/Semi-Guided Andy 120 min.mp3'),
        'Change',
        existing: [alice!, bob!],
      );
      expect(changed?.slug, isNot(alice.slug));
      expect(await File(changed!.filePath).readAsString(), 'not the same');
      expect(await File(alice.filePath).readAsString(), 'audio');
      await media.remove(alice);
      expect(await File(alice.filePath).exists(), isFalse);
      expect(await File(bob.filePath).exists(), isTrue);
      expect(await File(changed.filePath).exists(), isTrue);
      await media.remove(Track.fromImportedPath(original.path));
      expect(await original.readAsString(), 'not the same');
    },
  );

  test(
    'only identical audio in the same theme with the same name is skipped',
    () async {
      ImportedAudioSource file(String audio, {String name = 'Shared.wav'}) =>
          ImportedAudioSource(
            displayPath: name,
            copyTo: (path) async {
              await File(path).writeAsString(audio);
            },
          );
      final first = (await media.copy(file('audio one'), 'Evening'))!;
      final legacy = Track.fromJson(
        first.toJson()..remove('originalImportPath'),
      );
      expect(
        await media.copy(file('audio one'), 'Evening', existing: [legacy]),
        isNull,
      );

      final differentAudio = (await media.copy(
        file('audio two'),
        'Evening',
        existing: [legacy],
      ))!;
      final differentTheme = (await media.copy(
        file('audio one'),
        'Morning',
        existing: [legacy, differentAudio],
      ))!;
      final differentName = await media.copy(
        file('audio one', name: 'Another.wav'),
        'Evening',
        existing: [legacy, differentAudio, differentTheme],
      );
      expect(differentName, isNotNull);
      expect({
        first.slug,
        differentAudio.slug,
        differentTheme.slug,
      }, hasLength(3));
      expect({
        first.filePath,
        differentAudio.filePath,
        differentTheme.filePath,
      }, hasLength(3));
      for (final tape in [first, differentAudio, differentTheme]) {
        expect(tape.title, 'Shared');
        expect(tape.importDisplayPath, 'Shared.wav');
      }
      final saved = Track.fromJson(differentAudio.toJson());
      expect(saved.importDisplayPath, 'Shared.wav');
      expect(saved.slug, differentAudio.slug);
      expect(
        await media.copy(
          file('audio two'),
          'Evening',
          existing: [legacy, saved],
        ),
        isNull,
      );
      expect(await File(differentAudio.filePath).readAsString(), 'audio two');
      await media.remove(saved);
      expect(await File(differentAudio.filePath).exists(), isFalse);
      expect(await File(first.filePath).readAsString(), 'audio one');
      expect(await File(differentTheme.filePath).readAsString(), 'audio one');
    },
  );

  test('an occupied storage path is never overwritten', () async {
    final directory = await Directory(
      p.join(docs.path, 'TapeDeckMedia'),
    ).create();
    final unlisted = await File(
      p.join(directory.path, 'Shared.wav'),
    ).writeAsString('keep me');
    ImportedAudioSource file(String audio) => ImportedAudioSource(
      displayPath: 'Shared.wav',
      copyTo: (path) async {
        await File(path).writeAsString(audio);
      },
    );
    final tracks = await Future.wait([
      media.copy(file('one'), 'Evening'),
      media.copy(file('two'), 'Morning'),
    ]);
    expect(tracks.map((track) => track?.filePath).toSet(), hasLength(2));
    expect(await File(tracks.first!.filePath).readAsString(), 'one');
    expect(await File(tracks.last!.filePath).readAsString(), 'two');
    expect(await unlisted.readAsString(), 'keep me');
  });

  test(
    'invalid paths and partial copies never create a library tape',
    () async {
      var calls = 0;
      ImportedAudioSource source(String path) => ImportedAudioSource(
        displayPath: path,
        copyTo: (dest) async {
          calls++;
          await File(dest).writeAsString('partial');
          throw const FormatException('copy failed');
        },
      );
      await expectLater(
        media.copy(source('Focus/../outside.wav'), ''),
        throwsFormatException,
      );
      expect(calls, 0);
      await expectLater(
        media.copy(source('Focus/inside.wav'), ''),
        throwsFormatException,
      );
      expect(calls, 1);
      expect(
        Directory(p.join(docs.path, 'TapeDeckMedia/Focus')).listSync(),
        isEmpty,
      );
    },
  );

  test(
    'stored tracks survive a changed Documents directory and keep their metadata',
    () async {
      final tape = await media.copy(
        ImportedAudioSource(
          displayPath: 'Focus/Original.wav',
          copyTo: (path) async {
            await File(path).writeAsString('audio');
          },
        ),
        'Evening',
      );
      final legacy = Track(
        slug: 'legacy-slug',
        title: 'Edited title',
        category: 'Custom',
        teacher: 'Teacher',
        filePath:
            '/private/var/mobile/old-id/Documents/TapeDeckMedia/Focus/Original.wav',
        durationSeconds: 120,
      );
      final restored = TapeMedia.resolveStoredTrack(
        docs,
        Track.fromJson(legacy.toJson()),
      );
      expect(restored?.filePath, tape?.filePath);
      expect(restored?.slug, 'legacy-slug');
      expect(restored?.title, 'Edited title');
      expect(restored?.category, 'Custom');
      expect(restored?.durationSeconds, 120);
    },
  );

  test('quote codec accepts Web format and an empty collection', () {
    final quotes = decodeQuoteJson(
      '[{"text":" Take a moment "},{"text":"Ready","author":" Alex "}]',
    );
    expect(quotes.map((quote) => quote.toJson()), [
      {'text': 'Take a moment', 'author': ''},
      {'text': 'Ready', 'author': 'Alex'},
    ]);
    expect(
      decodeQuoteJson(encodeQuoteJson(quotes)).map((quote) => quote.text),
      ['Take a moment', 'Ready'],
    );
    expect(decodeQuoteJson('[]'), isEmpty);
    expect(() => decodeQuoteJson('[{"text":""}]'), throwsFormatException);
    expect(() => decodeQuoteJson('{}'), throwsFormatException);
  });
}

class _FakeFilePicker extends FilePicker {
  FilePickerResult? selection;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    void Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    expect(type, FileType.custom);
    expect(allowedExtensions, containsAll(['mp3', 'm4a', 'wav']));
    expect(allowMultiple, isTrue);
    expect(withData, isFalse);
    return selection;
  }
}
