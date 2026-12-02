import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tapedeck_web/api.dart';
import 'package:tapedeck_web/app.dart';
import 'package:tapedeck_web/audio.dart';
import 'package:tapedeck_web/models.dart';
import 'package:tapedeck_web/quote_json.dart';

final _noQuoteFiles = (pick: () async => null, save: (String _) {});

class FakeAudio extends TapeAudio {
  final events = StreamController<void>.broadcast();
  Uri? url;
  @override
  double position = 0;
  @override
  double? duration = 6;
  @override
  bool paused = true;
  @override
  bool get failed => false;
  @override
  Stream<void> get ended => events.stream;
  @override
  Future<void> start(Uri uri) async {
    url = uri;
    await play();
  }

  @override
  Future<void> play() async {
    paused = false;
    notifyListeners();
  }

  @override
  void pause() {
    paused = true;
    notifyListeners();
  }

  @override
  void seek(double seconds) {
    position = seconds;
    notifyListeners();
  }

  @override
  void stop() {
    paused = true;
    position = 0;
  }

  @override
  void dispose() {
    unawaited(events.close());
    super.dispose();
  }
}

void main() {
  test(
    'filename titles keep every prefix and historical recents slugs still work',
    () {
      final tape = Tape.personal(
        'media/Guided/Sample/Guided Sample 15 min.mp3',
      );
      expect(tape.slug, 'guided-sample-guided-sample-15-min');
      expect(tape.title, 'Guided Sample 15 min');
      expect(
        Tape.personal('media/Focus/Focus Session.wav').title,
        'Focus Session',
      );
      final semiGuided = Tape.personal(
        'media/Guided/Semi-Guided Andy 120 min.mp3',
      );
      expect(semiGuided.title, 'Semi-Guided Andy 120 min');
      expect(semiGuided.seconds, 7200);
      expect(tape.subtitle, 'Guided · Sample');
      expect(tape.seconds, 900);
      expect(
        tape.url.toString(),
        'media/Guided/Sample/Guided%20Sample%2015%20min.mp3',
      );
    },
  );

  testWidgets('bundled tapes play and appear in recents after login', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final audio = FakeAudio();
    var signedIn = false;
    var seconds = 0;
    var samplesLoaded = 0;
    var recentsWrites = 0;
    http.Response json(Object value) => http.Response(
      jsonEncode(value),
      200,
      headers: {'content-type': 'application/json'},
    );
    final client = MockClient((req) async {
      if (req.url.path == '/api/login') {
        expect(jsonDecode(req.body), {'user': 'tester', 'password': 'fixture'});
        signedIn = true;
        return http.Response('', 204);
      }
      if (!signedIn) return http.Response('', 401);
      switch ((req.method, req.url.path)) {
        case ('GET', '/api/state'):
          return json({'totalSeconds': seconds, 'recents': []});
        case ('POST', '/api/state'):
          recentsWrites++;
          expect(jsonDecode(req.body)['recents'], ['samples/pulse-loop.wav']);
          return http.Response('', 204);
        case ('GET', '/api/media'):
          return json(['media/Examples/Personal file.wav']);
        case ('GET', '/api/quotes'):
          return json([
            {'text': 'Sample quote.', 'author': 'TapeDeck'},
          ]);
        case ('GET', '/api/samples'):
          samplesLoaded++;
          return json([
            {
              'id': 'pulse-loop',
              'title': 'Pulse Loop',
              'category': 'Rhythm',
              'durationSeconds': 6,
            },
          ]);
        case ('POST', '/api/credit'):
          seconds += (jsonDecode(req.body) as Map)['seconds'] as int;
          return json({
            'totalSeconds': seconds,
            'recents': ['samples/pulse-loop.wav'],
          });
        case ('POST', '/api/logout'):
          signedIn = false;
          return http.Response('', 204);
        default:
          return http.Response('', 404);
      }
    });
    addTearDown(client.close);
    await tester.pumpWidget(
      TapeDeckApp(
        api: TapeDeckApi(client, Uri.parse('http://localhost/')),
        audio: audio,
        pickAudio: () async => null,
        quoteFiles: _noQuoteFiles,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsNothing);
    await tester.enterText(find.widgetWithText(TextField, 'User'), 'tester');
    await tester.enterText(
      find.widgetWithText(TextField, 'Password'),
      'fixture',
    );
    await tester.tap(find.text('Log in'));
    await tester.pumpAndSettle();
    expect(find.text('0 minutes'), findsOneWidget);
    expect(tester.getCenter(find.text('0 minutes')).dx, 160);
    expect(find.text('Personal file'), findsOneWidget);
    expect(find.text('Try sample tapes'), findsNothing);
    expect(find.text('RHYTHM'), findsOneWidget);
    expect(samplesLoaded, 1);
    await tester.tap(find.text('Pulse Loop'));
    await tester.pumpAndSettle();
    expect(audio.url?.path, '/samples/pulse-loop.wav');
    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(audio.paused, isTrue);
    await tester.tap(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    audio.events.add(null);
    await tester.pumpAndSettle();
    expect(find.text('SESSION COMPLETE'), findsOneWidget);
    expect(find.text('less than 1 minute'), findsOneWidget);
    expect(find.text('Sample quote.'), findsOneWidget);
    expect(seconds, 6);
    expect(recentsWrites, 1);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('RECENTLY PLAYED'), findsOneWidget);
    expect(find.text('Pulse Loop'), findsNWidgets(2));
    await tester.tap(find.text('Log out'));
    await tester.pumpAndSettle();
    expect(find.text('Log in'), findsOneWidget);
  });

  testWidgets('settings edits quotes and manages files without a reload', (
    tester,
  ) async {
    final audio = FakeAudio();
    final media = ['media/Category/Old #1.wav', 'media/Category/Old #1.mp3'];
    List<Object?> quotes = [
      {'text': 'Original quote', 'author': 'TapeDeck'},
    ];
    var deletes = 0;
    var uploads = 0;
    final firstDelete = Completer<int>();
    String? exported;
    var import = 'not JSON';
    http.Response json(Object value) => http.Response(jsonEncode(value), 200);
    final client = MockClient((req) async {
      switch ((req.method, req.url.pathSegments)) {
        case ('GET', ['api', 'state']):
          return json({'totalSeconds': 0, 'recents': []});
        case ('POST', ['api', 'state']):
          return http.Response('', 204);
        case ('GET', ['api', 'media']):
          return json(media);
        case ('GET', ['api', 'samples']):
          return json([]);
        case ('GET', ['api', 'preferences']):
          return json({'theme': 'dark', 'tapes': {}});
        case ('GET', ['api', 'quotes']):
          return json(quotes);
        case ('POST', ['api', 'quotes']):
          quotes = jsonDecode(req.body)['quotes'] as List<Object?>;
          return http.Response('', 204);
        case ('PUT', ['api', 'media', 'New # tape.wav']):
          expect(req.url.queryParameters['category'], 'Ambient');
          uploads++;
          media.add('media/New # tape.wav');
          return http.Response('', 201);
        case ('DELETE', ['api', 'media', 'Category', 'Old #1.wav']):
          deletes++;
          final status = deletes == 1 ? await firstDelete.future : 204;
          if (status == 204) media.remove('media/Category/Old #1.wav');
          return http.Response('', status);
        case ('POST', ['api', 'credit']):
          return json({'totalSeconds': 6, 'recents': []});
        default:
          return http.Response('', 404);
      }
    });
    addTearDown(client.close);
    await tester.pumpWidget(
      TapeDeckApp(
        api: TapeDeckApi(client, Uri.parse('http://localhost/')),
        audio: audio,
        quoteFiles: (pick: () async => import, save: (text) => exported = text),
        pickAudio: () async => (
          files: [
            PickedAudio(
              'New # tape.wav',
              13,
              (url) async =>
                  (await client.put(url, body: 'audio fixture')).statusCode,
            ),
          ],
          skipped: 0,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Old #1'),
      findsNWidgets(2),
    ); // Extensions may share a legacy slug.
    expect(find.text('Add audio files'), findsNothing);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(
      ModalRoute.of(
        tester.element(find.text('Completion quotes')),
      )?.settings.name,
      '/settings',
    );
    final addAudio = find.text('Add audio files');
    expect(find.text('Add folder'), findsNothing); // Unsupported browser.
    await tester.ensureVisible(addAudio);
    await tester.tap(addAudio);
    await tester.pumpAndSettle();
    expect(find.text('Import 1 audio file'), findsOneWidget);
    expect(uploads, 0);
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Tape theme'),
      ' Ambient ',
    );
    await tester.tap(find.text('Start import'));
    await tester.pumpAndSettle();
    expect(uploads, 1);
    expect(find.text('1 added · 0 skipped · 0 failed'), findsOneWidget);
    expect(find.text('Category/Old #1.wav'), findsOneWidget);
    expect(find.text('Category/Old #1.mp3'), findsOneWidget);
    await tester.ensureVisible(find.text('Import JSON'));
    await tester.tap(find.text('Import JSON'));
    await tester.pumpAndSettle();
    expect(find.text('Choose a valid JSON file.'), findsOneWidget);
    expect(find.text('Original quote'), findsOneWidget);
    import = jsonEncode([
      for (var index = 1; index <= 8; index++) {'text': 'Imported $index'},
    ]);
    await tester.tap(find.text('Import JSON'));
    await tester.pumpAndSettle();
    expect(find.text('8 quotes · Unsaved changes'), findsOneWidget);
    expect(find.text('Imported 8'), findsNothing);
    await tester.ensureVisible(find.byTooltip('Next quotes page'));
    await tester.tap(find.byTooltip('Next quotes page'));
    await tester.pumpAndSettle();
    expect(find.text('Imported 8'), findsOneWidget);
    await tester.ensureVisible(find.text('Export JSON'));
    await tester.tap(find.text('Export JSON'));
    expect(decodeQuoteJson(exported!), hasLength(8));
    expect(quotes.single, {'text': 'Original quote', 'author': 'TapeDeck'});
    await tester.tap(find.text('Add quote'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a quote.'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    import = '[{"text":"A new ending","author":"TapeDeck"}]';
    await tester.tap(find.text('Import JSON'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit quote 1'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Quote text'),
      'Edited ending',
    );
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save quotes'));
    await tester.pumpAndSettle();
    expect(quotes, [
      {'text': 'Edited ending', 'author': 'TapeDeck'},
    ]);
    expect(find.text('New # tape.wav'), findsOneWidget);
    final delete = find.byTooltip('Delete Category/Old #1.wav');
    await tester.ensureVisible(delete);
    await tester.tap(delete);
    await tester.pump();
    expect(deletes, 1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Category/Old #1.wav'), findsOneWidget);
    firstDelete.complete(500);
    await tester.pumpAndSettle();
    expect(find.text('Could not delete the file. Try again.'), findsOneWidget);
    expect(find.text('Category/Old #1.wav'), findsOneWidget);
    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(deletes, 2);
    expect(find.text('Audio deleted.'), findsOneWidget);
    expect(find.text('Category/Old #1.wav'), findsNothing);
    expect(find.text('Category/Old #1.mp3'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('New # tape'));
    await tester.pumpAndSettle();
    expect(audio.url?.pathSegments, ['media', 'New # tape.wav']);
    audio.events.add(null);
    await tester.pumpAndSettle();
    expect(find.text('Edited ending'), findsOneWidget);
  });

  testWidgets('uploads audio batches with progress and keeps folder paths', (
    tester,
  ) async {
    final media = <String>[];
    final categories = <String, Map<String, String>>{};
    final attempted = <({String path, String category})>[];
    final first = Completer<void>();
    final second = Completer<void>();
    http.Response json(Object value) => http.Response(
      jsonEncode(value),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    final client = MockClient((req) async {
      switch ((req.method, req.url.pathSegments)) {
        case ('GET', ['api', 'state']):
          return json({'totalSeconds': 0, 'recents': []});
        case ('GET', ['api', 'preferences']):
          return json({'theme': 'dark', 'tapes': categories});
        case ('GET', ['api', 'media']):
          return json(media);
        case ('GET', ['api', 'samples' || 'quotes']):
          return json([]);
        case ('PUT', ['api', 'media', ...final parts]):
          final path = parts.join('/');
          final category = req.url.queryParameters['category']!;
          attempted.add((path: path, category: category));
          if (path == 'First.wav') await first.future;
          if (path == 'Second.wav') await second.future;
          if (media.contains('media/$path')) return http.Response('', 409);
          media.add('media/$path');
          categories['media/$path'] = {'category': category};
          return http.Response('', 201);
        default:
          return http.Response('', 404);
      }
    });
    addTearDown(client.close);
    PickedAudio file(
      String name, {
      List<String> folders = const [],
      int size = 4,
    }) => PickedAudio(
      name,
      size,
      (url) async => (await client.put(url)).statusCode,
      folders: folders,
    );
    var cancel = true;
    await tester.pumpWidget(
      TapeDeckApp(
        api: TapeDeckApi(client, Uri.parse('http://localhost/')),
        audio: FakeAudio(),
        quoteFiles: _noQuoteFiles,
        pickAudio: () async => cancel
            ? null
            : (files: [file('First.wav'), file('Second.wav')], skipped: 0),
        pickFolder: () async => (
          files: [
            file('Session #1.wav', folders: ['Focus', 'Alice']),
            file('Session #1.wav', folders: ['Focus', 'Alice']),
            file(
              'Too big.wav',
              folders: ['Focus', 'Alice'],
              size: 512 * 1024 * 1024 + 1,
            ),
            file('Session #1.wav', folders: ['Focus', 'Bób']),
          ],
          skipped: 1,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    final addFiles = find.text('Add audio files');
    final addFolder = find.text('Add folder');
    await tester.ensureVisible(addFiles);
    await tester.tap(addFiles);
    await tester.pumpAndSettle();
    expect(attempted, isEmpty);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    cancel = false;
    await tester.tap(addFiles);
    await tester.pumpAndSettle();
    expect(find.text('Import 2 audio files'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(attempted, isEmpty);

    await tester.tap(addFiles);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start import'));
    await tester.pump();
    expect(find.text('Uploading 1 of 2…'), findsOneWidget);
    expect(attempted, [(path: 'First.wav', category: '')]);
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Add folder'),
          )
          .onPressed,
      isNull,
    );
    first.complete();
    await tester.pump();
    expect(find.text('Uploading 2 of 2…'), findsOneWidget);
    expect(attempted, [
      (path: 'First.wav', category: ''),
      (path: 'Second.wav', category: ''),
    ]);
    second.complete();
    await tester.pumpAndSettle();
    expect(find.text('2 added · 0 skipped · 0 failed'), findsOneWidget);

    await tester.ensureVisible(addFolder);
    await tester.tap(addFolder);
    await tester.pumpAndSettle();
    final themeField = find.widgetWithText(TextFormField, 'Tape theme');
    await tester.enterText(themeField, 'x' * 121);
    await tester.tap(find.text('Start import'));
    await tester.pumpAndSettle();
    expect(
      find.text('Enter a theme of 120 characters or fewer.'),
      findsOneWidget,
    );
    expect(attempted, hasLength(2));
    await tester.enterText(themeField, 'Rést & Recovery');
    await tester.tap(find.text('Start import'));
    await tester.pumpAndSettle();
    expect(find.text('2 added · 2 skipped · 1 failed'), findsOneWidget);
    expect(
      find.text('Skipped: 1 unsupported, 1 already in use.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Too big.wav: The audio file is too large.'),
      findsOneWidget,
    );
    expect(attempted.skip(2), [
      (path: 'Focus/Alice/Session #1.wav', category: 'Rést & Recovery'),
      (path: 'Focus/Alice/Session #1.wav', category: 'Rést & Recovery'),
      (path: 'Focus/Bób/Session #1.wav', category: 'Rést & Recovery'),
    ]);
    expect(find.text('Focus/Alice/Session #1.wav'), findsOneWidget);
    expect(find.text('Focus/Bób/Session #1.wav'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('FOCUS'), findsNothing);
    expect(find.text('OTHER'), findsOneWidget);
    expect(find.text('RÉST & RECOVERY'), findsOneWidget);
    expect(find.text('Session #1'), findsNWidgets(2));
  });

  testWidgets('edits settings and removes bundled audio without confirmation', (
    tester,
  ) async {
    var theme = 'dark';
    var removed = false;
    const tapePath = 'samples/pulse-loop.wav';
    final tapes = <String, Object>{};
    var seconds = 763;
    var totalWrites = 0;
    http.Response json(Object value) => http.Response(jsonEncode(value), 200);
    final client = MockClient((req) async {
      switch ((req.method, req.url.path)) {
        case ('GET', '/api/state'):
          return json({
            'totalSeconds': seconds,
            'recents': [tapePath],
          });
        case ('POST', '/api/state'):
          final fields = jsonDecode(req.body) as Map<String, dynamic>;
          expect(fields.keys, ['totalSeconds']);
          seconds = fields['totalSeconds'] as int;
          totalWrites++;
          return http.Response('', 204);
        case ('GET', '/api/quotes'):
        case ('GET', '/api/media'):
          return json([]);
        case ('DELETE', '/api/$tapePath'):
          removed = true;
          return http.Response('', 204);
        case ('GET', '/api/samples'):
          return json([
            if (!removed)
              {
                'id': 'pulse-loop',
                'title': 'Pulse Loop',
                'category': 'Rhythm',
                'durationSeconds': 6,
              },
          ]);
        case ('GET', '/api/preferences'):
          return json({'theme': theme, 'tapes': tapes});
        case ('POST', '/api/preferences'):
          final fields = jsonDecode(req.body) as Map<String, dynamic>;
          if (fields['theme'] case final String value) {
            theme = value;
          } else {
            expect(fields.remove('path'), tapePath);
            tapes[tapePath] = fields;
          }
          return http.Response('', 204);
        default:
          return http.Response('', 404);
      }
    });
    addTearDown(client.close);
    Widget app() => TapeDeckApp(
      api: TapeDeckApi(client, Uri.parse('http://localhost/')),
      audio: FakeAudio(),
      pickAudio: () async => null,
      quoteFiles: _noQuoteFiles,
    );
    Brightness brightness() =>
        Theme.of(tester.element(find.text('Settings').first)).brightness;

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.dark);
    expect(find.text('12 minutes'), findsOneWidget);
    expect(find.byTooltip('Edit listening total'), findsNothing);
    expect(find.text('Add audio files'), findsNothing);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit listening total'));
    await tester.pumpAndSettle();
    final minutesField = find.widgetWithText(TextFormField, 'Minutes');
    final secondsField = find.widgetWithText(TextFormField, 'Seconds');
    expect(tester.widget<TextFormField>(secondsField).initialValue, '43');
    await tester.enterText(minutesField, '-1');
    await tester.tap(find.text('Save total'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a valid number of minutes.'), findsOneWidget);
    expect(totalWrites, 0);
    await tester.enterText(minutesField, '5');
    await tester.tap(find.text('Save total'));
    await tester.pumpAndSettle();
    expect(seconds, 343);
    expect(totalWrites, 1);
    expect(find.text('5 minutes'), findsOneWidget);

    expect(find.textContaining('Import replaces this list'), findsNothing);
    await tester.tap(find.byType(DropdownButton<DeckTheme>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Light').last);
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);
    expect(find.byTooltip('Remove Pulse Loop'), findsOneWidget);
    final edit = find.byTooltip('Edit Pulse Loop');
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Title'),
      'Evening Pulse',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Tape theme'),
      'Focus',
    );
    await tester.tap(find.text('Save tape'));
    await tester.pumpAndSettle();
    expect(find.text('Evening Pulse'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('5 minutes'), findsOneWidget);
    expect(find.byTooltip('Edit listening total'), findsNothing);
    expect(find.text('Evening Pulse'), findsNWidgets(2));
    expect(find.text('FOCUS'), findsOneWidget);
    expect(find.text('RHYTHM'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);
    expect(find.text('5 minutes'), findsOneWidget);
    expect(find.text('Evening Pulse'), findsNWidgets(2));
    expect(find.text('FOCUS'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    final remove = find.byTooltip('Remove Evening Pulse');
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(removed, isTrue);
    expect(find.text('Example removed.'), findsOneWidget);
    expect(find.text('Evening Pulse'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Evening Pulse'), findsNothing);
    expect(find.text('RECENTLY PLAYED'), findsNothing);
    expect(find.text('No tapes found.'), findsOneWidget);
  });

  testWidgets('a direct settings link does not expose private content', (
    tester,
  ) async {
    tester.binding.platformDispatcher.defaultRouteNameTestValue = '/settings';
    addTearDown(
      tester.binding.platformDispatcher.clearDefaultRouteNameTestValue,
    );
    final client = MockClient((_) async => http.Response('', 401));
    addTearDown(client.close);
    await tester.pumpWidget(
      TapeDeckApp(
        api: TapeDeckApi(client, Uri.parse('http://localhost/')),
        audio: FakeAudio(),
        pickAudio: () async => null,
        quoteFiles: _noQuoteFiles,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Your session expired. Go back to sign in.'),
      findsOneWidget,
    );
    expect(find.text('Add audio files'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Log in'), findsOneWidget);
  });
}
