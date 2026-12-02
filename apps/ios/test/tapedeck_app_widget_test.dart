import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:tapedeck_ios/tapedeck_core.dart';
import 'package:tapedeck_ios/main.dart';

void main() {
  testWidgets('empty library offers file import and sample tapes', (
    tester,
  ) async {
    await tester.pumpWidget(
      TapeDeckApp(home: TapeDeckHomePage.test(initialTracks: const [])),
    );
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('The Time of Mindfulness'), findsNothing);
    expect(find.text('0 minutes'), findsOneWidget);
    expect(find.text('Import files'), findsOneWidget);
    expect(find.text('Try sample tapes'), findsOneWidget);
    expect(find.text('Import from folder'), findsNothing);
    expect(
      find.textContaining('select audio files, review time, then tap Save'),
      findsOneWidget,
    );
  });

  testWidgets('sample tapes are opt-in and importing twice is harmless', (
    tester,
  ) async {
    final importer = FakeImporter(files: []);
    const sample = Track(
      slug: 'sample-soft-chimes',
      title: 'Soft Chimes',
      category: 'Sample tapes',
      teacher: 'Ambient',
      filePath: '/tmp/soft-chimes.wav',
      durationSeconds: 8,
    );
    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          importer: importer,
          sampleLoader: () async => [sample],
        ),
      ),
    );
    expect(find.text('Soft Chimes'), findsNothing);
    for (var attempt = 0; attempt < 2; attempt++) {
      await tester.tap(find.text('Try sample tapes'));
      await tester.pumpAndSettle();
      expect(find.text('Soft Chimes'), findsOneWidget);
      expect(find.text('0 minutes'), findsOneWidget);
    }
    expect(importer.fileImportCalls, 0);
  });

  testWidgets('a long listening total stays centered on a narrow screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          initialTracks: const [],
          initialState: const TapeDeckState(
            totalSeconds: 74_074_020,
            recents: [],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    final total = find.text('1234567 minutes');
    final editTime = find.byTooltip('Edit mindfulness time');
    final editQuotes = find.byTooltip('Edit end session quotes');
    expect(tester.widget<Text>(total).textAlign, TextAlign.center);
    expect(tester.getCenter(total).dx, 160);
    expect(
      tester.getTopRight(editTime).dx,
      lessThanOrEqualTo(tester.getTopLeft(total).dx),
    );
    expect(
      tester.getTopLeft(editQuotes).dx,
      greaterThanOrEqualTo(tester.getTopRight(total).dx),
    );
  });

  testWidgets('mindfulness total can be edited from the library', (
    tester,
  ) async {
    await tester.pumpWidget(
      TapeDeckApp(home: TapeDeckHomePage.test(initialTracks: const [])),
    );
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.byTooltip('Edit mindfulness time'));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Edit mindfulness time'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '12');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    tester.testTextInput.hide();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('12 minutes'), findsOneWidget);
  });

  test('bundled initial mindfulness time starts from zero', () async {
    final raw = await rootBundle.loadString('assets/data/initial_state.json');
    final state = TapeDeckState.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );

    expect(state.totalSeconds, 0);
    expect(state.recents, isEmpty);
  });

  testWidgets(
    'file import opens review, lets user edit minutes, then saves track',
    (tester) async {
      final importer = FakeImporter(
        files: [
          ImportedAudioSource(
            sourcePath: '/tmp/Guided Sample 15 min.mp3',
            displayPath: 'Guided Sample 15 min.mp3',
          ),
        ],
      );

      await tester.pumpWidget(
        TapeDeckApp(
          home: TapeDeckHomePage.test(
            initialTracks: const [],
            importer: importer,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.text('Import files'));
      await tester.pump(const Duration(seconds: 1));

      expect(importer.fileImportCalls, 1);
      expect(find.text('Review imported files'), findsOneWidget);
      expect(find.text('Save'), findsOneWidget);
      expect(find.text('Sample 15 min'), findsOneWidget);
      expect(find.byType(TextFormField), findsOneWidget);
      expect(find.text('IMPORTED'), findsNothing);

      await tester.enterText(find.byType(TextFormField), '20');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      tester.testTextInput.hide();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('Review imported files'), findsNothing);
      expect(find.text('Sample 15 min'), findsOneWidget);
      expect(find.text('20:00'), findsOneWidget);
      expect(find.text('Imported 1 audio file(s).'), findsOneWidget);
    },
  );

  testWidgets('duplicate imports are skipped instead of duplicated', (
    tester,
  ) async {
    final existing = Track.fromImportedPath(
      '/tmp/existing/Guided Sample 15 min.mp3',
      displayPath: 'media/Guided/Sample/Guided Sample 15 min.mp3',
    );
    final importer = FakeImporter(
      files: [
        ImportedAudioSource(
          sourcePath: '/tmp/new-copy/Guided Sample 15 min.mp3',
          displayPath: 'media/Guided/Sample/Guided Sample 15 min.mp3',
        ),
      ],
    );

    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          initialTracks: [existing],
          importer: importer,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.text('Import files'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('Sample 15 min'), findsOneWidget);
    expect(find.text('Skipped 1 duplicate audio file(s).'), findsOneWidget);
  });

  testWidgets('opening player hides import notice bar', (tester) async {
    final importer = FakeImporter(
      files: [
        ImportedAudioSource(
          sourcePath: '/tmp/Guided Sample 15 min.mp3',
          displayPath: 'Guided Sample 15 min.mp3',
        ),
      ],
    );
    final player = FakeAudioController();

    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          initialTracks: const [],
          importer: importer,
          audioController: player,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.text('Import files'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Imported 1 audio file(s).'), findsOneWidget);

    await tester.tap(find.text('Sample 15 min').first);
    await tester.pump();

    expect(find.text('Imported 1 audio file(s).'), findsNothing);
    expect(find.text('IMPORTED'), findsWidgets);
  });

  testWidgets(
    'file import accepts iOS temp paths when display filename has audio extension',
    (tester) async {
      final importer = FakeImporter(
        files: [
          ImportedAudioSource(
            sourcePath: '/private/var/mobile/Containers/Data/tmp/ABC123',
            displayPath: 'Semi-Guided Sample 15 min.mp3',
          ),
        ],
      );

      await tester.pumpWidget(
        TapeDeckApp(
          home: TapeDeckHomePage.test(
            initialTracks: const [],
            importer: importer,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.text('Import files'));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('Sample 15 min'), findsOneWidget);
      expect(
        find.textContaining('No supported audio files found'),
        findsNothing,
      );

      await tester.testTextInput.receiveAction(TextInputAction.done);
      tester.testTextInput.hide();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump(const Duration(seconds: 1));

      expect(find.text('IMPORTED'), findsOneWidget);
    },
  );

  testWidgets('library records show duration without editable time buttons', (
    tester,
  ) async {
    final track = Track.fromImportedPath(
      '/tmp/Guided Sample 15 min.mp3',
      displayPath: 'media/Guided/Sample/Guided Sample 15 min.mp3',
    );

    await tester.pumpWidget(
      TapeDeckApp(home: TapeDeckHomePage.test(initialTracks: [track])),
    );
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('15:00'), findsOneWidget);
    expect(find.byTooltip('Edit time'), findsNothing);
  });

  testWidgets('end session quotes can be added and used', (tester) async {
    final player = FakeAudioController();
    final track = Track.fromImportedPath(
      '/tmp/Guided Sample 5 min.mp3',
      displayPath: 'media/Guided/Sample/Guided Sample 5 min.mp3',
    );

    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          initialTracks: [track],
          initialQuotes: const [],
          audioController: player,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.byTooltip('Edit end session quotes'));
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('End session quotes'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Quote text'),
      'Custom calm.',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Author'),
      'Alex',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Save quotes'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Sample 5 min').first);
    await tester.pump(const Duration(seconds: 1));
    player.complete();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();

    expect(find.text('Custom calm.'), findsOneWidget);
    expect(find.text('Alex'), findsOneWidget);
  });

  testWidgets(
    'opening a track shows player sheet and play button toggles between pause and play',
    (tester) async {
      final player = FakeAudioController();
      final track = Track.fromImportedPath(
        '/tmp/Guided Sample 15 min.mp3',
        displayPath: 'media/Guided/Sample/Guided Sample 15 min.mp3',
      );

      await tester.pumpWidget(
        TapeDeckApp(
          home: TapeDeckHomePage.test(
            initialTracks: [track],
            audioController: player,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.text('Sample 15 min').first);
      await tester.pump();
      expect(find.text('GUIDED · SAMPLE'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      expect(player.openedPath, track.filePath);

      await tester.ensureVisible(find.byIcon(Icons.pause_rounded));
      await tester.tap(find.byIcon(Icons.pause_rounded));
      await tester.pump(const Duration(seconds: 1));

      expect(player.pauseCalls, 1);
      expect(find.byIcon(Icons.play_arrow_rounded), findsWidgets);
    },
  );

  testWidgets('closing player while playing shows bar that reopens player', (
    tester,
  ) async {
    final player = FakeAudioController();
    final track = Track.fromImportedPath(
      '/tmp/Guided Sample 5 min.mp3',
      displayPath: 'media/Guided/Sample/Guided Sample 5 min.mp3',
    );

    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          initialTracks: [track],
          audioController: player,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.text('Sample 5 min').first);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('GUIDED · SAMPLE'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(player.playing, isTrue);
    expect(find.text('Open player'), findsOneWidget);
    expect(find.text('GUIDED · SAMPLE'), findsNothing);

    await tester.tap(find.text('Open player'));
    await tester.pumpAndSettle();

    expect(find.text('GUIDED · SAMPLE'), findsOneWidget);
  });

  testWidgets('scrubbing previews position and seeks only after release', (
    tester,
  ) async {
    final player = FakeAudioController();
    final track = Track.fromImportedPath(
      '/tmp/Guided Sample 5 min.mp3',
      displayPath: 'media/Guided/Sample/Guided Sample 5 min.mp3',
    );

    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          initialTracks: [track],
          audioController: player,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));

    await tester.tap(find.text('Sample 5 min').first);
    await tester.pump(const Duration(seconds: 1));

    final slider = find.byType(Slider);
    expect(slider, findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(slider));
    await gesture.moveBy(const Offset(140, 0));
    await tester.pump();

    expect(player.seekCalls, 0);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(player.seekCalls, 1);
  });

  testWidgets(
    'completed playback closes player before showing completion quote',
    (tester) async {
      final player = FakeAudioController();
      final track = Track.fromImportedPath(
        '/tmp/Guided Sample 5 min.mp3',
        displayPath: 'media/Guided/Sample/Guided Sample 5 min.mp3',
      );

      await tester.pumpWidget(
        TapeDeckApp(
          home: TapeDeckHomePage.test(
            initialTracks: [track],
            initialQuotes: const [
              Quote(text: 'Done breathing.', author: 'TapeDeck'),
            ],
            audioController: player,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.text('Sample 5 min').first);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);

      player.complete();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.pause_rounded), findsNothing);
      expect(find.text('Done breathing.'), findsOneWidget);
      expect(find.text('SESSION COMPLETE'), findsOneWidget);
      expect(find.text('THE TIME OF MINDFULNESS'), findsNothing);
      final total = find.descendant(
        of: find.byType(Dialog),
        matching: find.text('15 minutes'),
      );
      expect(total, findsOneWidget);
      expect(
        tester.getCenter(total).dx,
        tester.getCenter(find.byType(Dialog)).dx,
      );
      expect(find.widgetWithText(TextButton, 'Edit'), findsNothing);

      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await tester.pumpAndSettle();

      expect(find.text('SESSION COMPLETE'), findsNothing);
      expect(find.text('Sample 5 min'), findsWidgets);
    },
  );
}

