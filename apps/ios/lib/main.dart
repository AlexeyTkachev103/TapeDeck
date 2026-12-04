import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_media.dart';
import 'sample_tapes.dart';
import 'settings.dart';
import 'tapedeck_core.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const TapeDeckApp());
}

class TapeDeckApp extends StatefulWidget {
  const TapeDeckApp({super.key, this.home});

  final Widget? home;

  @override
  State<TapeDeckApp> createState() => _TapeDeckAppState();
}

class _TapeDeckAppState extends State<TapeDeckApp> {
  static const _themeKey = 'tapedeck_theme_v1';
  var _theme = ThemeMode.dark;

  @override
  void initState() {
    super.initState();
    if (widget.home == null) unawaited(_loadTheme());
  }

  Future<void> _loadTheme() async {
    final prefs = await SharedPreferences.getInstance();
    final theme = prefs.getString(_themeKey) == 'light'
        ? ThemeMode.light
        : ThemeMode.dark;
    if (mounted) setState(() => _theme = theme);
  }

  Future<void> _changeTheme(ThemeMode theme) async {
    if (widget.home == null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_themeKey, theme.name);
    }
    if (mounted) setState(() => _theme = theme);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'TapeDeck',
    debugShowCheckedModeBanner: false,
    themeMode: _theme,
    theme: ThemeData(
      scaffoldBackgroundColor: Colors.white,
      colorScheme: const ColorScheme.light(
        primary: Colors.black,
        onPrimary: Colors.white,
        surface: Colors.white,
        onSurfaceVariant: Color(0xff565656),
      ),
    ),
    darkTheme: ThemeData(
      scaffoldBackgroundColor: Colors.black,
      colorScheme: const ColorScheme.dark(
        primary: Colors.white,
        onPrimary: Colors.black,
        surface: Colors.black,
        onSurfaceVariant: Color(0xffa0a0a0),
      ),
    ),
    home: widget.home ?? const TapeDeckHomePage(),
  );
}

class TapeDeckPlayerState {
  const TapeDeckPlayerState({required this.playing, required this.completed});

  final bool playing;
  final bool completed;
}

abstract class TapeDeckAudioController {
  Stream<Duration> get positionStream;
  Stream<Duration?> get durationStream;
  Stream<TapeDeckPlayerState> get playerStateStream;
  TapeDeckPlayerState get playerState;
  bool get playing;
  Future<void> open(String filePath);
  Future<void> stop();
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> dispose();
}

class JustAudioTapeDeckController implements TapeDeckAudioController {
  JustAudioTapeDeckController([AudioPlayer? player])
    : _player = player ?? AudioPlayer();

  final AudioPlayer _player;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<Duration?> get durationStream => _player.durationStream;

  @override
  Stream<TapeDeckPlayerState> get playerStateStream =>
      _player.playerStateStream.map(_mapPlayerState);

  @override
  TapeDeckPlayerState get playerState => _mapPlayerState(_player.playerState);

  @override
  bool get playing => _player.playing;

  @override
  Future<void> open(String filePath) async {
    await _player.setFilePath(filePath);
    await _player.play();
  }

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> dispose() => _player.dispose();

  static TapeDeckPlayerState _mapPlayerState(PlayerState state) =>
      TapeDeckPlayerState(
        playing: state.playing,
        completed: state.processingState == ProcessingState.completed,
      );
}

class TapeDeckHomePage extends StatefulWidget {
  const TapeDeckHomePage({
    super.key,
    this.importer,
    this.sampleLoader,
    this.audioController,
    this.initialTracks,
    this.initialState,
    this.initialQuotes,
    this.loadPersistedData = true,
    this.persistState = true,
    this.requireExistingFiles = true,
    this.media = const TapeMedia(),
    this.quoteFiles = platformQuoteFiles,
  });

