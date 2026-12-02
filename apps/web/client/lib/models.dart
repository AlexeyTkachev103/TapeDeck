enum DeckTheme { dark, light }

typedef TapeDetails = ({String title, String category});
typedef TapeOverrides = ({String? title, String category});
typedef DeckPreferences = ({DeckTheme theme, Map<String, TapeOverrides> tapes});

class ListeningState {
  const ListeningState({this.seconds = 0, this.recents = const []});

  factory ListeningState.fromJson(Map<String, dynamic> json) => ListeningState(
    seconds: (json['totalSeconds'] as num).toInt(),
    recents: (json['recents'] as List).whereType<String>().toList(),
  );

  final int seconds;
  final List<String> recents;

  ListeningState played(String key, {String? legacyKey}) => ListeningState(
    seconds: seconds,
    recents: [
      key,
      ...recents.where((item) => item != key && item != legacyKey),
    ].take(3).toList(),
  );
}

class Tape {
  const Tape({
    required this.slug,
    required this.title,
    required this.category,
    required this.creator,
    required this.url,
    required this.seconds,
  });

  factory Tape.personal(String path) {
    final parts = path.split('/').skip(1).toList();
    final stem = parts.last.replaceFirst(RegExp(r'\.[^.]+$'), '');
    final category = parts.length > 1 ? parts.first : '';
    final slug = [...parts.take(parts.length - 1), stem]
        .join('/')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    int units(String unit) =>
        int.tryParse(
          RegExp(
                '(\\d+)\\s*(?:$unit)\\b',
                caseSensitive: false,
              ).firstMatch(stem)?[1] ??
              '',
        ) ??
        0;
    return Tape(
      slug: slug.isEmpty ? 'track' : slug,
      title: stem,
      category: category,
      creator: parts.length > 2 ? parts[1] : '',
      url: Uri(pathSegments: path.split('/')),
      seconds: units('hours?|hrs?') * 3600 + units('minutes?|mins?') * 60,
    );
  }

  factory Tape.example(Map<String, dynamic> json) => Tape(
    slug: 'sample-${json['id']}',
    title: json['title'] as String,
    category: json['category'] as String,
    creator: '',
    url: Uri(pathSegments: ['samples', '${json['id']}.wav']),
    seconds: (json['durationSeconds'] as num).toInt(),
  );

  final String slug, title, category, creator;
  final Uri url;
  final int seconds;

  String get path => url.pathSegments.join('/');
  bool get isExample => url.pathSegments.first == 'samples';

  Tape withDetails(TapeOverrides details) => Tape(
    slug: slug,
    title: details.title ?? title,
    category: details.category,
    creator: creator,
    url: url,
    seconds: seconds,
  );

  // Paths distinguish files whose historical display slugs collide.
  String get recentKey => url.toString();

  String get subtitle =>
      [category, creator].where((part) => part.isNotEmpty).join(' · ');
}

String formatTotal(int seconds) {
  if (seconds > 0 && seconds < 60) return 'less than 1 minute';
  final minutes = seconds ~/ 60;
  return '$minutes ${minutes == 1 ? 'minute' : 'minutes'}';
}

String formatClock(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds ~/ 60) % 60;
  final s = (seconds % 60).toString().padLeft(2, '0');
  return h == 0 ? '$m:$s' : '$h:${m.toString().padLeft(2, '0')}:$s';
}

int compareTapes(Tape left, Tape right) {
  for (final (a, b) in [
    (left.category, right.category),
    (left.creator, right.creator),
    (left.title, right.title),
  ]) {
    final tokens = RegExp(r'\d+|\D+');
    final x = tokens
        .allMatches(a.toLowerCase())
        .map((part) => part[0]!)
        .toList();
    final y = tokens
        .allMatches(b.toLowerCase())
        .map((part) => part[0]!)
        .toList();
    for (var i = 0; i < x.length && i < y.length; i++) {
      final xNumber = int.tryParse(x[i]);
      final yNumber = int.tryParse(y[i]);
      final comparison = xNumber != null && yNumber != null
          ? xNumber.compareTo(yNumber)
          : x[i].compareTo(y[i]);
      if (comparison != 0) return comparison;
    }
    final comparison = x.length.compareTo(y.length);
    if (comparison != 0) return comparison;
  }
  return 0;
}
