import 'package:flutter_test/flutter_test.dart';
import 'package:tapedeck_ios/tapedeck_core.dart';

void main() {
  test('single file import uses original file name instead of iOS temp path', () {
    final track = Track.fromImportedPath(
      '/app/Documents/TapeDeckMedia/Guided Sample 15 min.mp3',
      displayPath: 'Guided Sample 15 min.mp3',
    );

    expect(track.category, 'Imported');
    expect(track.teacher, '');
    expect(track.title, 'Sample 15 min');
    expect(track.durationSeconds, 900);
    expect(track.category, isNot(contains('TMP')));
  });

  test('folder import preserves original TapeDeck media structure', () {
    final track = Track.fromImportedPath(
      '/app/Documents/TapeDeckMedia/Guided/Sample/Guided Sample 15 min.mp3',
      displayPath: 'media/Guided/Sample/Guided Sample 15 min.mp3',
    );

    expect(track.category, 'Guided');
    expect(track.teacher, 'Sample');
    expect(track.title, 'Sample 15 min');
    expect(track.slug, startsWith('guided-sample-guided-sample-15-min'));
  });

  test('folder import display path keeps media root canonical', () {
    expect(folderImportDisplayPath('media', 'Guided/Sample/Guided Sample 15 min.mp3'), 'media/Guided/Sample/Guided Sample 15 min.mp3');
    expect(folderImportDisplayPath('My Audio', 'Guided/Sample/Guided Sample 15 min.mp3'), 'My Audio/Guided/Sample/Guided Sample 15 min.mp3');
  });

  test('plain imported files fall back to Imported category', () {
    final track = Track.fromImportedPath('/app/Documents/TapeDeckMedia/Breath 5 min.mp3');

    expect(track.category, 'Imported');
    expect(track.teacher, '');
    expect(track.title, 'Breath 5 min');
    expect(track.durationSeconds, 300);
  });

  test('formats totals and clocks like the web app', () {
    expect(formatTotal(0), '0 minutes');
    expect(formatTotal(42), 'less than 1 minute');
    expect(formatTotal(60), '1 minute');
    expect(formatTotal(125), '2 minutes');
    expect(formatClock(const Duration(seconds: 65)), '1:05');
    expect(formatClock(const Duration(seconds: 3661)), '1:01:01');
  });

  test('state credit clamps negative totals and recents stay unique', () {
    final state = const TapeDeckState(totalSeconds: 100, recents: ['a', 'b', 'c'])
        .credit(-500)
        .markPlayed('b')
        .markPlayed('d');

    expect(state.totalSeconds, 0);
    expect(state.recents, ['d', 'b', 'a']);
  });
}
