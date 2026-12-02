import 'dart:math';

const recentsMax = 3;

class TapeDeckState {
  const TapeDeckState({required this.totalSeconds, required this.recents});

  final int totalSeconds;
  final List<String> recents;

  factory TapeDeckState.fromJson(Map<String, dynamic> json) {
    final total = json['totalSeconds'];
    final recentsJson = json['recents'];
    return TapeDeckState(
      totalSeconds: total is num && total.isFinite ? max(0, total.round()) : 0,
      recents: recentsJson is List
          ? recentsJson.whereType<String>().take(recentsMax).toList()
          : const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'totalSeconds': totalSeconds,
        'recents': recents,
      };

  TapeDeckState copyWith({int? totalSeconds, List<String>? recents}) =>
      TapeDeckState(
        totalSeconds: max(0, totalSeconds ?? this.totalSeconds),
        recents: (recents ?? this.recents).take(recentsMax).toList(),
      );

  TapeDeckState credit(int seconds) => copyWith(
        totalSeconds: max(0, totalSeconds + seconds),
      );

  TapeDeckState markPlayed(String slug) => copyWith(
        recents: [slug, ...recents.where((item) => item != slug)].take(recentsMax).toList(),
      );
}

class Quote {
  const Quote({required this.text, required this.author});

  final String text;
  final String author;

  factory Quote.fromJson(Map<String, dynamic> json) => Quote(
        text: (json['text'] ?? '').toString(),
        author: (json['author'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => {'text': text, 'author': author};
}

class Track {
  const Track({
    required this.slug,
    required this.title,
    required this.category,
    required this.teacher,
    required this.filePath,
    required this.durationSeconds,
  });

  final String slug;
  final String title;
  final String category;
  final String teacher;
  final String filePath;
  final int durationSeconds;

  factory Track.fromImportedPath(String filePath, {String? displayPath}) {
    final hasDisplayPath = displayPath != null && displayPath.trim().isNotEmpty;
    final parsePath = hasDisplayPath ? displayPath : filePath.split(RegExp(r'[/\\]+')).last;
    final parsed = _parsePath(parsePath);
    final uniqueSlug = makeSlug('${parsed.relForSlug}-${filePath.hashCode.abs()}');
    return Track(
      slug: uniqueSlug,
      title: cleanTitle(parsed.stem, parsed.category),
      category: hasDisplayPath && parsed.category.isNotEmpty ? parsed.category : 'Imported',
      teacher: hasDisplayPath ? parsed.teacher : '',
      filePath: filePath,
      durationSeconds: parseDurationSeconds(parsed.stem),
    );
  }

  factory Track.fromJson(Map<String, dynamic> json) => Track(
        slug: (json['slug'] ?? '').toString(),
        title: (json['title'] ?? '').toString(),
        category: (json['category'] ?? 'Imported').toString(),
        teacher: (json['teacher'] ?? '').toString(),
        filePath: (json['filePath'] ?? '').toString(),
        durationSeconds: json['durationSeconds'] is num ? max(0, (json['durationSeconds'] as num).round()) : 0,
      );

  Map<String, dynamic> toJson() => {
        'slug': slug,
        'title': title,
        'category': category,
        'teacher': teacher,
        'filePath': filePath,
        'durationSeconds': durationSeconds,
      };

  Track copyWith({int? durationSeconds, String? filePath}) => Track(
        slug: slug,
        title: title,
        category: category,
        teacher: teacher,
        filePath: filePath ?? this.filePath,
        durationSeconds: durationSeconds ?? this.durationSeconds,
      );
}

class _ParsedPath {
  const _ParsedPath({required this.stem, required this.category, required this.teacher, required this.relForSlug});

  final String stem;
  final String category;
  final String teacher;
  final String relForSlug;
}

_ParsedPath _parsePath(String path) {
  final parts = path.split(RegExp(r'[/\\]+')).where((part) => part.isNotEmpty).toList();
  final mediaIndex = parts.indexWhere((part) => part.toLowerCase() == 'media');
  final rest = mediaIndex >= 0 ? parts.skip(mediaIndex + 1).toList() : parts;
  final fileName = rest.isEmpty ? path : rest.last;
  final stem = fileName.replaceFirst(RegExp(r'\.[^.]+$'), '');
  final category = rest.length > 2 ? rest[rest.length - 3] : '';
  final teacher = rest.length > 1 ? rest[rest.length - 2] : '';
  final relForSlug = rest.length > 1 ? [...rest.take(rest.length - 1), stem].join('/') : stem;
  return _ParsedPath(stem: stem, category: category, teacher: teacher, relForSlug: relForSlug);
}

String makeSlug(String value) {
  final slug = value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '');
  return slug.isEmpty ? 'track' : slug;
}

String cleanTitle(String stem, String category) {
  var title = stem;
  for (final prefix in ['guided ', 'semi-guided ', 'semiguided ', 'semi guided ']) {
    if (title.toLowerCase().startsWith(prefix)) {
      title = title.substring(prefix.length);
      break;
    }
  }
  if (category.isNotEmpty && title.toLowerCase().startsWith('${category.toLowerCase()} ')) {
    title = title.substring(category.length + 1);
  }
  return title.trim().isEmpty ? stem : title.trim();
}

int parseDurationSeconds(String text) {
  var seconds = 0;
  var found = false;
  final hour = RegExp(r'(\d+)\s*(?:hours?|hrs?)\b', caseSensitive: false).firstMatch(text);
  final minute = RegExp(r'(\d+)\s*(?:minutes?|mins?|min)\b', caseSensitive: false).firstMatch(text);
  if (hour != null) {
    seconds += int.parse(hour.group(1)!) * 3600;
    found = true;
  }
  if (minute != null) {
    seconds += int.parse(minute.group(1)!) * 60;
    found = true;
  }
  return found ? seconds : 0;
}

String folderImportDisplayPath(String rootName, String relativePath) {
  final cleanRoot = rootName.trim().isEmpty ? 'media' : rootName.trim();
  final cleanRelative = relativePath.split(RegExp(r'[/\\]+')).where((part) => part.isNotEmpty).join('/');
  return cleanRoot.toLowerCase() == 'media' ? 'media/$cleanRelative' : '$cleanRoot/$cleanRelative';
}

String formatClock(Duration duration) {
  final total = max(0, duration.inSeconds);
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  final mm = hours > 0 ? minutes.toString().padLeft(2, '0') : minutes.toString();
  final ss = seconds.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$minutes:$ss';
}

String formatTotal(int totalSeconds) {
  final seconds = max(0, totalSeconds);
  if (seconds > 0 && seconds < 60) return 'less than 1 minute';
  final minutes = seconds ~/ 60;
  return '$minutes ${minutes == 1 ? 'minute' : 'minutes'}';
}

int naturalCompare(String a, String b) {
  final left = _naturalKey(a);
  final right = _naturalKey(b);
  final length = max(left.length, right.length);
  for (var i = 0; i < length; i++) {
    if (i >= left.length) return -1;
    if (i >= right.length) return 1;
    final x = left[i];
    final y = right[i];
    if (x is int && y is int) {
      final cmp = x.compareTo(y);
      if (cmp != 0) return cmp;
    } else {
      final cmp = x.toString().compareTo(y.toString());
      if (cmp != 0) return cmp;
    }
  }
  return 0;
}

List<Object> _naturalKey(String value) {
  final out = <Object>[];
  for (final match in RegExp(r'(\d+)|([^\d]+)').allMatches(value)) {
    final token = match.group(0)!;
    final number = int.tryParse(token);
    out.add(number ?? token.toLowerCase());
  }
  return out;
}
