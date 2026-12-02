import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/scrypt.dart';
import 'package:shelf/shelf.dart';

const sessionCookie = 'tapedeck_session';
const _sessionAge = 30 * 24 * 3600;
const _maxSeconds = 9007199254740991;
const _maxBody = 64 * 1024;
const _maxQuoteBody = 2 * 1024 * 1024;
const _maxUpload = 512 * 1024 * 1024;
const _maxImportCategoryLength = 120;
const _lockout = Duration(minutes: 15);
const _cors = {'access-control-allow-origin': '*'};
const _audioTypes = {
  '.mp3': 'audio/mpeg',
  '.m4a': 'audio/mp4',
  '.m4b': 'audio/mp4',
  '.mp4': 'audio/mp4',
  '.aac': 'audio/aac',
  '.wav': 'audio/wav',
  '.wave': 'audio/wav',
  '.aif': 'audio/aiff',
  '.aiff': 'audio/aiff',
  '.ogg': 'audio/ogg',
  '.oga': 'audio/ogg',
  '.flac': 'audio/flac',
  '.opus': 'audio/ogg; codecs=opus',
  '.weba': 'audio/webm',
};

String _hex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
Uint8List _unhex(String value) => Uint8List.fromList([
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
]);

List<int> _randomBytes(int count) {
  final random = Random.secure();
  return List.generate(count, (_) => random.nextInt(256));
}

Uint8List _passwordHash(String password, Uint8List salt) {
  // Match auth.json from the previous Node and Flask servers.
  final scrypt = Scrypt()..init(ScryptParameters(16384, 8, 1, 32, salt));
  return scrypt.process(Uint8List.fromList(utf8.encode(password)));
}

Future<Uint8List> _derive(String password, Uint8List salt) =>
    Isolate.run(() => _passwordHash(password, salt));

bool _equal(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  var difference = 0;
  for (var i = 0; i < left.length; i++) {
    difference |= left[i] ^ right[i];
  }
  return difference == 0;
}

Object? _readJson(File file) => jsonDecode(file.readAsStringSync());

void _writeJson(File file, Object value) {
  file.parent.createSync(recursive: true);
  final scratch = file.parent.createTempSync('.tapedeck-');
  try {
    final temporary = File(p.join(scratch.path, file.uri.pathSegments.last))
      ..createSync();
    if (!Platform.isWindows) {
      final mode = Process.runSync('chmod', ['600', temporary.path]);
      if (mode.exitCode != 0)
        throw FileSystemException(
          'Could not protect temporary file',
          temporary.path,
        );
    }
    temporary.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(value)}\n',
      flush: true,
    );
    temporary.renameSync(file.path);
  } finally {
    scratch.deleteSync(recursive: true);
  }
}

void setLogin(Directory data, String username, String password) {
  if (username.trim().isEmpty ||
      RegExp(r'[:\r\n]').hasMatch(username) ||
      password.isEmpty) {
    throw const FormatException(
      'Use a nonempty username (no colon or newlines) and password.',
    );
  }
  final salt = Uint8List.fromList(_randomBytes(16));
  _writeJson(File(p.join(data.path, 'auth.json')), {
    'user': username,
    'salt': _hex(salt),
    'hash': _hex(_passwordHash(password, salt)),
    'secret': _hex(_randomBytes(32)),
  });
}

class LoginNotConfigured implements Exception {
  const LoginNotConfigured(this.path);
  final String path;
  @override
  String toString() =>
      'No login configured at $path. Run `dart run bin/server.dart --set-login your-username` first.';
}

class _Credentials {
  _Credentials(String user, this.salt, this.hash, String secret)
    : user = sha256.convert(utf8.encode(user)).bytes,
      signing = Hmac(sha256, utf8.encode(secret));

  final List<int> user;
  final Uint8List salt;
  final Uint8List hash;
  final Hmac signing;

  static _Credentials load(Directory directory) {
    final file = File(p.join(directory.path, 'auth.json'));
    try {
      final raw = _readJson(file);
      if (raw is Map<String, dynamic>) {
        final user = raw['user'];
        final salt = raw['salt'];
        final hash = raw['hash'];
        final secret = raw['secret'];
        if (user is String &&
            user.isNotEmpty &&
            salt is String &&
            hash is String &&
            secret is String &&
            secret.isNotEmpty &&
            RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(salt) &&
            RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(hash)) {
          return _Credentials(user, _unhex(salt), _unhex(hash), secret);
        }
      }
    } on FileSystemException {
      // Do not start without valid credentials.
    } on FormatException {
      // Do not start without valid credentials.
    }
    throw LoginNotConfigured(file.path);
  }

