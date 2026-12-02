import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapedeck_ios/sample_tapes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'extracts the two bundled WAV files into a separate directory',
    () async {
      final docs = await Directory.systemTemp.createTemp(
        'tapedeck-sample-test-',
      );
      addTearDown(() => docs.delete(recursive: true));

      final first = await loadSampleTracks(docs);
      expect(first.map((track) => track.title), ['Soft Chimes', 'Pulse Loop']);
      expect(first.map((track) => track.durationSeconds), [8, 6]);
      expect(first.map((track) => track.category).toSet(), {'Sample tapes'});
      for (final track in first) {
        expect(
          File(track.filePath).parent.path,
          '${docs.path}/TapeDeckSamples',
        );
        final bytes = await File(track.filePath).readAsBytes();
        expect(String.fromCharCodes(bytes.take(4)), 'RIFF');
      }

      final second = await loadSampleTracks(docs);
      expect(
        second.map((track) => track.filePath),
        first.map((t) => t.filePath),
      );
      expect(await File(first.first.filePath).parent.list().length, 2);
    },
  );
}
