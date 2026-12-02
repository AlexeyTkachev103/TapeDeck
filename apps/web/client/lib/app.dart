import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'audio.dart';
import 'models.dart';
import 'quote_json.dart';
import 'settings.dart';

class TapeDeckApp extends StatefulWidget {
  const TapeDeckApp({
    required this.api,
    required this.audio,
    required this.pickAudio,
    required this.quoteFiles,
    this.pickFolder,
    super.key,
  });
  final TapeDeckApi api;
  final TapeAudio audio;
  final AudioPicker pickAudio;
  final AudioPicker? pickFolder;
  final QuoteFiles quoteFiles;

  @override
  State<TapeDeckApp> createState() => _TapeDeckAppState();
}

class _TapeDeckAppState extends State<TapeDeckApp> {
  final _pages = RouteObserver<PageRoute<dynamic>>();
  DeckTheme _theme = DeckTheme.dark;

  void _applyTheme(DeckTheme theme) {
    if (_theme != theme) setState(() => _theme = theme);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'TapeDeck',
    debugShowCheckedModeBanner: false,
    themeMode: _theme == DeckTheme.light ? ThemeMode.light : ThemeMode.dark,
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
    home: _Home(
      api: widget.api,
      audio: widget.audio,
      pages: _pages,
      onThemeChanged: _applyTheme,
    ),
    routes: {
      '/settings': (_) => SettingsPage(
        api: widget.api,
        pickAudio: widget.pickAudio,
        pickFolder: widget.pickFolder,
        quoteFiles: widget.quoteFiles,
        onThemeChanged: _applyTheme,
      ),
    },
    navigatorObservers: [_pages],
  );
}

class _Home extends StatefulWidget {
  const _Home({
    required this.api,
    required this.audio,
    required this.pages,
    required this.onThemeChanged,
  });
  final TapeDeckApi api;
  final TapeAudio audio;
  final RouteObserver<PageRoute<dynamic>> pages;
  final ValueChanged<DeckTheme> onThemeChanged;
  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> with RouteAware {
  final _user = TextEditingController();
  final _password = TextEditingController();
  late final StreamSubscription<void> _ended;
  ListeningState _state = const ListeningState();
  List<Tape> _tapes = const [];
  List<CompletionQuote> _quotes = const [];
  CompletionQuote? _quote;
  Tape? _current;
  double? _scrub;
  bool _loading = true;
  bool _signedIn = false;
  bool _loginPending = false;
  bool _crediting = false;
  bool _completed = false;
  String? _error;
  Future<void> _recentWrite = Future.value();

  TapeDeckApi get _api => widget.api;
  TapeAudio get _audio => widget.audio;
  Color get _muted => Theme.of(context).colorScheme.onSurfaceVariant;

  @override
  void initState() {
    super.initState();
    _ended = _audio.ended.listen((_) => unawaited(_finish()));
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute<dynamic>) widget.pages.subscribe(this, route);
  }

  @override
  void didPopNext() {
    if (_signedIn) unawaited(_refreshLibrary());
  }

  Future<void> _refreshLibrary() async {
    try {
      final preferences = await _api.preferences();
      final tapes = await _api.tapes(preferences.tapes);
      final quotes = await _api.quotes();
      final previousSeconds = _state.seconds;
      final listening = await _api.state();
      if (!mounted || !_signedIn) return;
      widget.onThemeChanged(preferences.theme);
      setState(() {
        _tapes = tapes;
        _quotes = quotes;
        // Keep any local recents or playback credit since this request started.
        if (_state.seconds == previousSeconds) {
          _state = ListeningState(
            seconds: listening.seconds,
            recents: _state.recents,
          );
        }
      });
    } catch (error) {
      if (!mounted || !_signedIn) return;
      if (error is ApiError && error.code == 401) {
        _signOut();
      } else {
        _message('Could not refresh the library. Reload to try again.');
      }
    }
  }