  String sign(String expiry) =>
      signing.convert(ascii.encode(expiry)).toString();
}

class _HttpError implements Exception {
  const _HttpError(this.status);
  final int status;
}

Future<Map<String, dynamic>> _body(
  Request request, {
  int limit = _maxBody,
}) async {
  final type = request.mimeType;
  if (type != 'application/json' && !(type?.endsWith('+json') ?? false)) {
    throw const _HttpError(400);
  }
  if ((request.contentLength ?? 0) > limit) throw const _HttpError(413);
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in request.read()) {
    if (buffer.length + chunk.length > limit) throw const _HttpError(413);
    buffer.add(chunk);
  }
  try {
    final body = jsonDecode(utf8.decode(buffer.takeBytes()));
    if (body is Map<String, dynamic>) return body;
  } on FormatException {
    // Invalid request body.
  }
  throw const _HttpError(400);
}

int _seconds(Object? value, {bool allowNegative = false}) {
  final number = value is num
      ? value
      : value is String
      ? num.tryParse(value)
      : null;
  if (number == null ||
      !number.isFinite ||
      number.abs() > _maxSeconds ||
      (!allowNegative && number < 0)) {
    throw const _HttpError(400);
  }
  final integer = number.floor();
  return integer + (number - integer >= .5 ? 1 : 0);
}

Map<String, Object> _state(int seconds, Object? recents) => {
  'totalSeconds': seconds,
  'recents': recents is List
      ? recents.whereType<String>().take(3).toList()
      : <String>[],
};

bool _safeSegment(String part) =>
    part.isNotEmpty &&
    !part.startsWith('.') &&
    !RegExp(r'[/\\:\x00]').hasMatch(part);

String? _audioType(String name) => _audioTypes[p.extension(name).toLowerCase()];

bool _uploadName(String name) =>
    _safeSegment(name) &&
    name == name.trim() &&
    !name.endsWith('.') &&
    utf8.encode(name).length <= 240 &&
    !RegExp(r'[<>"|?*\x00-\x1f]').hasMatch(name) &&
    !RegExp(
      r'^(?:con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]|conin\$|conout\$)$',
      caseSensitive: false,
    ).hasMatch(name.split('.').first.trimRight());

File? _servableFile(Directory base, List<String> segments) {
  if (segments.isEmpty || !segments.every(_safeSegment)) return null;
  try {
    final root = base.resolveSymbolicLinksSync();
    final file = File(p.joinAll([root, ...segments]));
    if (file.resolveSymbolicLinksSync() == file.path &&
        file.statSync().type == FileSystemEntityType.file)
      return file;
  } on FileSystemException {
    return null;
  }
  return null;
}

Response _file(
  Request request,
  Directory root,
  List<String> parts, {
  String? type,
  bool seek = false,
}) {
  final file = _servableFile(root, parts);
  if (file == null) return Response.notFound(null);
  final length = file.lengthSync();
  final headers = {
    'content-type':
        type ?? lookupMimeType(file.path) ?? 'application/octet-stream',
    'content-length': '$length',
    if (seek) 'accept-ranges': 'bytes',
  };
  final range = seek && request.method == 'GET'
      ? request.headers['range']
      : null;
  if (range == null) {
    return Response.ok(
      request.method == 'HEAD' ? null : file.openRead(),
      headers: headers,
    );
  }
  final match = RegExp(r'^bytes=([0-9]*)-([0-9]*)$').firstMatch(range);
  var start = match?.group(1) == ''
      ? null
      : int.tryParse(match?.group(1) ?? '');
  var end = match?.group(2) == ''
      ? length - 1
      : int.tryParse(match?.group(2) ?? '');
  if (match?.group(1) == '' &&
      match?.group(2) != '' &&
      end != null &&
      end > 0) {
    start = max(0, length - end);
    end = length - 1;
  }
  if (start == null ||
      end == null ||
      start < 0 ||
      start >= length ||
      start > end) {
    return Response(
      416,
      headers: {'content-range': 'bytes */$length', 'accept-ranges': 'bytes'},
    );
  }
  end = min(end, length - 1);
  return Response(
    206,
    body: file.openRead(start, end + 1),
    headers: {
      ...headers,
      'content-length': '${end - start + 1}',
      'content-range': 'bytes $start-$end/$length',
    },
  );
}

