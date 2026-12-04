import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapedeck_ios/local_media.dart';
import 'package:tapedeck_ios/main.dart';
import 'package:tapedeck_ios/tapedeck_core.dart';

const sample = Track(
  slug: 'sample-soft-chimes',
  title: 'Soft Chimes',
  category: 'Sample tapes',
  teacher: 'Ambient',
  filePath: '/app/Documents/TapeDeckSamples/soft-chimes.wav',
  durationSeconds: 8,
);

final personal = Track.fromImportedPath(
  '/app/Documents/TapeDeckMedia/Focus/Alice/Semi-Guided Andy 120 min.wav',
  displayPath: 'Focus/Alice/Semi-Guided Andy 120 min.wav',
  category: 'Relaxation',
);

Future<void> tapText(WidgetTester tester, String label) async {
  final target = find.text(label).last;
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> tapIcon(WidgetTester tester, String label) async {
  final target = find.byTooltip(label);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> back(WidgetTester tester) async {
  await tester.pageBack();
  await tester.pumpAndSettle();
}

ImportedAudioSource source(String name) =>
    ImportedAudioSource(displayPath: name, copyTo: (_) async {});

void main() {
  testWidgets('empty library opens mobile settings with version and imports', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 750);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('tapedeck/ios_files');
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'buildVersion');
      return '1.2.0 (build 8)';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(audioController: FakeAudioController()),
      ),
    );
    expect(find.text('0 minutes'), findsOneWidget);
    expect(find.text('Try sample tapes'), findsOneWidget);
    await tapText(tester, 'Settings');
    expect(find.text('Completion quotes'), findsOneWidget);
    expect(find.text('Your media'), findsOneWidget);
    expect(find.text('Add audio files'), findsOneWidget);
    expect(find.text('Add folder'), findsNothing);
    expect(find.text('TapeDeck 1.2.0 (build 8)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings changes app theme and edits the listening total', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          audioController: FakeAudioController(),
          initialState: const TapeDeckState(
            totalSeconds: 74074020,
            recents: [],
          ),
        ),
      ),
    );
    final total = find.text('1234567 minutes');
    expect(tester.getCenter(total).dx, 160);
    await tapText(tester, 'Settings');
    await tester.tap(find.byType(DropdownButton<ThemeMode>));
    await tester.pumpAndSettle();
    await tapText(tester, 'Light');
    expect(
      Theme.of(tester.element(find.text('App theme'))).brightness,
      Brightness.light,
    );
    await tapIcon(tester, 'Edit listening total');
    await tester.enterText(find.widgetWithText(TextFormField, 'Minutes'), '12');
    await tester.enterText(find.widgetWithText(TextFormField, 'Seconds'), '61');
    await tapText(tester, 'Save total');
    expect(find.text('Enter seconds from 0 to 59.'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextFormField, 'Seconds'), '15');
    await tapText(tester, 'Save total');
    await back(tester);
    expect(find.text('12 minutes'), findsOneWidget);
  });

  testWidgets('multi-file imports ask for a theme and report mixed results', (
    tester,
  ) async {
    final importer = FakeImporter(
      files: [source('First.wav'), source('Second.mp3')],
    );
    final media = FakeMedia();
    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          importer: importer,
          media: media,
          audioController: FakeAudioController(),
        ),
      ),
    );
    await tapText(tester, 'Settings');
    await tapText(tester, 'Add audio files');
    expect(find.text('Import 2 audio files'), findsOneWidget);
    await tapText(tester, 'Cancel');
    expect(media.copied, isEmpty);
    await tapText(tester, 'Add audio files');
    await tapText(tester, 'Start import');
    expect(find.text('2 added · 0 skipped · 0 failed'), findsOneWidget);
    expect(media.copied['First.wav']?.category, '');

    importer.files = [
      source('Semi-Guided Andy 120 min.wav'),
      source('Third.wav'),
      source('First.wav'),
      source('Third.wav'),
      source('notes.txt'),
      source('error.wav'),
    ];
    await tapText(tester, 'Add audio files');
    expect(find.text('Import 5 audio files'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Tape theme'),
      'Quiet time',
    );
    await tapText(tester, 'Start import');
    expect(find.text('3 added · 2 skipped · 1 failed'), findsOneWidget);
    expect(
      find.text('Skipped: 1 unsupported, 1 identical in this theme.'),
      findsOneWidget,
    );
    expect(find.text('error.wav: The audio file is empty.'), findsOneWidget);
    expect(media.copied['First.wav']?.category, '');
    expect(
      media.copied['Semi-Guided Andy 120 min.wav']?.category,
      'Quiet time',
    );
    await back(tester);
    expect(find.text('OTHER'), findsOneWidget);
    expect(find.text('QUIET TIME'), findsOneWidget);
    expect(find.text('Semi-Guided Andy 120 min'), findsOneWidget);
  });

  testWidgets('same-name tapes play and delete independently', (tester) async {
    final first = Track.fromImportedPath(
      '/documents/Shared.wav',
      category: 'Focus',
    );
    final importer = FakeImporter(files: [source('Shared.wav')]);
    final media = FakeMedia();
    final player = FakeAudioController();
    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          initialTracks: [first],
          initialState: TapeDeckState(totalSeconds: 0, recents: [first.slug]),
          importer: importer,
          media: media,
          audioController: player,
        ),
      ),
    );
    await tapText(tester, 'Settings');
    await tapText(tester, 'Add audio files');
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Tape theme'),
      'Evening',
    );
    await tapText(tester, 'Start import');
    expect(find.text('1 added · 0 skipped · 0 failed'), findsOneWidget);
    await back(tester);

    final titles = find.text('Shared');
    expect(titles, findsNWidgets(3)); // One recent, plus two library rows.
    await tester.tap(titles.first);
    await tester.pumpAndSettle();
    expect(player.openedPath, first.filePath);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    final second = media.copied.values.single;
    await tester.tap(
      titles.at(1),
    ); // Evening is the first theme in the library.
    await tester.pumpAndSettle();
    expect(player.openedPath, second.filePath);
    expect(second.slug, isNot(first.slug));
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    await tapText(tester, 'Settings');
    final tile = find.ancestor(
      of: find.text('Shared.wav\nEvening'),
      matching: find.byType(ListTile),
    );
    final remove = find.descendant(
      of: tile,
      matching: find.byTooltip('Delete Shared'),
    );
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(media.removed, [second.slug]);
    expect(find.text('Shared.wav\nFocus'), findsOneWidget);
    await back(tester);
    expect(find.text('RECENTLY PLAYED'), findsOneWidget);
    expect(find.text('EVENING'), findsNothing);
    expect(titles, findsNWidgets(2));
  });

  testWidgets(
    'one selected file opens the theme prompt; unsupported files show a message',
    (tester) async {
      final importer = FakeImporter(files: [source('Notes.txt')]);
      final media = FakeMedia();
      await tester.pumpWidget(
        TapeDeckApp(
          home: TapeDeckHomePage.test(
            importer: importer,
            media: media,
            audioController: FakeAudioController(),
          ),
        ),
      );
      await tapText(tester, 'Settings');
      await tapText(tester, 'Add audio files');
      expect(
        find.text('No supported audio files found. Try MP3, M4A, or WAV.'),
        findsOneWidget,
      );
      expect(find.byType(AlertDialog), findsNothing);
      importer.files = [source('Single.wav')];
      await tapText(tester, 'Add audio files');
      expect(find.text('Import 1 audio file'), findsOneWidget);
      await tapText(tester, 'Start import');
      expect(find.text('1 added · 0 skipped · 0 failed'), findsOneWidget);
      expect(media.copied.keys, ['Single.wav']);
    },
  );

  testWidgets(
    'edits and removes personal audio and examples without a dialog',
    (tester) async {
      final media = FakeMedia();
      await tester.pumpWidget(
        TapeDeckApp(
          home: TapeDeckHomePage.test(
            initialTracks: [personal, sample],
            initialState: TapeDeckState(
              totalSeconds: 0,
              recents: [sample.slug, personal.slug],
            ),
            audioController: FakeAudioController(),
            media: media,
          ),
        ),
      );
      expect(find.text('RECENTLY PLAYED'), findsOneWidget);
      await tapText(tester, 'Settings');
      await tapIcon(tester, 'Edit ${personal.title}');
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Title'),
        'Evening session',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Tape theme'),
        'Evening',
      );
      await tapText(tester, 'Save tape');
      expect(find.text('Evening session'), findsOneWidget);
      await tapIcon(tester, 'Remove Soft Chimes');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Example removed.'), findsOneWidget);
      await tapIcon(tester, 'Delete Evening session');
      expect(find.text('Audio deleted.'), findsOneWidget);
      expect(media.removed, [sample.slug, personal.slug]);
      await back(tester);
      expect(find.text('Soft Chimes'), findsNothing);
      expect(find.text('Evening session'), findsNothing);
      expect(find.text('RECENTLY PLAYED'), findsNothing);
    },
  );

  testWidgets('sample tapes are opt-in and can be added back after removal', (
    tester,
  ) async {
    final media = FakeMedia();
    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          audioController: FakeAudioController(),
          media: media,
          sampleLoader: () async => [sample],
        ),
      ),
    );
    expect(find.text('Soft Chimes'), findsNothing);
    await tapText(tester, 'Try sample tapes');
    await tapText(tester, 'Try sample tapes');
    expect(find.text('Soft Chimes'), findsOneWidget);
    await tapText(tester, 'Settings');
    await tapIcon(tester, 'Remove Soft Chimes');
    await back(tester);
    await tapText(tester, 'Try sample tapes');
    expect(find.text('Soft Chimes'), findsOneWidget);
  });

  testWidgets(
    'quote JSON imports into a draft, exports, saves, and appears after playback',
    (tester) async {
      final player = FakeAudioController();
      var incoming = 'invalid JSON';
      String? exported;
      await tester.pumpWidget(
        TapeDeckApp(
          home: TapeDeckHomePage.test(
            initialTracks: [personal],
            audioController: player,
            initialQuotes: const [Quote(text: 'Original.', author: 'TapeDeck')],
            quoteFiles: (
              pick: () async => incoming,
              save: (json) async {
                exported = json;
              },
            ),
          ),
        ),
      );
      await tapText(tester, 'Settings');
      await tapText(tester, 'Import JSON');
      expect(find.text('Choose a valid JSON file.'), findsOneWidget);
      expect(find.text('Original.'), findsOneWidget);
      incoming = '[{"text":"Custom calm.","author":"Alex"}]';
      await tapText(tester, 'Import JSON');
      expect(find.text('1 quote · Unsaved changes'), findsOneWidget);
      await tapText(tester, 'Export JSON');
      expect(jsonDecode(exported!), jsonDecode(incoming));
      await tapText(tester, 'Save quotes');
      await back(tester);
      await tapText(tester, personal.title);
      player.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(find.text('Custom calm.'), findsOneWidget);
      expect(find.text('Alex'), findsOneWidget);
      expect(find.text('SESSION COMPLETE'), findsOneWidget);
      await tapText(tester, 'Done');
      expect(find.text('SESSION COMPLETE'), findsNothing);
    },
  );

  testWidgets('completion quote covers the screen and scrolls to Done', (
    tester,
  ) async {
    const portrait = Size(375, 750);
    tester.view.physicalSize = portrait;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);

    final player = FakeAudioController();
    const quote = Quote(
      text:
          'Take a moment to notice the sounds around you. Let each sound '
          'come and go without needing to follow it. When your mind wanders, '
          'gently return to the next sound you hear. You can take this same '
          'attention with you into whatever comes next.',
      author: 'TapeDeck',
    );
    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          initialTracks: [sample],
          initialQuotes: const [quote],
          audioController: player,
        ),
      ),
    );
    await tapText(tester, sample.title);
    player.complete();
    await tester.pumpAndSettle();

    final page = find.byType(Scaffold);
    final scroll = find.byType(SingleChildScrollView);
    expect(tester.getRect(page), Offset.zero & portrait);
    expect(tester.getRect(scroll).top, greaterThanOrEqualTo(47));
    expect(tester.getRect(scroll).bottom, lessThanOrEqualTo(750 - 34));
    expect(find.text(quote.text), findsOneWidget);
    expect(find.byTooltip('Close player'), findsNothing);
    expect(find.text(sample.title), findsNothing);

    const landscape = Size(750, 375);
    tester.view.physicalSize = landscape;
    tester.view.padding = const FakeViewPadding(
      left: 47,
      right: 47,
      bottom: 21,
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(page), Offset.zero & landscape);
    expect(tester.getRect(scroll).left, greaterThanOrEqualTo(47));
    expect(tester.getRect(scroll).right, lessThanOrEqualTo(750 - 47));
    expect(find.text('Done').hitTestable(), findsNothing);
    await tapText(tester, 'Done');
    expect(find.text('SESSION COMPLETE'), findsNothing);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('15 minutes'), findsOneWidget);
  });

  testWidgets('player covers the screen and keeps controls within safe areas', (
    tester,
  ) async {
    const portrait = Size(375, 750);
    tester.view.physicalSize = portrait;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);

    final player = FakeAudioController();
    await tester.pumpWidget(
      TapeDeckApp(
        home: TapeDeckHomePage.test(
          initialTracks: [sample],
          audioController: player,
        ),
      ),
    );
    await tapText(tester, sample.title);

    final page = find.byType(Scaffold);
    final close = find.byTooltip('Close player');
    expect(tester.getRect(page), Offset.zero & portrait);
    expect(tester.getRect(close).top, greaterThanOrEqualTo(47));
    expect(find.text('Settings'), findsNothing);
    expect(find.text('Open player'), findsNothing);

    await tapIcon(tester, 'Close player');
    expect(find.text('Settings'), findsOneWidget);
    expect(player.playing, isTrue);
    await tapText(tester, 'Open player');

    const landscape = Size(750, 375);
    tester.view.physicalSize = landscape;
    tester.view.padding = const FakeViewPadding(
      left: 47,
      right: 47,
      bottom: 21,
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(page), Offset.zero & landscape);
    expect(
      tester.getRect(close).right,
      lessThanOrEqualTo(landscape.width - 47),
    );
    expect(find.text('Open player'), findsNothing);
    await tapIcon(tester, 'Close player');
    expect(find.text('Open player'), findsOneWidget);
  });

  testWidgets(
    'playback controls, seek, and now-playing bar work from the library',
    (tester) async {
      final player = FakeAudioController();
      await tester.pumpWidget(
        TapeDeckApp(
          home: TapeDeckHomePage.test(
            initialTracks: [personal],
            audioController: player,
          ),
        ),
      );
      expect(find.text('2:00:00'), findsOneWidget);
      await tapText(tester, personal.title);
      expect(player.openedPath, personal.filePath);
      expect(find.text('RELAXATION · ALICE'), findsOneWidget);
      final slider = find.byType(Slider);
      final gesture = await tester.startGesture(tester.getCenter(slider));
      await gesture.moveBy(const Offset(100, 0));
      await tester.pump();
      expect(player.seekCalls, 0);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(player.seekCalls, 1);
      await tester.tap(find.byIcon(Icons.pause_rounded));
      await tester.pumpAndSettle();
      expect(player.pauseCalls, 1);
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(find.text('Open player'), findsOneWidget);
      await tapText(tester, 'Open player');
      expect(find.text('RELAXATION · ALICE'), findsOneWidget);
    },
  );

  test('bundled listening state starts at zero', () async {
    final raw = await rootBundle.loadString('assets/data/initial_state.json');
    final state = TapeDeckState.fromJson(
      jsonDecode(raw) as Map<String, dynamic>,
    );
    expect(state.totalSeconds, 0);
    expect(state.recents, isEmpty);
  });
}

class FakeMedia extends TapeMedia {
  final copied = <String, Track>{};
  final removed = <String>[];

  @override
  Future<Track?> copy(
    ImportedAudioSource source,
    String category, {
    Iterable<Track> existing = const [],
  }) async {
    final path = source.displayPath;
    if (path.endsWith('error.wav')) {
      throw const FormatException('The audio file is empty.');
    }
    final sameName = existing.where((track) => track.importDisplayPath == path);
    if (sameName.any((track) => track.category == category)) return null;
    final storage = sameName.isEmpty ? path : '${sameName.length + 1}-$path';
    return copied[storage] = Track.fromImportedPath(
      '/documents/$storage',
      displayPath: path,
      storagePath: storage,
      category: category,
    );
  }

  @override
  Future<void> remove(Track track) async => removed.add(track.slug);
}

class FakeImporter implements TapeDeckImporter {
  FakeImporter({this.files});
  List<ImportedAudioSource>? files;

  @override
  Future<List<ImportedAudioSource>?> importFiles() async => files;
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
