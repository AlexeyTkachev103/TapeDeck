import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'tapedeck_core.dart';

const _assets = 'packages/tapedeck_samples/examples';

Future<List<Track>> loadSampleTracks(Directory documents) async {
  final raw = await rootBundle.loadString('$_assets/catalog.json');
  final entries = jsonDecode(raw) as List<dynamic>;
  final directory = Directory(p.join(documents.path, 'TapeDeckSamples'));
  await directory.create(recursive: true);

  final tracks = <Track>[];
  for (final entry in entries.cast<Map<String, dynamic>>()) {
    final id = entry['id'] as String;
    if (!RegExp(r'^[a-z0-9]+(?:-[a-z0-9]+)*$').hasMatch(id)) {
      throw const FormatException('Invalid sample tape ID');
    }
    final fileName = '$id.wav';
    final target = File(p.join(directory.path, fileName));
    if (!await target.exists()) {
      final bytes = await rootBundle.load('$_assets/$fileName');
      final temp = File('${target.path}.tmp');
      await temp.writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        flush: true,
      );
      await temp.rename(target.path);
    }
    tracks.add(
      Track(
        slug: 'sample-$id',
        title: entry['title'] as String,
        category: 'Sample tapes',
        teacher: entry['category'] as String,
        filePath: target.path,
        durationSeconds: entry['durationSeconds'] as int,
      ),
    );
  }
  return tracks;
}