Response _json(Object data, {bool head = false}) {
  final body = utf8.encode(jsonEncode(data));
  return Response.ok(
    head ? null : body,
    headers: {
      'content-type': 'application/json; charset=utf-8',
      'content-length': '${body.length}',
    },
  );
}

typedef _Preferences = ({
  String theme,
  Map<String, dynamic> tapes,
  Set<String> hiddenSamples,
});

class TapeDeckServer {
  TapeDeckServer({
    required this.data,
    required this.media,
    required this.samples,
    required this.client,
    required this.defaultQuotes,
    this.trustProxy = false,
    this.badLoginDelay = const Duration(seconds: 1),
  }) : _credentials = _Credentials.load(data),
       _catalog =
           (_readJson(File(p.join(samples.path, 'catalog.json'))) as List)
               .whereType<Map<String, dynamic>>()
               .where(
                 (item) =>
                     item['id'] is String &&
                     RegExp(
                       r'^[a-z0-9]+(?:-[a-z0-9]+)*$',
                     ).hasMatch(item['id'] as String),
               )
               .toList();

  final Directory data, media, samples, client;
  final File defaultQuotes;
  final bool trustProxy;
  final Duration badLoginDelay;
  final _Credentials _credentials;
  final List<Map<String, dynamic>> _catalog;
  late final _sampleFiles = {for (final item in _catalog) '${item['id']}.wav'};
  late final _stateFile = File(p.join(data.path, 'state.json'));
  final _clock = Stopwatch()..start();
  final _failures = <String, ({Duration start, int count})>{};
  Duration _lastPrune = -_lockout;
  int _checking = 0;

  Map<String, Object> _readState() {
    try {
      final raw = _readJson(_stateFile);
      if (raw is Map<String, dynamic>)
        return _state(_seconds(raw['totalSeconds']), raw['recents']);
    } on FileSystemException {
      // Start from zero if no state file exists.
    } on FormatException {
      // Do not overwrite a corrupt file on a GET.
    } on _HttpError {
      // Do not overwrite a corrupt file on a GET.
    }
    return _state(0, []);
  }

  File get _quotesFile => File(p.join(data.path, 'quotes.json'));
  File get _preferencesFile => File(p.join(data.path, 'preferences.json'));

  _Preferences _preferences() {
    try {
      final raw = _readJson(_preferencesFile);
      if (raw is Map<String, dynamic>) {
        final tapes = raw['tapes'];
        final hidden = raw['hiddenSamples'];
        return (
          theme: raw['theme'] == 'light' ? 'light' : 'dark',
          tapes: tapes is Map<String, dynamic> ? tapes : {},
          hiddenSamples: hidden is List
              ? hidden.whereType<String>().toSet()
              : {},
        );
      }
    } on FileSystemException {
      // Preferences are optional for existing installations.
    } on FormatException {
      // Use defaults for an unreadable JSON file.
    }
    return (theme: 'dark', tapes: {}, hiddenSamples: {});
  }

  void _writePreferences(_Preferences preferences, {String? theme}) =>
      _writeJson(_preferencesFile, {
        'theme': theme ?? preferences.theme,
        'tapes': preferences.tapes,
        if (preferences.hiddenSamples.isNotEmpty)
          'hiddenSamples': preferences.hiddenSamples.toList(),
      });

  bool _hasTape(String path, Set<String> hiddenSamples) {
    final parts = path.split('/');
    if (parts.length < 2) return false;
    return switch (parts.first) {
      'samples' =>
        parts.length == 2 &&
            _sampleFiles.contains(parts.last) &&
            !hiddenSamples.contains(parts.last),
      'media' =>
        _audioType(parts.last) != null &&
            _servableFile(media, parts.sublist(1)) != null,
      _ => false,
    };
  }

  Future<Response> _savePreferences(Request request) async {
    final fields = await _body(request);
    final preferences = _preferences();
    var theme = preferences.theme;
    if (fields.containsKey('theme')) {
      final value = fields['theme'];
      if (value is! String || (value != 'dark' && value != 'light')) {
        throw const _HttpError(400);
      }
      theme = value;
    } else {
      final path = fields['path'];
      final title = fields['title'];
      final category = fields['category'];
      if (path is! String ||
          title is! String ||
          title.trim().isEmpty ||
          category is! String) {
        throw const _HttpError(400);
      }
      if (!_hasTape(path, preferences.hiddenSamples)) {
        return Response.notFound(null);
      }
      preferences.tapes[path] = {
        'title': title.trim(),
        'category': category.trim(),
      };
    }
    _writePreferences(preferences, theme: theme);
    return Response(204);
  }

