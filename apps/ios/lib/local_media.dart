import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'tapedeck_core.dart';

const _maxAudioBytes = 512 * 1024 * 1024;
const _maxQuoteBytes = 4 * 1024 * 1024;
const maxSavedQuoteBytes = 2 * 1024 * 1024;
const _files = MethodChannel('tapedeck/ios_files');
const _mediaFolder = 'TapeDeckMedia';
const _samplesFolder = 'TapeDeckSamples';

const _audioExtensions = [
  'mp3',
  'm4a',
  'm4b',
  'mp4',
  'aac',
  'wav',
  'wave',
  'aif',
  'aiff',
  'ogg',
  'oga',
  'flac',
  'opus',
  'weba',
];

bool isAudioPath(String path) => _audioExtensions.contains(
  p.posix.extension(path).replaceFirst('.', '').toLowerCase(),
);

class ImportedAudioSource {
  const ImportedAudioSource({required this.displayPath, required this.copyTo});

  final String displayPath;
  final Future<void> Function(String destination) copyTo;
}

abstract class TapeDeckImporter {
  Future<List<ImportedAudioSource>?> importFiles();
}

class PlatformTapeDeckImporter implements TapeDeckImporter {
  const PlatformTapeDeckImporter({this.picker});

  final FilePicker? picker;

