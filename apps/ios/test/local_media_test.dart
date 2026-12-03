import 'dart:io';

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
      expect(
        await media.copy(
          file('Focus/Alice/Semi-Guided Andy 120 min.mp3'),
          'Change',
        ),
        isNull,
      );
      expect(await File(alice!.filePath).readAsString(), 'audio');
      await media.remove(alice);
      expect(await File(alice.filePath).exists(), isFalse);
      expect(await File(bob!.filePath).exists(), isTrue);
      await media.remove(Track.fromImportedPath(original.path));
      expect(await original.readAsString(), 'not the same');
    },
  );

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