  @override
  void dispose() {
    widget.pages.unsubscribe(this);
    unawaited(_ended.cancel());
    _audio.dispose();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final state = await _api.state();
      final preferences = await _api.preferences();
      final tapes = await _api.tapes(preferences.tapes);
      final quotes = await _api.quotes();
      if (!mounted) return;
      widget.onThemeChanged(preferences.theme);
      setState(() {
        _state = state;
        _tapes = tapes;
        _quotes = quotes;
        _signedIn = true;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _signedIn = false;
        _error = error is ApiError && error.code == 401
            ? null
            : 'Could not load TapeDeck. Check the server and try again.';
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _login() async {
    if (_loginPending || _user.text.isEmpty || _password.text.isEmpty) return;
    setState(() {
      _loginPending = true;
      _error = null;
    });
    try {
      await _api.login(_user.text, _password.text);
      if (!mounted) return;
      _password.clear();
      await _load();
    } on ApiError catch (error) {
      if (!mounted) return;
      setState(
        () => _error = switch (error.code) {
          401 => 'Wrong user or password.',
          429 => 'Too many attempts. Try again later.',
          _ => 'Login failed. Try again.',
        },
      );
    } catch (_) {
      if (mounted)
        setState(() => _error = 'Login failed. Check your connection.');
    } finally {
      if (mounted) setState(() => _loginPending = false);
    }
  }

  void _signOut() {
    _audio.stop();
    setState(() {
      _signedIn = false;
      _current = null;
      _completed = false;
      _error = null;
    });
  }

  Future<void> _logout() async {
    try {
      await _api.logout();
      if (mounted) _signOut();
    } catch (error) {
      if (!mounted) return;
      if (error is ApiError && error.code == 401) {
        _signOut();
        return;
      }
      _message('Could not log out. Try again.');
    }
  }

  void _message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  void _open(Tape tape) {
    setState(() {
      _current = tape;
      _completed = false;
      _scrub = null;
      _state = _state.played(tape.recentKey, legacyKey: tape.slug);
    });
    unawaited(_audio.start(_api.base.resolveUri(tape.url)));
    final recents = _state.recents;
    _recentWrite = _recentWrite.then((_) async {
      try {
        await _api.saveRecents(recents);
      } catch (error) {
        if (!mounted) return;
        if (error is ApiError && error.code == 401) {
          _signOut();
          return;
        }
        _message('Could not save your recent tapes.');
      }
    });
  }

  void _closePlayer() {
    if (_crediting) return;
    _audio.stop();
    setState(() {
      _current = null;
      _completed = false;
      _scrub = null;
    });
  }

  Future<void> _finish() async {
    final current = _current;
    if (current == null || _crediting || _completed) return;
    final seconds = _audio.duration?.round() ?? current.seconds;
    setState(() => _crediting = true);
    try {
      await _recentWrite;
      if (!mounted || !_signedIn) return;
      final updated = seconds > 0 ? await _api.credit(seconds) : _state;
      if (!mounted || !_signedIn) return;
      setState(() => _state = updated);
    } catch (error) {
      if (!mounted) return;
      if (error is ApiError && error.code == 401) {
        _signOut();
        return;
      }
      _message('Could not save the listening time.');
    } finally {
      if (mounted) {
        setState(() {
          _crediting = false;
          if (_signedIn) {
            _completed = true;
            _quote = _quotes.isEmpty
                ? null
                : _quotes[Random().nextInt(_quotes.length)];
          }
        });
      }
    }
  }

  Widget _area(List<Widget> children, {double width = 820}) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: width,
            minHeight: max(0, constraints.maxHeight - 64),
          ),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              mainAxisAlignment: _signedIn && _current == null
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    ),
  );

  Widget _loginView() => _area([
    const Text(
      'TapeDeck',
      style: TextStyle(fontSize: 36, fontWeight: FontWeight.w600),
    ),
    const SizedBox(height: 28),
    AutofillGroup(
      child: Column(
        children: [
          TextField(
            controller: _user,
            autofocus: true,
            autofillHints: const [AutofillHints.username],
            decoration: const InputDecoration(
              labelText: 'User',
              border: OutlineInputBorder(),
            ),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _password,
            obscureText: true,
            autofillHints: const [AutofillHints.password],
            decoration: const InputDecoration(
              labelText: 'Password',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => unawaited(_login()),
          ),
        ],
      ),
    ),
    const SizedBox(height: 18),
    FilledButton(
      onPressed: _loginPending ? null : _login,
      child: Text(_loginPending ? 'Logging in…' : 'Log in'),
    ),
    if (_error case final String error)
      Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Semantics(liveRegion: true, child: Text(error)),
      ),
  ], width: 360);

  Widget _total({double size = 27}) => Semantics(
    liveRegion: true,
    child: Text(
      formatTotal(_state.seconds),
      textAlign: TextAlign.center,
      style: TextStyle(fontFamily: 'monospace', fontSize: size),
    ),
  );

