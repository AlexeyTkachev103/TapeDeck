import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'api.dart';
import 'quote_json.dart';

const browserQuoteFiles = (pick: _pickQuoteJson, save: _saveQuoteJson);

const _audioExtensions = [
  '.mp3',
  '.m4a',
  '.m4b',
  '.mp4',
  '.aac',
  '.wav',
  '.wave',
  '.aif',
  '.aiff',
  '.ogg',
  '.oga',
  '.flac',
  '.opus',
  '.weba',
];

AudioPicker? get browserFolderPicker =>
    web.HTMLInputElement().has('webkitdirectory') ? _pickBrowserFolder : null;

Future<List<web.File>?> _pickFiles(
  String accept, {
  bool multiple = false,
  bool directory = false,
}) async {
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = accept
    ..multiple = multiple
    ..setAttribute('hidden', '');
  if (directory) input.webkitdirectory = true;
  final selection = Completer<List<web.File>?>();
  final changed = ((web.Event _) {
    if (selection.isCompleted) return;
    final files = input.files;
    selection.complete([
      if (files != null)
        for (var index = 0; index < files.length; index++)
          if (files.item(index) case final file?) file,
    ]);
  }).toJS;
  final cancelled = ((web.Event _) {
    if (!selection.isCompleted) selection.complete(null);
  }).toJS;
  input.addEventListener('change', changed);
  input.addEventListener('cancel', cancelled);
  web.document.body?.append(input);
  try {
    input.click();
    return await selection.future;
  } finally {
    input.removeEventListener('change', changed);
    input.removeEventListener('cancel', cancelled);
    input.remove();
  }
}

Future<AudioSelection?> pickBrowserAudio() => _pickAudio(directory: false);
Future<AudioSelection?> _pickBrowserFolder() => _pickAudio(directory: true);

Future<AudioSelection?> _pickAudio({required bool directory}) async {
  final files = await _pickFiles(
    directory ? '' : 'audio/*,${_audioExtensions.join(',')}',
    multiple: true,
    directory: directory,
  );
  if (files == null) return null;
  final audio = <PickedAudio>[];
  for (final file in files) {
    final name = file.name.toLowerCase();
    if (!_audioExtensions.any(name.endsWith)) continue;
    var folders = const <String>[];
    if (directory) {
      folders = file.webkitRelativePath.split('/');
      if (folders.length < 2 || folders.removeLast() != file.name) {
        throw const FormatException(
          'Could not read the selected folder. Use Add audio files instead.',
        );
      }
    }
    audio.add(
      PickedAudio(file.name, file.size, _sender(file), folders: folders),
    );
  }
  return (files: audio, skipped: files.length - audio.length);
}

Future<int> Function(Uri) _sender(web.File file) => (url) async {
  final headers = web.Headers()
    ..set('Content-Type', 'application/octet-stream');
  // Sending the browser File directly avoids buffering the audio in Dart.
  final response = await web.window
      .fetch(
        url.toString().toJS,
        web.RequestInit(method: 'PUT', headers: headers, body: file),
      )
      .toDart;
  return response.status;
};

Future<String?> _pickQuoteJson() async {
  final file = (await _pickFiles('.json,application/json'))?.firstOrNull;
  if (file == null) return null;
  if (file.size > maxQuoteFileBytes) {
    throw const FormatException('Choose a JSON file smaller than 4 MiB.');
  }
  return (await file.text().toDart).toDart;
}

void _saveQuoteJson(String json) {
  final blob = web.Blob(
    [json.toJS].toJS,
    web.BlobPropertyBag(type: 'application/json'),
  );
  final url = web.URL.createObjectURL(blob);
  final link = web.HTMLAnchorElement()
    ..href = url
    ..download = 'quotes.json';
  web.document.body?.append(link);
  try {
    link.click();
  } finally {
    link.remove();
    Timer(const Duration(seconds: 1), () => web.URL.revokeObjectURL(url));
  }
}
