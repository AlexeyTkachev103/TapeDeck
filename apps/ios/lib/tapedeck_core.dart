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

  TapeDeckState credit(int seconds) =>
      copyWith(totalSeconds: max(0, totalSeconds + seconds));

  TapeDeckState markPlayed(String slug) => copyWith(
    recents: [
      slug,
      ...recents.where((item) => item != slug),
    ].take(recentsMax).toList(),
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
    this.originalImportPath,
  });

  final String slug;
  final String title;
  final String category;
  final String teacher;
  final String filePath;
  final int durationSeconds;
  final String? originalImportPath;

  String get importDisplayPath =>
      originalImportPath ??
      (slug.startsWith('media/')
          ? slug.substring(6)
          : filePath.split('/').last);

  factory Track.fromImportedPath(
    String filePath, {
    String? displayPath,
    String? storagePath,
    String category = '',
  }) {
    final original = displayPath ?? filePath.split('/').last;
    final parts = original.split('/');
    final title = parts.last.replaceFirst(RegExp(r'\.[^.]+$'), '');
    return Track(
      slug: 'media/${storagePath ?? original}',
      title: title,
      category: category,
      teacher: parts.length > 2 ? parts[1] : '',
      filePath: filePath,
      durationSeconds: parseDurationSeconds(title),
      originalImportPath: original,
    );
  }

  factory Track.fromJson(Map<String, dynamic> json) => Track(
    slug: (json['slug'] ?? '').toString(),
    title: (json['title'] ?? '').toString(),
    category: (json['category'] ?? 'Imported').toString(),
    teacher: (json['teacher'] ?? '').toString(),
    filePath: (json['filePath'] ?? '').toString(),
    originalImportPath: json['originalImportPath'] is String
        ? json['originalImportPath'] as String
        : null,
    durationSeconds: json['durationSeconds'] is num
        ? max(0, (json['durationSeconds'] as num).round())
        : 0,
  );

  Map<String, dynamic> toJson() => {
    'slug': slug,
    'title': title,
    'category': category,
    'teacher': teacher,
    'filePath': filePath,
    'durationSeconds': durationSeconds,
    if (originalImportPath != null) 'originalImportPath': originalImportPath,
  };

  bool get isExample => slug.startsWith('sample-');

  Track copyWith({
    int? durationSeconds,
    String? filePath,
    String? title,
    String? category,
  }) => Track(
    slug: slug,
    title: title ?? this.title,
    category: category ?? this.category,
    teacher: teacher,
    filePath: filePath ?? this.filePath,
    durationSeconds: durationSeconds ?? this.durationSeconds,
    originalImportPath: originalImportPath,
  );
}

int parseDurationSeconds(String text) {
  var seconds = 0;
  var found = false;
  final hour = RegExp(
    r'(\d+)\s*(?:hours?|hrs?)\b',
    caseSensitive: false,
  ).firstMatch(text);
  final minute = RegExp(
    r'(\d+)\s*(?:minutes?|mins?|min)\b',
    caseSensitive: false,
  ).firstMatch(text);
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

String formatClock(Duration duration) {
  final total = max(0, duration.inSeconds);
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  final mm = hours > 0
      ? minutes.toString().padLeft(2, '0')
      : minutes.toString();
  final ss = seconds.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$minutes:$ss';
}

String formatTotal(int totalSeconds) {
  final seconds = max(0, totalSeconds);
  if (seconds > 0 && seconds < 60) return 'less than 1 minute';
  final minutes = seconds ~/ 60;
  return '$minutes ${minutes == 1 ? 'minute' : 'minutes'}';
}

int compareTracks(Track a, Track b) {
  final category = naturalCompare(a.category, b.category);
  if (category != 0) return category;
  final teacher = naturalCompare(a.teacher, b.teacher);
  if (teacher != 0) return teacher;
  return naturalCompare(a.title, b.title);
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