class FakeImporter implements TapeDeckImporter {
  FakeImporter({this.files = const []});

  final List<ImportedAudioSource> files;
  int fileImportCalls = 0;

  @override
  Future<List<ImportedAudioSource>> importFiles() async {
    fileImportCalls += 1;
    await Future<void>.delayed(Duration.zero);
    return files;
  }
}

class FakeAudioController implements TapeDeckAudioController {
  final _position = StreamController<Duration>.broadcast();
  final _duration = StreamController<Duration?>.broadcast();
  final _state = StreamController<TapeDeckPlayerState>.broadcast();

  String? openedPath;
  int pauseCalls = 0;
  int seekCalls = 0;
  TapeDeckPlayerState current = const TapeDeckPlayerState(
    playing: false,
    completed: false,
  );

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Duration?> get durationStream => _duration.stream;

  @override
  Stream<TapeDeckPlayerState> get playerStateStream => _state.stream;

  @override
  TapeDeckPlayerState get playerState => current;

  @override
  bool get playing => current.playing;

  @override
  Future<void> open(String filePath) async {
    openedPath = filePath;
    current = const TapeDeckPlayerState(playing: true, completed: false);
    _duration.add(const Duration(minutes: 15));
    _position.add(Duration.zero);
    _state.add(current);
  }

  @override
  Future<void> pause() async {
    pauseCalls += 1;
    current = const TapeDeckPlayerState(playing: false, completed: false);
    _state.add(current);
  }

  @override
  Future<void> play() async {
    current = const TapeDeckPlayerState(playing: true, completed: false);
    _state.add(current);
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls += 1;
    _position.add(position);
  }

  void complete() {
    current = const TapeDeckPlayerState(playing: false, completed: true);
    _state.add(current);
  }

  @override
  Future<void> stop() async {
    current = const TapeDeckPlayerState(playing: false, completed: false);
    _state.add(current);
  }

  @override
  Future<void> dispose() async {
    await _position.close();
    await _duration.close();
    await _state.close();
  }
}
