import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sample_tapes.dart';
import 'tapedeck_core.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const TapeDeckApp());
}

class TapeDeckApp extends StatelessWidget {
  const TapeDeckApp({super.key, this.home});

  final Widget? home;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TapeDeck',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(primary: Colors.white),
        useMaterial3: true,
      ),
      home: home ?? const TapeDeckHomePage(),
    );
  }
}

class ImportedAudioSource {
  const ImportedAudioSource({
    required this.sourcePath,
    required this.displayPath,
  });

  final String sourcePath;
  final String displayPath;
}

abstract class TapeDeckImporter {
  Future<List<ImportedAudioSource>> importFiles();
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

class PlatformTapeDeckImporter implements TapeDeckImporter {
  const PlatformTapeDeckImporter();

  @override
  Future<List<ImportedAudioSource>> importFiles() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: const [
        'mp3',
        'm4a',
        'aac',
        'wav',
        'flac',
        'ogg',
        'opus',
      ],
    );
    if (result == null || result.files.isEmpty) return const [];
    return result.files
        .map((picked) {
          final sourcePath = picked.path;
          if (sourcePath == null || sourcePath.isEmpty) return null;
          final originalName = picked.name.trim().isEmpty
              ? p.basename(sourcePath)
              : picked.name;
          return ImportedAudioSource(
            sourcePath: sourcePath,
            displayPath: originalName,
          );
        })
        .whereType<ImportedAudioSource>()
        .toList();
  }
}