  List<dynamic> _quotes() {
    for (final path in [_quotesFile, defaultQuotes]) {
      try {
        final raw = _readJson(path);
        if (raw is List) return raw;
      } on FileSystemException {
        continue;
      } on FormatException {
        continue;
      }
    }
    return [];
  }

  Future<Response> _saveQuotes(Request request) async {
    final entries = (await _body(request, limit: _maxQuoteBody))['quotes'];
    if (entries is! List) throw const _HttpError(400);
    final quotes = <Map<String, String>>[];
    for (final entry in entries) {
      if (entry is! Map<String, dynamic>) throw const _HttpError(400);
      final text = entry['text'];
      final author = entry['author'];
      if (text is! String ||
          text.trim().isEmpty ||
          (author != null && author is! String)) {
        throw const _HttpError(400);
      }
      quotes.add({
        'text': text.trim(),
        'author': (author as String?)?.trim() ?? '',
      });
    }
    _writeJson(_quotesFile, quotes);
    return Response(204);
  }

  List<String> _media() {
    final tracks = <String>[];
    void scan(Directory directory, List<String> parents) {
      try {
        for (final entry in directory.listSync(followLinks: false)) {
          final name = p.basename(entry.path);
          if (!_safeSegment(name)) continue;
          final parts = [...parents, name];
          if (entry is Directory) scan(entry, parts);
          if (entry is File && _audioType(name) != null) {
            tracks.add('media/${parts.join('/')}');
          }
        }
      } on FileSystemException {
        // Missing or unreadable directories have no playable files.
      }
    }

    scan(media, []);
    return tracks..sort();
  }