  const TapeDeckHomePage.test({
    Key? key,
    List<Track> initialTracks = const [],
    TapeDeckState initialState = const TapeDeckState(
      totalSeconds: 0,
      recents: [],
    ),
    List<Quote> initialQuotes = const [],
    TapeDeckImporter? importer,
    Future<List<Track>> Function()? sampleLoader,
    TapeDeckAudioController? audioController,
    TapeMedia media = const TapeMedia(),
    QuoteFiles quoteFiles = platformQuoteFiles,
  }) : this(
         key: key,
         importer: importer,
         sampleLoader: sampleLoader,
         audioController: audioController,
         initialTracks: initialTracks,
         initialState: initialState,
         initialQuotes: initialQuotes,
         loadPersistedData: false,
         persistState: false,
         requireExistingFiles: false,
         media: media,
         quoteFiles: quoteFiles,
       );

  final TapeDeckImporter? importer;
  final Future<List<Track>> Function()? sampleLoader;
  final TapeDeckAudioController? audioController;
  final List<Track>? initialTracks;
  final TapeDeckState? initialState;
  final List<Quote>? initialQuotes;
  final bool loadPersistedData;
  final bool persistState;
  final bool requireExistingFiles;
  final TapeMedia media;
  final QuoteFiles quoteFiles;

  @override
  State<TapeDeckHomePage> createState() => _TapeDeckHomePageState();
}

class _TapeDeckHomePageState extends State<TapeDeckHomePage> {
  static const _stateKey = 'tapedeck_state_v1';
  static const _tracksKey = 'tapedeck_imported_tracks_v1';
  static const _quotesKey = 'tapedeck_quotes_v1';

  late final TapeDeckImporter _importer;
  late final TapeDeckAudioController _audio;
  TapeDeckState _state = const TapeDeckState(totalSeconds: 0, recents: []);
  List<Track> _tracks = const [];
  List<Quote> _quotes = const [];
  Track? _current;
  bool _ready = false;
  bool _addingSamples = false;
  bool _settingsOpen = false;
  bool _completionPending = false;
  bool _completionCredited = false;
  MaterialPageRoute<void>? _playerRoute;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration? _scrubPreview;

  @override
  void initState() {
    super.initState();
    _importer = widget.importer ?? PlatformTapeDeckImporter();
    _audio = widget.audioController ?? JustAudioTapeDeckController();
    if (widget.loadPersistedData) {
      _loadAppData();
    } else {
      _tracks = [...?widget.initialTracks]..sort(compareTracks);
      _state =
          widget.initialState ??
          const TapeDeckState(totalSeconds: 0, recents: []);
      _quotes = widget.initialQuotes ?? const [];
      _ready = true;
    }
    _audio.positionStream.listen((position) {
      if (mounted) setState(() => _position = position);
    });
    _audio.durationStream.listen((duration) {
      if (mounted) setState(() => _duration = duration ?? Duration.zero);
    });
    _audio.playerStateStream.listen((state) {
      if (state.completed) {
        _handleCompleted();
      }
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_audio.dispose());
    super.dispose();
  }

  Future<void> _loadAppData() async {
    final quoteRaw = await rootBundle.loadString('assets/data/quotes.json');
    final bundledQuotes = (jsonDecode(quoteRaw) as List<dynamic>)
        .whereType<Map<String, dynamic>>()
        .map(Quote.fromJson)
        .where((quote) => quote.text.isNotEmpty)
        .toList();

    final prefs = await SharedPreferences.getInstance();
    final savedQuotes = prefs.getString(_quotesKey);
    final quotes = savedQuotes == null
        ? bundledQuotes
        : (jsonDecode(savedQuotes) as List<dynamic>)
              .whereType<Map<String, dynamic>>()
              .map(Quote.fromJson)
              .where((quote) => quote.text.isNotEmpty)
              .toList();
    final savedState = prefs.getString(_stateKey);
    TapeDeckState state;
    if (savedState != null) {
      state = TapeDeckState.fromJson(
        jsonDecode(savedState) as Map<String, dynamic>,
      );
    } else {
      final initialRaw = await rootBundle.loadString(
        'assets/data/initial_state.json',
      );
      state = TapeDeckState.fromJson(
        jsonDecode(initialRaw) as Map<String, dynamic>,
      );
      await prefs.setString(_stateKey, jsonEncode(state.toJson()));
    }

    final savedTracks = prefs.getString(_tracksKey);
    final docs = savedTracks == null ? null : await widget.media.documents();
    final tracks = [
      if (savedTracks != null && docs != null)
        for (final item
            in (jsonDecode(savedTracks) as List)
                .whereType<Map<String, dynamic>>())
          if (TapeMedia.resolveStoredTrack(docs, Track.fromJson(item))
              case final track?)
            if (track.slug.isNotEmpty) track,
    ]..sort(compareTracks);

    if (!mounted) return;
    setState(() {
      _tracks = tracks;
      _quotes = quotes;
      _state = state;
      _ready = true;
    });
  }

  Future<void> _saveState() async {
    if (!widget.persistState) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_stateKey, jsonEncode(_state.toJson()));
  }