bool _isAudioPath(String filePath) => RegExp(
  r'\.(mp3|m4a|aac|wav|flac|ogg|opus)$',
  caseSensitive: false,
).hasMatch(filePath);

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
  bool _importing = false;
  bool _addingSamples = false;
  bool _completionCredited = false;
  bool _playerSheetVisible = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration? _scrubPreview;
  List<Track> _pendingImports = const [];
  final Map<String, TextEditingController> _pendingImportMinutes = {};

  @override
  void initState() {
    super.initState();
    _importer = widget.importer ?? PlatformTapeDeckImporter();
    _audio = widget.audioController ?? JustAudioTapeDeckController();
    if (widget.loadPersistedData) {
      _loadAppData();
    } else {
      _tracks = [...?widget.initialTracks]..sort(_trackCompare);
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
    for (final controller in _pendingImportMinutes.values) {
      controller.dispose();
    }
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
    final tracks =
        savedTracks == null
              ? <Track>[]
              : (jsonDecode(savedTracks) as List<dynamic>)
                    .whereType<Map<String, dynamic>>()
                    .map(Track.fromJson)
                    .where(
                      (track) =>
                          track.slug.isNotEmpty &&
                          track.filePath.isNotEmpty &&
                          File(track.filePath).existsSync(),
                    )
                    .toList()
          ..sort(_trackCompare);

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

  Future<void> _mergeImportedTracks(List<Track> imported) async {
    if (imported.isEmpty) return;
    final byPath = {for (final track in _tracks) track.filePath: track};
    final knownKeys = _tracks.map(_trackDuplicateKey).toSet();
    var added = 0;
    var skipped = 0;
    for (final track in imported) {
      final key = _trackDuplicateKey(track);
      if (knownKeys.contains(key)) {
        skipped += 1;
        continue;
      }
      knownKeys.add(key);
      byPath[track.filePath] = track;
      added += 1;
    }
    if (added > 0) {
      final updated = byPath.values.toList()..sort(_trackCompare);
      setState(() => _tracks = updated);
      await _saveTracks();
    }
    if (mounted) {
      final message = switch ((added, skipped)) {
        (0, > 0) => 'Skipped $skipped duplicate audio file(s).',
        (> 0, > 0) =>
          'Imported $added audio file(s), skipped $skipped duplicate(s).',
        _ => 'Imported $added audio file(s).',
      };
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _importAudio() async {
    await _runImport(_importer.importFiles);
  }

  Future<void> _importSampleTapes() async {
    setState(() => _addingSamples = true);
    try {
      final loader = widget.sampleLoader;
      final tracks = loader == null
          ? await loadSampleTracks(await getApplicationDocumentsDirectory())
          : await loader();
      if (mounted) await _mergeImportedTracks(tracks);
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

  Future<void> _runImport(
    Future<List<ImportedAudioSource>> Function() pickSources,
  ) async {
    setState(() => _importing = true);
    try {
      final sources = await pickSources();
      final imported = await _tracksFromImportedSources(sources);
      if (sources.isNotEmpty && imported.isEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No supported audio files found. Use MP3, M4A, AAC, WAV, FLAC, OGG, or OPUS.',
            ),
          ),
        );
      } else if (sources.isEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No audio files selected. Select audio files, then tap Open.',
            ),
          ),
        );
      } else if (mounted) {
        _preparePendingImports(imported);
      }
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Import failed: ${error.message ?? error.code}'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _preparePendingImports(List<Track> imported) {
    for (final controller in _pendingImportMinutes.values) {
      controller.dispose();
    }
    _pendingImportMinutes.clear();
    for (final track in imported) {
      _pendingImportMinutes[track.slug] = TextEditingController(
        text: track.durationSeconds > 0
            ? (track.durationSeconds ~/ 60).toString()
            : '',
      );
    }
    setState(() => _pendingImports = imported);
  }

  Future<void> _savePendingImports() async {
    final updated = <Track>[];
    for (final track in _pendingImports) {
      final controller = _pendingImportMinutes[track.slug];
      final minutes = int.tryParse(controller?.text.trim() ?? '') ?? 0;
      updated.add(track.copyWith(durationSeconds: max(0, minutes) * 60));
    }
    for (final controller in _pendingImportMinutes.values) {
      controller.dispose();
    }
    _pendingImportMinutes.clear();
    setState(() => _pendingImports = const []);
    await _mergeImportedTracks(updated);
  }

  Future<void> _editMindfulnessTime() async {
    final controller = TextEditingController(
      text: (_state.totalSeconds ~/ 60).toString(),
    );
    final minutes = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: Colors.black,
        title: const Text('Edit mindfulness time'),
        content: TextFormField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Total minutes'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.of(
              context,
            ).pop(max(0, int.tryParse(controller.text.trim()) ?? 0)),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (minutes == null) return;
    setState(() => _state = _state.copyWith(totalSeconds: minutes * 60));
    await _saveState();
  }

  void _dismissCompletionFlow() {
    Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.isFirst);
  }

  Future<void> _editQuotes() async {
    final textControllers = _quotes
        .map((quote) => TextEditingController(text: quote.text))
        .toList();
    final authorControllers = _quotes
        .map((quote) => TextEditingController(text: quote.author))
        .toList();
    if (textControllers.isEmpty) {
      textControllers.add(TextEditingController());
      authorControllers.add(TextEditingController(text: 'TapeDeck'));
    }

    try {
      final saved = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setDialogState) => Dialog.fullscreen(
            backgroundColor: Colors.black,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'End session quotes',
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close quotes editor',
                          onPressed: () => Navigator.of(context).pop(false),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Add or edit quotes shown after a completed session.',
                      style: TextStyle(color: Colors.white54),
                    ),
                    const SizedBox(height: 16),
                    Expanded(
                      child: ListView.separated(
                        itemCount: textControllers.length,
                        separatorBuilder: (_, index) =>
                            const Divider(color: Color(0xFF242424), height: 28),
                        itemBuilder: (context, index) => Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Text(
                                  'Quote ${index + 1}',
                                  style: const TextStyle(color: Colors.white54),
                                ),
                                const Spacer(),
                                IconButton(
                                  tooltip: 'Delete quote',
                                  onPressed: textControllers.length == 1
                                      ? null
                                      : () {
                                          final text = textControllers.removeAt(
                                            index,
                                          );
                                          final author = authorControllers
                                              .removeAt(index);
                                          text.dispose();
                                          author.dispose();
                                          setDialogState(() {});
                                        },
                                  icon: const Icon(Icons.delete_outline),
                                ),
                              ],
                            ),
                            TextFormField(
                              controller: textControllers[index],
                              maxLines: 3,
                              decoration: const InputDecoration(
                                labelText: 'Quote text',
                              ),
                            ),
                            const SizedBox(height: 10),
                            TextFormField(
                              controller: authorControllers[index],
                              decoration: const InputDecoration(
                                labelText: 'Author',
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () {
                        textControllers.add(TextEditingController());
                        authorControllers.add(
                          TextEditingController(text: 'TapeDeck'),
                        );
                        setDialogState(() {});
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('Add quote'),
                    ),
                    const SizedBox(height: 10),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: () => Navigator.of(context).pop(true),
                      child: const Text('Save quotes'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      if (saved != true) return;
      final updated = <Quote>[];
      for (var i = 0; i < textControllers.length; i += 1) {
        final text = textControllers[i].text.trim();
        if (text.isEmpty) continue;
        final author = authorControllers[i].text.trim();
        updated.add(
          Quote(text: text, author: author.isEmpty ? 'TapeDeck' : author),
        );
      }
      if (updated.isEmpty) return;
      setState(() => _quotes = updated);
      await _saveQuotes();
    } finally {
      for (final controller in textControllers) {
        controller.dispose();
      }
      for (final controller in authorControllers) {
        controller.dispose();
      }
    }
  }

  Future<List<Track>> _tracksFromImportedSources(
    List<ImportedAudioSource> sources,
  ) async {
    if (sources.isEmpty) return const [];

    Directory? mediaDir;
    final imported = <Track>[];
    for (final source in sources) {
      final relative = source.displayPath;
      if (!_isAudioPath(source.sourcePath) && !_isAudioPath(relative)) continue;
      final safeRelative = p.joinAll(
        relative
            .split(RegExp(r'[/\\]+'))
            .where((part) => part.isNotEmpty)
            .map(_safeFileName),
      );
      var trackPath = source.sourcePath;
      if (File(source.sourcePath).existsSync()) {
        if (mediaDir == null) {
          final docs = await getApplicationDocumentsDirectory();
          mediaDir = Directory(p.join(docs.path, 'TapeDeckMedia'));
          if (!mediaDir.existsSync()) mediaDir.createSync(recursive: true);
        }
        trackPath = await _uniqueTargetPath(
          p.dirname(p.join(mediaDir.path, safeRelative)),
          p.basename(safeRelative),
        );
        final targetDir = Directory(p.dirname(trackPath));
        if (!targetDir.existsSync()) targetDir.createSync(recursive: true);
        await File(source.sourcePath).copy(trackPath);
      }
      imported.add(
        Track.fromImportedPath(trackPath, displayPath: source.displayPath),
      );
    }
    return imported;
  }

  Future<String> _uniqueTargetPath(String dir, String fileName) async {
    final ext = p.extension(fileName);
    final stem = p.basenameWithoutExtension(fileName);
    var candidate = p.join(dir, fileName);
    var index = 2;
    while (File(candidate).existsSync()) {
      candidate = p.join(dir, '$stem $index$ext');
      index += 1;
    }
    return candidate;
  }

  String _safeFileName(String fileName) =>
      fileName.replaceAll(RegExp(r'[^A-Za-z0-9а-яА-ЯёЁ._() \-]+'), '_');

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
      _showPlayerSheet();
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
    final navigator = Navigator.of(context, rootNavigator: true);
    if (navigator.canPop()) {
      navigator.pop();
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    if (mounted) _showCompletionDialog();
  }

  void _showPlayerSheet() {
    if (_playerSheetVisible) return;
    setState(() => _playerSheetVisible = true);
    showDialog<void>(
      context: context,
      builder: (context) {
        final track = _current;
        return Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: SafeArea(
            child: Stack(
              children: [
                Align(
                  alignment: Alignment.topRight,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 18, right: 18),
                    child: IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close, color: Colors.white54),
                    ),
                  ),
                ),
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
                            style: const TextStyle(
                              color: Colors.white54,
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
                                          style: _monoSmall,
                                        ),
                                      ),
                                      Expanded(
                                        child: Slider(
                                          value: posMs,
                                          min: 0,
                                          max: maxMs,
                                          activeColor: Colors.white,
                                          inactiveColor: const Color(
                                            0xFF333333,
                                          ),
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
                                          style: _monoSmall,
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
              ],
            ),
          ),
        );
      },
    ).whenComplete(() {
      if (mounted) setState(() => _playerSheetVisible = false);
    });
  }

  void _showCompletionDialog() {
    final quote = _quotes.isEmpty
        ? null
        : _quotes[Random().nextInt(_quotes.length)];
    showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        backgroundColor: Colors.black,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text(
                  'SESSION COMPLETE',
                  style: TextStyle(
                    color: Colors.white54,
                    fontSize: 12,
                    letterSpacing: 2.5,
                  ),
                ),
                const SizedBox(height: 28),
                Text(
                  quote?.text ?? 'Each breath is a small return to yourself.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 25, height: 1.42),
                ),
                const SizedBox(height: 18),
                Text(
                  quote?.author ?? 'TapeDeck',
                  style: const TextStyle(color: Colors.white54),
                ),
                const SizedBox(height: 44),
                Text(
                  formatTotal(_state.totalSeconds),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 18),
                ),
                const SizedBox(height: 38),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.black,
                  ),
                  onPressed: _dismissCompletionFlow,
                  child: const Text('Done'),
                ),
              ],
            ),
          ),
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
        hidden: _playerSheetVisible,
        onTap: _showPlayerSheet,
      ),
      body: SafeArea(
        child: !_ready
            ? const Center(
                child: CircularProgressIndicator(color: Colors.white),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(20, 42, 20, 120),
                children: [
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Edit mindfulness time',
                        onPressed: _editMindfulnessTime,
                        icon: const Icon(Icons.edit),
                      ),
                      Expanded(
                        child: Text(
                          formatTotal(_state.totalSeconds),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 26,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Edit end session quotes',
                        onPressed: _editQuotes,
                        icon: const Icon(Icons.format_quote),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  OutlinedButton.icon(
                    onPressed: _importing || _addingSamples
                        ? null
                        : _importAudio,
                    icon: _importing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white54,
                            ),
                          )
                        : const Icon(Icons.upload_file),
                    label: Text(_importing ? 'Importing…' : 'Import files'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Color(0xFF333333)),
                    ),
                  ),
                  TextButton(
                    onPressed: _importing || _addingSamples
                        ? null
                        : _importSampleTapes,
                    child: Text(
                      _addingSamples ? 'Adding sample tapes…' : 'Try sample tapes',
                    ),
                  ),
                  if (_pendingImports.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    _ImportReviewCard(
                      tracks: _pendingImports,
                      controllers: _pendingImportMinutes,
                      onSave: _savePendingImports,
                    ),
                  ],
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
                                style: const TextStyle(
                                  color: Colors.white54,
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
                  color: const Color(0xFF121212),
                  border: Border.all(color: const Color(0xFF2A2A2A)),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.pause, size: 18, color: Colors.white70),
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
                    const Text(
                      'Open player',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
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
    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox.square(
          dimension: 72,
          child: Center(
            child: Icon(
              isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: Colors.black,
              size: 38,
            ),
          ),
        ),
      ),
    );
  }
}