  Future<Response> _uploadMedia(Request request, List<String> parts) async {
    final category = request.url.queryParameters['category']?.trim();
    if (!parts.every(_uploadName) ||
        (category != null && category.length > _maxImportCategoryLength)) {
      throw const _HttpError(400);
    }
    if (_audioType(parts.last) == null ||
        request.mimeType != 'application/octet-stream') {
      throw const _HttpError(415);
    }
    if ((request.contentLength ?? 0) > _maxUpload) throw const _HttpError(413);
    media.createSync(recursive: true);
    final root = Directory(media.resolveSymbolicLinksSync());
    final destination = p.joinAll([root.path, ...parts]);
    void checkDestination({bool createParents = false}) {
      var parent = root.path;
      for (final part in parts.take(parts.length - 1)) {
        parent = p.join(parent, part);
        final type = FileSystemEntity.typeSync(parent, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          if (!createParents) return;
          Directory(parent).createSync();
        } else if (type != FileSystemEntityType.directory ||
            Directory(parent).resolveSymbolicLinksSync() != parent) {
          throw const _HttpError(409);
        }
      }
      if (FileSystemEntity.typeSync(destination, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const _HttpError(409);
      }
    }

    checkDestination();
    final scratch = root.createTempSync('.tapedeck-upload-');
    try {
      final temporary = File(p.join(scratch.path, 'audio'));
      final output = await temporary.open(mode: FileMode.writeOnly);
      var size = 0;
      try {
        await for (final chunk in request.read()) {
          size += chunk.length;
          if (size > _maxUpload) throw const _HttpError(413);
          await output.writeFrom(chunk);
        }
      } finally {
        await output.close();
      }
      if (size == 0) throw const _HttpError(400);
      // Recheck every parent and commit without yielding to another request.
      checkDestination(createParents: true);
      final preferences = _preferences();
      final path = 'media/${parts.join('/')}';
      final hadDetails = preferences.tapes.remove(path) != null;
      if (category != null) preferences.tapes[path] = {'category': category};
      if (category != null || hadDetails) _writePreferences(preferences);
      temporary.renameSync(destination);
      return Response(201);
    } finally {
      scratch.deleteSync(recursive: true);
    }
  }

  Response _deleteMedia(List<String> parts) {
    if (_audioType(parts.last) == null) return Response.notFound(null);
    final file = _servableFile(media, parts);
    if (file == null) return Response.notFound(null);
    file.deleteSync();
    return Response(204);
  }

  Response _removeSample(String name) {
    if (!_sampleFiles.contains(name)) return Response.notFound(null);
    final preferences = _preferences();
    if (preferences.hiddenSamples.add(name)) {
      preferences.tapes.remove('samples/$name');
      _writePreferences(preferences);
    }
    return Response(204);
  }

  InternetAddress? _address(Request request) =>
      (request.context['shelf.io.connection_info'] as HttpConnectionInfo?)
          ?.remoteAddress;

  bool _localProxy(Request request) {
    final ip = _address(request);
    return trustProxy &&
        (ip?.isLoopback == true || ip?.address == '::ffff:127.0.0.1');
  }

  String _clientIp(Request request) {
    final forwarded = _localProxy(request)
        ? request.headers['x-forwarded-for']?.split(',').last.trim()
        : null;
    return forwarded != null && InternetAddress.tryParse(forwarded) != null
        ? forwarded
        : _address(request)?.address ?? '';
  }

  Future<int> _attempt(Request request, Object? user, Object? password) async {
    if (user is! String || password is! String) return 400;
    final ip = _clientIp(request);
    final now = _clock.elapsed;
    if (now - _lastPrune >= _lockout) {
      _failures.removeWhere((_, value) => now - value.start >= _lockout);
      _lastPrune = now;
    }
    final previous = _failures[ip];
    final active = previous != null && now - previous.start < _lockout
        ? previous
        : null;
    if ((active?.count ?? 0) >= 5 || _checking >= 4) return 429;
    _failures[ip] = (
      start: active?.start ?? now,
      count: (active?.count ?? 0) + 1,
    );
    _checking++;
    try {
      final hash = await _derive(password, _credentials.salt);
      final userOk = _equal(
        sha256.convert(utf8.encode(user)).bytes,
        _credentials.user,
      );
      if (_equal(hash, _credentials.hash) && userOk) {
        _failures.remove(ip);
        return 204;
      }
      return 401;
    } finally {
      _checking--;
    }
  }

  Future<int> _basic(Request request) async {
    final header = request.headers['authorization'];
    if (header == null || !header.toLowerCase().startsWith('basic '))
      return 401;
    try {
      final text = utf8.decode(base64.decode(header.substring(6).trim()));
      final colon = text.indexOf(':');
      if (colon >= 0)
        return await _attempt(
          request,
          text.substring(0, colon),
          text.substring(colon + 1),
        );
    } on FormatException {
      return 401;
    }
    return 401;
  }

  bool _session(Request request) {
    final cookie = (request.headers['cookie'] ?? '')
        .split(';')
        .map((part) => part.trim());
    final token = cookie
        .where((part) => part.startsWith('$sessionCookie='))
        .firstOrNull;
    if (token == null) return false;
    final match = RegExp(
      r'^([0-9]{1,15})\.([0-9a-f]{64})$',
    ).firstMatch(token.substring(sessionCookie.length + 1));
    if (match == null || int.parse(match[1]!) < _epoch) return false;
    return _equal(
      ascii.encode(_credentials.sign(match[1]!)),
      ascii.encode(match[2]!),
    );
  }

  int get _epoch => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  Response _sessionCookie(Request request, {required bool logout}) {
    final expires = '${_epoch + _sessionAge}';
    final value = logout ? '' : '$expires.${_credentials.sign(expires)}';
    final secure =
        request.requestedUri.scheme == 'https' ||
        (_localProxy(request) &&
            request.headers['x-forwarded-proto'] == 'https');
    final cookie =
        '$sessionCookie=$value; Max-Age=${logout ? 0 : _sessionAge}; Path=/; HttpOnly; SameSite=Lax${secure ? '; Secure' : ''}';
    return Response(204, headers: {'set-cookie': cookie});
  }

  Future<Response> _route(Request request) async {
    final method = request.method;
    final get = method == 'GET' || method == 'HEAD';
    final post = method == 'POST';
    final head = method == 'HEAD';
    if (method == 'OPTIONS')
      return Response(
        204,
        headers: {
          'access-control-allow-methods': 'GET, POST, PUT, DELETE, OPTIONS',
          'access-control-allow-headers': 'Content-Type, Authorization',
        },
      );
    final path = request.url.pathSegments;
    final api = path.firstOrNull == 'api';
    if (api && path.length == 2 && path[1] == 'login') {
      if (!post) return Response(405, headers: {'allow': 'POST'});
      final fields = await _body(request);
      final result = await _attempt(
        request,
        fields['user'],
        fields['password'],
      );
      if (result == 204) return _sessionCookie(request, logout: false);
      if (result == 401) await Future<void>.delayed(badLoginDelay);
      return Response(result);
    }

    final audio = path.firstOrNull == 'media' || path.firstOrNull == 'samples';
    // The compiled Flutter shell is public. Only bundles built in client/build/web go there.
    if (!api && !audio) {
      if (!get) return Response(405, headers: {'allow': 'GET, HEAD'});
      final entry =
          path.isEmpty || (path.length == 1 && path[0] == 'login.html');
      return _file(request, client, entry ? ['index.html'] : path);
    }
    if (!_session(request)) {
      final outcome = await _basic(request);
      if (outcome == 429) return Response(429);
      if (outcome != 204)
        return api ? Response(401) : Response.found('/login.html');
    }
    if (audio) {
      if (!get) return Response(405, headers: {'allow': 'GET, HEAD'});
      if (path.length < 2) return Response.notFound(null);
      if (path[0] == 'samples') {
        if (path.length != 2 ||
            !_sampleFiles.contains(path[1]) ||
            _preferences().hiddenSamples.contains(path[1])) {
          return Response.notFound(null);
        }
        return _file(
          request,
          samples,
          [path[1]],
          type: 'audio/wav',
          seek: true,
        );
      }
      final type = _audioType(path.last);
      if (type == null) return Response.notFound(null);
      return _file(request, media, path.sublist(1), type: type, seek: true);
    }
    if (path.length > 2 && path[1] == 'media') {
      if (method == 'DELETE') return _deleteMedia(path.sublist(2));
      if (method == 'PUT') return _uploadMedia(request, path.sublist(2));
      return Response(405, headers: {'allow': 'PUT, DELETE'});
    }
    if (path.length == 3 && path[1] == 'samples') {
      return method == 'DELETE'
          ? _removeSample(path[2])
          : Response(405, headers: {'allow': 'DELETE'});
    }
    if (path.length != 2) return Response.notFound(null);
    switch (path[1]) {
      case 'logout':
        return post
            ? _sessionCookie(request, logout: true)
            : Response(405, headers: {'allow': 'POST'});
      case 'media':
        return get
            ? _json(_media(), head: head)
            : Response(405, headers: {'allow': 'GET, HEAD'});
      case 'samples':
        if (!get) return Response(405, headers: {'allow': 'GET, HEAD'});
        final hidden = _preferences().hiddenSamples;
        return _json([
          for (final item in _catalog)
            if (!hidden.contains('${item['id']}.wav')) item,
        ], head: head);
      case 'quotes':
        if (get) return _json(_quotes(), head: head);
        if (post) return _saveQuotes(request);
        return Response(405, headers: {'allow': 'GET, HEAD, POST'});
      case 'preferences':
        if (get) {
          final preferences = _preferences();
          return _json({
            'theme': preferences.theme,
            'tapes': preferences.tapes,
          }, head: head);
        }
        if (post) return _savePreferences(request);
        return Response(405, headers: {'allow': 'GET, HEAD, POST'});
      case 'state':
        if (get) return _json(_readState(), head: head);
        if (!post) return Response(405, headers: {'allow': 'GET, HEAD, POST'});
        final fields = await _body(request);
        final state = <String, Object?>{..._readState(), ...fields};
        _writeJson(
          _stateFile,
          _state(_seconds(state['totalSeconds']), state['recents']),
        );
        return Response(204);
      case 'credit':
      case 'score':
        if (!post) return Response(405, headers: {'allow': 'POST'});
        final credit = path[1] == 'credit';
        final fields = await _body(request);
        final amount = _seconds(
          fields[credit ? 'seconds' : 'totalSeconds'],
          allowNegative: credit,
        );
        // No await between read and write: updates cannot interleave in this isolate.
        final state = _readState();
        final previous = state['totalSeconds'] as int;
        state['totalSeconds'] = credit
            ? (previous + amount).clamp(0, _maxSeconds)
            : max(previous, amount);
        _writeJson(_stateFile, state);
        return _json(state);
      default:
        return Response.notFound(null);
    }
  }

  Future<Response> call(Request request) async {
    Response response;
    try {
      response = await _route(request);
    } on _HttpError catch (error) {
      response = Response(error.status);
    } on FormatException {
      response = Response(400);
    } on FileSystemException {
      response = Response.internalServerError();
    }
    return response.change(
      headers: {
        ..._cors,
        'cache-control': 'no-store',
        'x-content-type-options': 'nosniff',
      },
    );
  }
}