  Future<void> _saveTracks() async {
    if (!widget.persistState) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _tracksKey,
      jsonEncode(_tracks.map((track) => track.toJson()).toList()),
    );
  }

  Future<void> _saveQuotes() async {
    if (!widget.persistState) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _quotesKey,
      jsonEncode(_quotes.map((quote) => quote.toJson()).toList()),
    );
  }

  Future<void> _addTracks(List<Track> imported) async {
    if (!mounted || imported.isEmpty) return;
    final existing = _tracks.map((track) => track.slug).toSet();
    setState(
      () => _tracks = [
        ..._tracks,
        for (final track in imported)
          if (existing.add(track.slug)) track,
      ]..sort(compareTracks),
    );
    await _saveTracks();
  }

  Future<void> _removeTrack(Track track) async {
    if (track.slug == _current?.slug) {
      _completionCredited = true;
      await _audio.stop();
      if (!mounted) return;
      setState(() => _current = null);
    }
    await widget.media.remove(track);
    if (!mounted) return;
    setState(() {
      _tracks = _tracks.where((item) => item.slug != track.slug).toList();
      _state = _state.copyWith(
        recents: _state.recents.where((slug) => slug != track.slug).toList(),
      );
    });
    await _saveTracks();
    await _saveState();
  }

  Future<void> _openSettings() async {
    _settingsOpen = true;
    final app = context.findAncestorStateOfType<_TapeDeckAppState>();
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => SettingsPage(
            tracks: _tracks,
            quotes: _quotes,
            totalSeconds: _state.totalSeconds,
            importer: _importer,
            media: widget.media,
            quoteFiles: widget.quoteFiles,
            onThemeChanged: (theme) async => app?._changeTheme(theme),
            onTotalChanged: (total) async {
              setState(() => _state = _state.copyWith(totalSeconds: total));
              await _saveState();
            },
            onQuotesChanged: (quotes) async {
              setState(() => _quotes = quotes);
              await _saveQuotes();
            },
            onTracksAdded: _addTracks,
            onTrackEdited: (edited) async {
              setState(() {
                _tracks =
                    _tracks
                        .map(
                          (track) => track.slug == edited.slug ? edited : track,
                        )
                        .toList()
                      ..sort(compareTracks);
                if (_current?.slug == edited.slug) _current = edited;
              });
              await _saveTracks();
            },
            onTrackRemoved: _removeTrack,
          ),
        ),
      );
    } finally {
      _settingsOpen = false;
    }
    if (mounted && _completionPending) {
      _completionPending = false;
      _showCompletionPage();
    }
  }

  Future<void> _importSampleTapes() async {
    setState(() => _addingSamples = true);
    try {
      final loader = widget.sampleLoader;
      final tracks = loader == null
          ? await loadSampleTracks(await widget.media.documents())
          : await loader();
      if (mounted) await _addTracks(tracks);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not add the sample tapes.')),
        );
      }
    } finally {
      if (mounted) setState(() => _addingSamples = false);
    }
  }

  void _dismissCompletionFlow() {
    Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.isFirst);
  }

  Future<void> _openTrack(Track track) async {
    if (widget.requireExistingFiles && !File(track.filePath).existsSync()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('File not found. Re-import this audio.'),
          ),
        );
      }
      return;
    }
    await _audio.stop();
    setState(() {
      _current = track;
      _completionCredited = false;
      _position = Duration.zero;
      _duration = Duration(seconds: track.durationSeconds);
      _state = _state.markPlayed(track.slug);
    });
    await _saveState();
    if (mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      _showPlayer();
    }
    await _audio.open(track.filePath);
  }

  Future<void> _togglePlayback() async {
    if (_audio.playing) {
      await _audio.pause();
    } else {
      if (_duration > Duration.zero &&
          _position >= _duration - const Duration(milliseconds: 500)) {
        await _audio.seek(Duration.zero);
      }
      await _audio.play();
    }
  }

  Future<void> _handleCompleted() async {
    final track = _current;
    if (track == null || _completionCredited) return;
    _completionCredited = true;
    final seconds = _duration.inSeconds > 0
        ? _duration.inSeconds
        : track.durationSeconds;
    setState(() => _state = _state.credit(seconds));
    await _saveState();
    if (!mounted) return;
    if (_settingsOpen) {
      _completionPending = true;
      return;
    }
    final playerRoute = _playerRoute;
    if (playerRoute != null && playerRoute.isCurrent) {
      Navigator.of(context, rootNavigator: true).pop();
      await playerRoute.completed;
    }
    if (mounted) _showCompletionPage();
  }

  void _showPlayer() {
    if (_playerRoute != null || _current == null) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (context) {
        final track = _current;
        final colors = Theme.of(context).colorScheme;
        return Scaffold(
          backgroundColor: colors.surface,
          body: SafeArea(
            child: Stack(
              children: [
                Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 72, 24, 72),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            [track?.category, track?.teacher]
                                .whereType<String>()
                                .where((v) => v.isNotEmpty)
                                .join(' · ')
                                .toUpperCase(),
                            style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontSize: 12,
                              letterSpacing: 2.0,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            track?.title ?? '',
                            style: const TextStyle(
                              fontSize: 23,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 28),
                          StreamBuilder<Duration>(
                            stream: _audio.positionStream,
                            initialData: _position,
                            builder: (context, positionSnapshot) {
                              return StreamBuilder<Duration?>(
                                stream: _audio.durationStream,
                                initialData: _duration,
                                builder: (context, durationSnapshot) {
                                  final livePosition =
                                      positionSnapshot.data ?? Duration.zero;
                                  final duration =
                                      durationSnapshot.data ?? _duration;
                                  final displayDuration =
                                      duration.inMilliseconds > 0
                                      ? duration
                                      : Duration(
                                          seconds: track?.durationSeconds ?? 0,
                                        );
                                  final displayPosition =
                                      _scrubPreview ?? livePosition;
                                  final maxMs = max(
                                    1,
                                    displayDuration.inMilliseconds,
                                  ).toDouble();
                                  final posMs = min(
                                    displayPosition.inMilliseconds.toDouble(),
                                    maxMs,
                                  );
                                  return Row(
                                    children: [
                                      SizedBox(
                                        width: 48,
                                        child: Text(
                                          formatClock(displayPosition),
                                          style: _monoSmall(context),
                                        ),
                                      ),
                                      Expanded(
                                        child: Slider(
                                          value: posMs,
                                          min: 0,
                                          max: maxMs,
                                          activeColor: colors.primary,
                                          inactiveColor: colors.outlineVariant,
                                          onChanged: (value) {
                                            setState(
                                              () => _scrubPreview = Duration(
                                                milliseconds: value.round(),
                                              ),
                                            );
                                          },
                                          onChangeEnd: (value) async {
                                            final target = Duration(
                                              milliseconds: value.round(),
                                            );
                                            setState(() {
                                              _position = target;
                                              _scrubPreview = null;
                                            });
                                            await _audio.seek(target);
                                          },
                                        ),
                                      ),
                                      SizedBox(
                                        width: 48,
                                        child: Text(
                                          formatClock(displayDuration),
                                          textAlign: TextAlign.right,
                                          style: _monoSmall(context),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              );
                            },
                          ),
                          const SizedBox(height: 24),
                          Center(
                            child: StreamBuilder<TapeDeckPlayerState>(
                              stream: _audio.playerStateStream,
                              initialData: _audio.playerState,
                              builder: (context, snapshot) {
                                final playerState = snapshot.data;
                                final isPlaying =
                                    playerState?.playing == true &&
                                    playerState?.completed != true;
                                return _CenteredPlayerButton(
                                  isPlaying: isPlaying,
                                  onPressed: _togglePlayback,
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.topRight,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 18, right: 18),
                    child: IconButton(
                      tooltip: 'Close player',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(Icons.close, color: colors.onSurfaceVariant),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    setState(() => _playerRoute = route);
    unawaited(
      navigator.push(route).whenComplete(() {
        if (mounted) setState(() => _playerRoute = null);
      }),
    );
  }

  void _showCompletionPage() {
    final quote = _quotes.isEmpty
        ? null
        : _quotes[Random().nextInt(_quotes.length)];
    unawaited(
      Navigator.of(context, rootNavigator: true).push<void>(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (context) {
            final colors = Theme.of(context).colorScheme;
            return Scaffold(
              backgroundColor: colors.surface,
              body: SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(28),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'SESSION COMPLETE',
                            style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontSize: 12,
                              letterSpacing: 2.5,
                            ),
                          ),
                          if (quote != null) ...[
                            const SizedBox(height: 28),
                            Text(
                              quote.text,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 25,
                                height: 1.42,
                              ),
                            ),
                            if (quote.author.isNotEmpty) ...[
                              const SizedBox(height: 18),
                              Text(
                                quote.author,
                                style: TextStyle(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                          const SizedBox(height: 44),
                          Text(
                            formatTotal(_state.totalSeconds),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 18,
                            ),
                          ),
                          const SizedBox(height: 38),
                          FilledButton(
                            onPressed: _dismissCompletionFlow,
                            child: const Text('Done'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bySlug = {for (final track in _tracks) track.slug: track};
    final recentTracks = _state.recents
        .map((slug) => bySlug[slug])
        .whereType<Track>()
        .toList();
    final categories = <String, Map<String, List<Track>>>{};
    for (final track in _tracks) {
      categories
          .putIfAbsent(track.category, () => <String, List<Track>>{})
          .putIfAbsent(track.teacher, () => <Track>[])
          .add(track);
    }

    return Scaffold(
      bottomNavigationBar: _NowPlayingBar(
        track: _current,
        playerStateStream: _audio.playerStateStream,
        initialState: _audio.playerState,
        hidden: _playerRoute != null,
        onTap: _showPlayer,
      ),
      body: SafeArea(
        child: !_ready
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.fromLTRB(20, 42, 20, 120),
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      onPressed: _addingSamples ? null : _openSettings,
                      child: const Text('Settings'),
                    ),
                  ),
                  Text(
                    formatTotal(_state.totalSeconds),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 26,
                    ),
                  ),
                  const SizedBox(height: 22),
                  TextButton(
                    onPressed: _addingSamples ? null : _importSampleTapes,
                    child: Text(
                      _addingSamples
                          ? 'Adding sample tapes…'
                          : 'Try sample tapes',
                    ),
                  ),
                  const SizedBox(height: 28),
                  if (recentTracks.isNotEmpty) ...[
                    const _SectionHeader(label: 'Recently played'),
                    ...recentTracks.map(
                      (track) => _TrackTile(
                        track: track,
                        onTap: () => _openTrack(track),
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                  if (_tracks.isEmpty)
                    const _EmptyLibrary()
                  else
                    ...categories.entries.expand((category) {
                      final teacherMap = category.value;
                      final count = teacherMap.values.fold<int>(
                        0,
                        (sum, list) => sum + list.length,
                      );
                      final teachers = teacherMap.keys.toList()
                        ..sort(naturalCompare);
                      return [
                        _SectionHeader(
                          label: category.key.isEmpty ? 'Other' : category.key,
                          trailing: '$count tapes',
                        ),
                        for (final teacher in teachers) ...[
                          if (teacher.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: 18,
                                bottom: 4,
                              ),
                              child: Text(
                                teacher,
                                style: TextStyle(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                  fontSize: 12,
                                  letterSpacing: 0.8,
                                ),
                              ),
                            ),
                          ...teacherMap[teacher]!.map(
                            (track) => _TrackTile(
                              track: track,
                              onTap: () => _openTrack(track),
                            ),
                          ),
                        ],
                      ];
                    }),
                ],
              ),
      ),
    );
  }
}

class _NowPlayingBar extends StatelessWidget {
  const _NowPlayingBar({
    required this.track,
    required this.playerStateStream,
    required this.initialState,
    required this.hidden,
    required this.onTap,
  });

  final Track? track;
  final Stream<TapeDeckPlayerState> playerStateStream;
  final TapeDeckPlayerState initialState;
  final bool hidden;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final activeTrack = track;
    final colors = Theme.of(context).colorScheme;
    if (activeTrack == null || hidden) return const SizedBox.shrink();
    return StreamBuilder<TapeDeckPlayerState>(
      stream: playerStateStream,
      initialData: initialState,
      builder: (context, snapshot) {
        final state = snapshot.data;
        if (state?.playing != true || state?.completed == true) {
          return const SizedBox.shrink();
        }
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: onTap,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 11,
                ),
                decoration: BoxDecoration(
                  color: colors.surfaceContainer,
                  border: Border.all(color: colors.outlineVariant),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    Icon(Icons.pause, size: 18, color: colors.onSurfaceVariant),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        activeTrack.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Open player',
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CenteredPlayerButton extends StatelessWidget {
  const _CenteredPlayerButton({
    required this.isPlaying,
    required this.onPressed,
  });

  final bool isPlaying;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.primary,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox.square(
          dimension: 72,
          child: Center(
            child: Icon(
              isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: colors.onPrimary,
              size: 38,
            ),
          ),
        ),
      ),
    );
  }
}

TextStyle _monoSmall(BuildContext context) => TextStyle(
  fontFamily: 'monospace',
  color: Theme.of(context).colorScheme.onSurfaceVariant,
  fontSize: 13,
);

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        'No tapes found. Go to Settings → Your media to add audio.',
        style: TextStyle(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          height: 1.35,
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label, this.trailing});

  final String label;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(top: 20, bottom: 8),
      padding: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label.toUpperCase(),
              style: TextStyle(
                color: colors.onSurfaceVariant,
                fontSize: 12,
                letterSpacing: 2.2,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            Text(
              trailing!,
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }
}

class _TrackTile extends StatelessWidget {
  const _TrackTile({required this.track, required this.onTap});

  final Track track;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = track.durationSeconds > 0
        ? formatClock(Duration(seconds: track.durationSeconds))
        : '—';
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15),
              ),
            ),
            const SizedBox(width: 10),
            Text(duration, style: _monoSmall(context)),
            const SizedBox(width: 14),
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                border: Border.all(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.play_arrow, size: 16),
            ),
          ],
        ),
      ),
    );
  }
}
