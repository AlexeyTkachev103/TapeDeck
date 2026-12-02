import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf_io.dart' as shelf;
import 'package:tapedeck_server/server.dart';

Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.')
    ..addFlag(
      'lan',
      negatable: false,
      help: 'Listen on all interfaces (trusted networks only).',
    )
    ..addOption(
      'set-login',
      valueHelp: 'username',
      help: 'Create or reset the web login.',
    );
  final root = p.dirname(p.dirname(Platform.script.toFilePath()));
  Directory directory(String env, List<String> fallback) => Directory(
    p.absolute(Platform.environment[env] ?? p.joinAll([root, ...fallback])),
  );
  try {
    final args = parser.parse(arguments);
    if (args.flag('help')) {
      stdout.writeln(
        'Usage: dart run bin/server.dart [options]\n${parser.usage}',
      );
      return;
    }
    if (args.rest.isNotEmpty)
      throw const FormatException('Unexpected arguments. Use --help.');
    final data = directory('TAPEDECK_DATA_DIR', ['data']);
    final user = args.option('set-login');
    if (user != null) {
      setLogin(data, user, _readPassword());
      stdout.writeln('Login saved to ${p.join(data.path, 'auth.json')}.');
      return;
    }
    final port = int.tryParse(Platform.environment['PORT'] ?? '8777');
    if (port == null || port < 0 || port > 65535)
      throw const FormatException('PORT must be between 0 and 65535.');
    final client = Directory(p.join(root, 'client', 'build', 'web'));
    final app = TapeDeckServer(
      data: data,
      media: directory('TAPEDECK_MEDIA_DIR', ['media']),
      samples: Directory(
        p.normalize(p.join(root, '..', '..', 'tapes', 'examples')),
      ),
      client: client,
      defaultQuotes: File(p.join(root, 'defaults', 'quotes.json')),
      trustProxy: Platform.environment['TAPEDECK_TRUST_PROXY'] == '1',
    );
    if (!File(p.join(client.path, 'index.html')).existsSync()) {
      throw const FormatException(
        'Web build missing. In client/, run `flutter build web --no-web-resources-cdn`.',
      );
    }
    final server = await shelf.serve(
      app.call,
      args.flag('lan') ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
      port,
    );
    stdout.writeln('TapeDeck at http://localhost:${server.port}');
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  } on LoginNotConfigured catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  } on IOException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}

String _readPassword() {
  // Piped input is useful for automation; interactive input hides both entries.
  if (!stdin.hasTerminal)
    return stdin.readLineSync(encoding: systemEncoding) ?? '';
  final echo = stdin.echoMode;
  try {
    stdin.echoMode = false;
    stdout.write('New password: ');
    final password = stdin.readLineSync();
    stdout.writeln();
    if (password == null || password.isEmpty)
      throw const FormatException('No password entered.');
    stdout.write('Confirm password: ');
    final confirm = stdin.readLineSync();
    stdout.writeln();
    if (password != confirm)
      throw const FormatException(
        'Passwords do not match; the login was not changed.',
      );
    return password;
  } finally {
    stdin.echoMode = echo;
  }
}