  @override
  Future<List<ImportedAudioSource>?> importFiles() async {
    // FilePicker imports provider files into the sandbox before handing them
    // back to Dart. The paths remain readable while the theme form is open.
    final selection = await (picker ?? FilePicker.platform).pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: _audioExtensions,
    );
    if (selection == null) return null;
    if (selection.files.isEmpty) {
      throw const FormatException(
        'Files could not read the selection. Try again.',
      );
    }
    final pathCounts = <String, int>{};
    for (final picked in selection.files) {
      if (picked.path case final String path) {
        pathCounts.update(path, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    return [
      for (final picked in selection.files)
        ImportedAudioSource(
          displayPath: picked.name,
          copyTo: (destination) async {
            final path = picked.path;
            if (path == null || path.isEmpty) {
              throw const FormatException(
                'Files could not read this selection.',
              );
            }
            // Some providers cache same-named selections at the same path.
            if (pathCounts[path]! > 1) {
              throw const FormatException(
                'Select files with the same name separately.',
              );
            }
            final file = File(path);
            if (!await file.exists()) {
              throw const FormatException(
                'The selected file is no longer available.',
              );
            }
            final size = await file.length();
            if (size == 0) {
              throw const FormatException('The audio file is empty.');
            }
            if (size > _maxAudioBytes) {
              throw const FormatException('The audio file exceeds 512 MiB.');
            }
            await file.copy(destination);
          },
        ),
    ];
  }
}

class TapeMedia {
  const TapeMedia({this.documents = getApplicationDocumentsDirectory});

  final Future<Directory> Function() documents;

  static bool _validPart(String part) =>
      part.isNotEmpty &&
      !part.startsWith('.') &&
      part == part.trim() &&
      !part.endsWith('.') &&
      utf8.encode(part).length <= 240 &&
      !RegExp(r'[/\\:\x00-\x1f]').hasMatch(part);

  /// Returns null for a duplicate. The selected originals are never modified.
  Future<Track?> copy(ImportedAudioSource source, String category) async {
    final parts = source.displayPath.split('/');
    if (!parts.every(_validPart) || !isAudioPath(parts.last)) {
      throw const FormatException('The file or folder name is invalid.');
    }
    final root = await documents();
    var parent = root.path;
    for (final part in [_mediaFolder, ...parts.take(parts.length - 1)]) {
      parent = p.join(parent, part);
      final type = await FileSystemEntity.type(parent, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        await Directory(parent).create();
      } else if (type != FileSystemEntityType.directory) {
        return null;
      }
    }
    final target = p.join(parent, parts.last);
    Future<bool> exists() async =>
        await FileSystemEntity.type(target, followLinks: false) !=
        FileSystemEntityType.notFound;
    if (await exists()) return null;

    final scratch = await Directory(parent).createTemp('.tapedeck-');
    try {
      final temporary = File(p.join(scratch.path, 'audio'));
      await source.copyTo(temporary.path);
      final size = await temporary.length();
      if (size == 0) throw const FormatException('The audio file is empty.');
      if (size > _maxAudioBytes) {
        throw const FormatException('The audio file exceeds 512 MiB.');
      }
      if (await exists()) return null;
      await temporary.rename(target);
      return Track.fromImportedPath(
        target,
        displayPath: source.displayPath,
        category: category,
      );
    } finally {
      await scratch.delete(recursive: true);
    }
  }

  /// iOS can change the sandbox's absolute path on an app update.
  static Track? resolveStoredTrack(Directory root, Track track) {
    final parts = p.split(track.filePath);
    final index = parts.indexOf('Documents');
    if (index >= 0 &&
        parts.length > index + 2 &&
        const {_mediaFolder, _samplesFolder}.contains(parts[index + 1])) {
      final suffix = parts.skip(index + 1).toList();
      // Files accepted by old releases are not subject to new import rules.
      if (suffix.every((part) => part != '.' && part != '..')) {
        final rebased = p.joinAll([root.path, ...suffix]);
        if (File(rebased).existsSync()) {
          return track.copyWith(filePath: rebased);
        }
      }
    }
    return File(track.filePath).existsSync() ? track : null;
  }

  Future<void> remove(Track track) async {
    final root = await documents();
    final path = track.filePath;
    final managed = [
      _mediaFolder,
      _samplesFolder,
    ].any((folder) => p.isWithin(p.join(root.path, folder), path));
    // Older versions could register an external path; remove only its entry.
    if (!managed || !await File(path).exists()) return;
    final realRoot = await root.resolveSymbolicLinks();
    final canonical = await File(path).resolveSymbolicLinks();
    if (canonical != p.join(realRoot, p.relative(path, from: root.path))) {
      throw const FileSystemException('Cannot delete a linked audio file.');
    }
    await File(path).delete();
  }
}

typedef QuoteFiles = ({
  Future<String?> Function() pick,
  Future<void> Function(String) save,
});
const platformQuoteFiles = (pick: _pickQuotes, save: _exportQuotes);

Future<String?> _pickQuotes() async {
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: const ['json'],
  );
  if (result == null) return null;
  final path = result.files.single.path;
  if (path == null) {
    throw const FormatException('Could not read the selected file.');
  }
  final file = File(path);
  if (await file.length() > _maxQuoteBytes) {
    throw const FormatException('Choose a JSON file smaller than 4 MiB.');
  }
  return file.readAsString();
}

Future<void> _exportQuotes(String json) async {
  await FilePicker.platform.saveFile(
    fileName: 'quotes.json',
    type: FileType.custom,
    allowedExtensions: const ['json'],
    bytes: Uint8List.fromList(utf8.encode(json)),
  );
}

String encodeQuoteJson(List<Quote> quotes) =>
    '${const JsonEncoder.withIndent('  ').convert(quotes.map((q) => q.toJson()).toList())}\n';

List<Quote> decodeQuoteJson(String json) {
  final Object? value;
  try {
    value = jsonDecode(json);
  } on FormatException {
    throw const FormatException('Choose a valid JSON file.');
  }
  if (value is! List) {
    throw const FormatException('Expected a JSON array of quotes.');
  }
  final quotes = <Quote>[];
  for (final (index, item) in value.indexed) {
    final text = item is Map ? item['text'] : null;
    final author = item is Map ? item['author'] : null;
    if (text is! String ||
        text.trim().isEmpty ||
        (author != null && author is! String)) {
      throw FormatException(
        'Quote ${index + 1} needs text and an optional author.',
      );
    }
    quotes.add(
      Quote(text: text.trim(), author: (author as String?)?.trim() ?? ''),
    );
  }
  return quotes;
}

Future<String?> iosBuildVersion() async {
  try {
    return await _files.invokeMethod<String>('buildVersion');
  } on MissingPluginException {
    return null;
  }
}