  Widget _heading(String name, {int? count}) => Padding(
    padding: const EdgeInsets.only(top: 22, bottom: 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            name.toUpperCase(),
            style: TextStyle(fontSize: 12, color: _muted, letterSpacing: 1.4),
          ),
        ),
        if (count != null)
          Text(
            '$count ${count == 1 ? 'tape' : 'tapes'}',
            style: TextStyle(color: _muted, fontSize: 12),
          ),
      ],
    ),
  );

  Widget _tapeTile(Tape tape) => ListTile(
    title: Text(tape.title),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          tape.seconds == 0 ? '—' : formatClock(tape.seconds),
          style: TextStyle(color: _muted, fontFamily: 'monospace'),
        ),
        const SizedBox(width: 8),
        const Icon(Icons.play_circle_outline),
      ],
    ),
    onTap: () => _open(tape),
  );

  Widget _library() {
    final byKey = {for (final tape in _tapes) tape.recentKey: tape};
    for (final tape in _tapes) {
      byKey.putIfAbsent(tape.slug, () => tape);
    }
    final recents = _state.recents
        .map((key) => byKey[key])
        .whereType<Tape>()
        .toSet();
    final categories = <String, Map<String, List<Tape>>>{};
    for (final tape in _tapes) {
      (categories
              .putIfAbsent(tape.category, () => {})
              .putIfAbsent(tape.creator, () => []))
          .add(tape);
    }
    final actions = Wrap(
      alignment: WrapAlignment.end,
      children: [
        TextButton(onPressed: _logout, child: const Text('Log out')),
        TextButton(
          onPressed: () => Navigator.pushNamed(context, '/settings'),
          child: const Text('Settings'),
        ),
      ],
    );
    return _area([
      LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 480)
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [actions, _total()],
            );
          return Row(
            children: [
              const SizedBox(width: 170),
              Expanded(child: _total()),
              SizedBox(width: 170, child: actions),
            ],
          );
        },
      ),
      const SizedBox(height: 22),
      if (_tapes.isEmpty)
        Text('No tapes found.', style: TextStyle(color: _muted)),
      if (recents.isNotEmpty) ...[
        _heading('Recently played'),
        const Divider(),
        ...recents.map(_tapeTile),
      ],
      for (final category in categories.entries) ...[
        _heading(
          category.key.isEmpty ? 'Other' : category.key,
          count: category.value.values.fold<int>(
            0,
            (total, tapes) => total + tapes.length,
          ),
        ),
        const Divider(),
        for (final creator in category.value.entries) ...[
          if (creator.key.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(creator.key, style: TextStyle(color: _muted)),
            ),
          ...creator.value.map(_tapeTile),
        ],
      ],
    ]);
  }

  Widget _player(Tape tape) => ListenableBuilder(
    listenable: _audio,
    builder: (context, _) {
      final length = _audio.duration ?? tape.seconds.toDouble();
      final position = (_scrub ?? _audio.position)
          .clamp(0.0, max(0.0, length))
          .toDouble();
      return _area([
        Align(
          alignment: Alignment.centerRight,
          child: IconButton(
            tooltip: 'Close player',
            onPressed: _crediting ? null : _closePlayer,
            icon: const Icon(Icons.close),
          ),
        ),
        Text(
          tape.subtitle,
          textAlign: TextAlign.center,
          style: TextStyle(color: _muted),
        ),
        const SizedBox(height: 8),
        Text(
          tape.title,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 26),
        Row(
          children: [
            Text(formatClock(position.round())),
            Expanded(
              child: Semantics(
                label: 'Seek',
                child: Slider(
                  value: position,
                  max: length > 0 ? length : 1,
                  semanticFormatterCallback: (value) =>
                      formatClock(value.round()),
                  onChanged: _audio.duration == null || _crediting
                      ? null
                      : (value) => setState(() => _scrub = value),
                  onChangeEnd: (value) {
                    _audio.seek(value);
                    setState(() => _scrub = null);
                  },
                ),
              ),
            ),
            Text(length > 0 ? formatClock(length.round()) : '—'),
          ],
        ),
        const SizedBox(height: 18),
        Center(
          child: IconButton.filled(
            tooltip: _audio.paused ? 'Play' : 'Pause',
            onPressed: _crediting
                ? null
                : () =>
                      _audio.paused ? unawaited(_audio.play()) : _audio.pause(),
            iconSize: 32,
            icon: Icon(_audio.paused ? Icons.play_arrow : Icons.pause),
          ),
        ),
        if (_audio.failed)
          const Padding(
            padding: EdgeInsets.only(top: 16),
            child: Text(
              'Could not play this tape. Check the file or press Play to retry.',
              textAlign: TextAlign.center,
            ),
          ),
      ], width: 620);
    },
  );

  Widget _completion() => _area([
    Text(
      'SESSION COMPLETE',
      textAlign: TextAlign.center,
      style: TextStyle(color: _muted, letterSpacing: 2),
    ),
    if (_quote case final quote?) ...[
      const SizedBox(height: 24),
      Text(
        quote.text,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 25),
      ),
      if (quote.author.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Text(
            '— ${quote.author}',
            textAlign: TextAlign.center,
            style: TextStyle(color: _muted),
          ),
        ),
    ],
    const SizedBox(height: 34),
    _total(size: 18),
    const SizedBox(height: 24),
    Center(
      child: FilledButton(onPressed: _closePlayer, child: const Text('Done')),
    ),
  ], width: 620);

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (_current != null) _closePlayer();
          },
        },
        child: Focus(
          autofocus: true,
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : !_signedIn
              ? _loginView()
              : _completed
              ? _completion()
              : _current != null
              ? _player(_current!)
              : _library(),
        ),
      ),
    ),
  );
}
