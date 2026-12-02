import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'quote_json.dart';

class ApiError implements Exception {
  const ApiError(this.code);
  final int code;
}

String uploadError(Object error) => switch (error) {
  ApiError(code: 400) =>
    'The file is empty or its file or folder name is invalid.',
  ApiError(code: 404 || 405) =>
    'This server does not accept uploads. Restart TapeDeck to load the updated server.',
  ApiError(code: 413) => 'The audio file is too large. The limit is 512 MiB.',
  ApiError(code: 415) =>
    'That audio format is not supported. Try MP3, M4A, or WAV.',
  _ => 'Could not upload audio. Check the connection and try again.',
};

typedef AudioSelection = ({List<PickedAudio> files, int skipped});
typedef AudioPicker = Future<AudioSelection?> Function();

class PickedAudio {
  const PickedAudio(this.name, this.size, this.send, {this.folders = const []});
  final String name;
  final int size;
  final Future<int> Function(Uri destination) send;
  final List<String> folders;

  List<String> get pathSegments => [...folders, name];
  String get relativePath => pathSegments.join('/');
}

class TapeDeckApi {
  TapeDeckApi(this._client, this.base);

  final http.Client _client;
  final Uri base;

  Future<Object?> _request(
    String path, {
    bool post = false,
    Map<String, Object>? body,
  }) async {
    final uri = base.resolve('api/$path');
    final response = post
        ? await _client.post(
            uri,
            headers: body == null ? null : {'Content-Type': 'application/json'},
            body: body == null ? null : jsonEncode(body),
          )
        : await _client.get(uri);
    _check(response.statusCode);
    return response.bodyBytes.isEmpty
        ? null
        : jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<void> login(String user, String password) async {
    await _request(
      'login',
      post: true,
      body: {'user': user, 'password': password},
    );
  }

  Future<void> logout() async => _request('logout', post: true);

  Future<ListeningState> state() async =>
      ListeningState.fromJson(await _request('state') as Map<String, dynamic>);

  Future<void> saveRecents(List<String> recents) async =>
      _request('state', post: true, body: {'recents': recents});

  Future<void> saveTotal(int seconds) async =>
      _request('state', post: true, body: {'totalSeconds': seconds});

  Future<ListeningState> credit(int seconds) async => ListeningState.fromJson(
    await _request('credit', post: true, body: {'seconds': seconds})
        as Map<String, dynamic>,
  );

  static void _check(int status) {
    if (status < 200 || status >= 300) throw ApiError(status);
  }

  Future<List<String>> media() async =>
      (await _request('media') as List).whereType<String>().toList();

  Uri _mediaUrl(Iterable<String> segments) =>
      base.resolveUri(Uri(pathSegments: ['api', 'media', ...segments]));

  Future<void> upload(PickedAudio file, {required String category}) async {
    if (file.size == 0) throw const ApiError(400);
    if (file.size > 512 * 1024 * 1024) throw const ApiError(413);
    final destination = _mediaUrl(
      file.pathSegments,
    ).replace(queryParameters: {'category': category});
    _check(await file.send(destination));
  }

  Future<void> deleteTape(Tape tape) async {
    final destination = base.resolveUri(
      Uri(pathSegments: ['api', ...tape.url.pathSegments]),
    );
    _check((await _client.delete(destination)).statusCode);
  }

  Future<DeckPreferences> preferences() async {
    final Map<String, dynamic> json;
    try {
      json = await _request('preferences') as Map<String, dynamic>;
    } on ApiError catch (error) {
      // The rebuilt frontend can be served before the server is restarted.
      if (error.code != 404) rethrow;
      return (theme: DeckTheme.dark, tapes: <String, TapeOverrides>{});
    }
    final tapes = <String, TapeOverrides>{};
    final entries = json['tapes'];
    if (entries is Map<String, dynamic>) {
      for (final MapEntry(:key, :value) in entries.entries) {
        if (value is Map && value['category'] is String) {
          final title = value['title'];
          tapes[key] = (
            title: title is String ? title : null,
            category: value['category'] as String,
          );
        }
      }
    }
    return (
      theme: json['theme'] == 'light' ? DeckTheme.light : DeckTheme.dark,
      tapes: tapes,
    );
  }

  Future<void> saveTheme(DeckTheme theme) async =>
      _request('preferences', post: true, body: {'theme': theme.name});

  Future<void> saveTapeDetails(Tape tape, TapeDetails details) async =>
      _request(
        'preferences',
        post: true,
        body: {
          'path': tape.path,
          'title': details.title,
          'category': details.category,
        },
      );

  Future<List<Tape>> tapes(Map<String, TapeOverrides> details) async {
    final paths = await media();
    final tapes = [...paths.map(Tape.personal), ...await _samples()];
    return [
      for (final tape in tapes)
        if (details[tape.path] case final edit?)
          tape.withDetails(edit)
        else
          tape,
    ]..sort(compareTapes);
  }

  Future<List<Tape>> _samples() async => (await _request('samples') as List)
      .whereType<Map<String, dynamic>>()
      .map(Tape.example)
      .toList();

  Future<List<CompletionQuote>> quotes() async =>
      (await _request('quotes') as List)
          .whereType<Map<String, dynamic>>()
          .where((quote) => quote['text'] is String)
          .map(
            (quote) => (
              text: quote['text'] as String,
              author: quote['author'] is String
                  ? quote['author'] as String
                  : '',
            ),
          )
          .toList();

  Future<void> saveQuotes(List<CompletionQuote> quotes) async =>
      _request('quotes', post: true, body: {'quotes': quoteEntries(quotes)});
}