String _trackDuplicateKey(Track track) => [
  track.category.trim().toLowerCase(),
  track.teacher.trim().toLowerCase(),
  track.title.trim().toLowerCase(),
  track.durationSeconds.toString(),
].join('|');

int _trackCompare(Track a, Track b) {
  final cat = naturalCompare(a.category, b.category);
  if (cat != 0) return cat;
  final teacher = naturalCompare(a.teacher, b.teacher);
  if (teacher != 0) return teacher;
  return naturalCompare(a.title, b.title);
}

const _monoSmall = TextStyle(
  fontFamily: 'monospace',
  color: Colors.white54,
  fontSize: 13,
);

class _ImportReviewCard extends StatelessWidget {
  const _ImportReviewCard({
    required this.tracks,
    required this.controllers,
    required this.onSave,
  });

  final List<Track> tracks;
  final Map<String, TextEditingController> controllers;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFF333333)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Review imported files',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          const Text(
            'Edit time in minutes, then tap Save.',
            style: TextStyle(color: Colors.white54),
          ),
          const SizedBox(height: 14),
          for (final track in tracks) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    track.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: 86,
                  child: TextFormField(
                    controller: controllers[track.slug],
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    decoration: const InputDecoration(labelText: 'Minutes'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: Colors.black,
            ),
            onPressed: onSave,
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.only(top: 8),
      child: Text(
        'No tapes imported yet. Tap “Import files”, select audio files, review time, then tap Save.',
        style: TextStyle(color: Colors.white54, height: 1.35),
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
    return Container(
      margin: const EdgeInsets.only(top: 20, bottom: 8),
      padding: const EdgeInsets.only(bottom: 10),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: Color(0xFF1D1D1D))),
      ),
      child: Row(
        children: [
          Text(
            label.toUpperCase(),
            style: const TextStyle(
              color: Colors.white54,
              fontSize: 12,
              letterSpacing: 2.2,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            Text(
              trailing!,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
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
            Text(duration, style: _monoSmall),
            const SizedBox(width: 14),
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                border: Border.all(color: const Color(0xFF333333)),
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
