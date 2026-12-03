import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'local_media.dart';
import 'tapedeck_core.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.tracks,
    required this.quotes,
    required this.totalSeconds,
    required this.importer,
    required this.media,
    required this.quoteFiles,
    required this.onThemeChanged,
    required this.onTotalChanged,
    required this.onQuotesChanged,
    required this.onTracksAdded,
    required this.onTrackEdited,
    required this.onTrackRemoved,
  });

  final List<Track> tracks;
  final List<Quote> quotes;
  final int totalSeconds;
  final TapeDeckImporter importer;
  final TapeMedia media;
  final QuoteFiles quoteFiles;
  final Future<void> Function(ThemeMode) onThemeChanged;
  final Future<void> Function(int) onTotalChanged;
  final Future<void> Function(List<Quote>) onQuotesChanged;
  final Future<void> Function(List<Track>) onTracksAdded;
  final Future<void> Function(Track) onTrackEdited;
  final Future<void> Function(Track) onTrackRemoved;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const _pageSize = 6;
  static const _maxThemeLength = 120;
  static const _maxTotalSeconds = 9007199254740991;
  late final _version = iosBuildVersion();
  late List<Track> _tracks = [...widget.tracks];
  late List<Quote> _quotes = [...widget.quotes];
  late int _totalSeconds = widget.totalSeconds;
  bool _busy = false;
  bool _quotesChanged = false;
  int _quotePage = 0;
  int get _lastPage => _quotes.isEmpty ? 0 : (_quotes.length - 1) ~/ _pageSize;
  ({int current, int total})? _progress;
  ({int added, int unsupported, int conflicts, List<String> failures})? _report;

  Future<void> _perform(
    Future<String?> Function() task,
    String fallback,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final message = await task();
      if (mounted && message != null) _message(message);
    } catch (error) {
      if (mounted) _message(_errorText(error, fallback));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  void _message(String text) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));

  String _errorText(Object error, String fallback) => switch (error) {
    FormatException(:final message) => message,
    PlatformException(message: final String message) => message,
    _ => fallback,
  };

  Future<void> _editTotal() async {
    final form = GlobalKey<FormState>();
    var minutes = _totalSeconds ~/ 60;
    var seconds = _totalSeconds % 60;
    final updated = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Edit listening total'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                autofocus: true,
                initialValue: '$minutes',
                decoration: const InputDecoration(labelText: 'Minutes'),
                keyboardType: TextInputType.number,
                validator: (value) {
                  final number = int.tryParse(value?.trim() ?? '');
                  return number == null ||
                          number < 0 ||
                          number > _maxTotalSeconds ~/ 60
                      ? 'Enter a valid number of minutes.'
                      : null;
                },
                onChanged: (value) =>
                    minutes = int.tryParse(value.trim()) ?? -1,
              ),
              TextFormField(
                initialValue: '$seconds',
                decoration: const InputDecoration(labelText: 'Seconds'),
                keyboardType: TextInputType.number,
                validator: (value) {
                  final number = int.tryParse(value?.trim() ?? '');
                  if (number == null || number < 0 || number > 59) {
                    return 'Enter seconds from 0 to 59.';
                  }
                  if (minutes == _maxTotalSeconds ~/ 60 &&
                      number > _maxTotalSeconds % 60) {
                    return 'Enter a smaller total.';
                  }
                  return null;
                },
                onSaved: (value) => seconds = int.parse(value!.trim()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (!form.currentState!.validate()) return;
              form.currentState!.save();
              Navigator.pop(context, minutes * 60 + seconds);
            },
            child: const Text('Save total'),
          ),
        ],
      ),
    );
    if (!mounted || updated == null) return;
    await _perform(() async {
      await widget.onTotalChanged(updated);
      if (mounted) setState(() => _totalSeconds = updated);
      return 'Listening total saved.';
    }, 'Could not save listening total.');
  }

  Future<void> _editQuote([int? index]) async {
    final form = GlobalKey<FormState>();
    var text = index == null ? '' : _quotes[index].text;
    var author = index == null ? '' : _quotes[index].author;
    final quote = await showDialog<Quote>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(index == null ? 'Add quote' : 'Edit quote'),
        scrollable: true,
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: text,
                autofocus: true,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Quote text'),
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'Enter a quote.'
                    : null,
                onChanged: (value) => text = value,
              ),
              TextFormField(
                initialValue: author,
                decoration: const InputDecoration(
                  labelText: 'Author (optional)',
                ),
                onChanged: (value) => author = value,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(
                  context,
                  Quote(text: text.trim(), author: author.trim()),
                );
              }
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    if (!mounted || quote == null) return;
    setState(() {
      if (index == null) {
        _quotes.add(quote);
        _quotePage = _lastPage;
      } else {
        _quotes[index] = quote;
      }
      _quotesChanged = true;
    });
  }

  Future<void> _importQuotes() => _perform(() async {
    final picked = await widget.quoteFiles.pick();
    if (!mounted || picked == null) return null;
    final imported = decodeQuoteJson(picked);
    setState(() {
      _quotes = imported;
      _quotePage = 0;
      _quotesChanged = true;
    });
    return 'Quotes imported into the draft. Tap Save quotes to apply.';
  }, 'Could not import quotes.');

  Future<void> _exportQuotes() => _perform(() async {
    await widget.quoteFiles.save(encodeQuoteJson(_quotes));
    return null;
  }, 'Could not export quotes.');

  Future<void> _saveQuotes() => _perform(() async {
    final bytes = utf8.encode(
      jsonEncode(_quotes.map((q) => q.toJson()).toList()),
    );
    if (bytes.length > maxSavedQuoteBytes) {
      throw const FormatException('The saved quotes must be 2 MiB or smaller.');
    }
    await widget.onQuotesChanged(List.unmodifiable(_quotes));
    if (mounted) setState(() => _quotesChanged = false);
    return 'Quotes saved.';
  }, 'Could not save quotes.');

  Widget _quoteList() {
    final start = _quotePage * _pageSize;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${_quotes.length} ${_quotes.length == 1 ? 'quote' : 'quotes'}${_quotesChanged ? ' · Unsaved changes' : ''}',
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              onPressed: _busy ? null : _editQuote,
              child: const Text('Add quote'),
            ),
            OutlinedButton(
              onPressed: _busy ? null : _importQuotes,
              child: const Text('Import JSON'),
            ),
            OutlinedButton(
              onPressed: _busy ? null : _exportQuotes,
              child: const Text('Export JSON'),
            ),
            FilledButton(
              onPressed: _busy || !_quotesChanged ? null : _saveQuotes,
              child: const Text('Save quotes'),
            ),
          ],
        ),
        for (final (offset, quote)
            in _quotes.skip(start).take(_pageSize).indexed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(
              quote.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: quote.author.isEmpty ? null : Text(quote.author),
            onTap: _busy ? null : () => _editQuote(start + offset),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Edit quote ${start + offset + 1}',
                  onPressed: _busy ? null : () => _editQuote(start + offset),
                  icon: const Icon(Icons.edit_outlined),
                ),
                IconButton(
                  tooltip: 'Remove quote ${start + offset + 1}',
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _quotes.removeAt(start + offset);
                          if (_quotePage > _lastPage) _quotePage = _lastPage;
                          _quotesChanged = true;
                        }),
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
          ),
        if (_lastPage > 0)
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              IconButton(
                tooltip: 'Previous quotes page',
                onPressed: _busy || _quotePage == 0
                    ? null
                    : () => setState(() => _quotePage--),
                icon: const Icon(Icons.chevron_left),
              ),
              Text('${_quotePage + 1} / ${_lastPage + 1}'),
              IconButton(
                tooltip: 'Next quotes page',
                onPressed: _busy || _quotePage == _lastPage
                    ? null
                    : () => setState(() => _quotePage++),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
      ],
    );
  }

  String? _validateCategory(String? value) =>
      (value?.trim().length ?? 0) > _maxThemeLength
      ? 'Enter a theme of $_maxThemeLength characters or fewer.'
      : null;

  Future<void> _editTrack(Track track) async {
    final form = GlobalKey<FormState>();
    var title = track.title;
    var category = track.category;
    final edit = await showDialog<Track>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Edit tape'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                autofocus: true,
                initialValue: title,
                decoration: const InputDecoration(labelText: 'Title'),
                validator: (value) => value == null || value.trim().isEmpty
                    ? 'Enter a title.'
                    : null,
                onChanged: (value) => title = value,
              ),
              TextFormField(
                initialValue: category,
                decoration: const InputDecoration(labelText: 'Tape theme'),
                validator: _validateCategory,
                onChanged: (value) => category = value,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) {
                Navigator.pop(
                  context,
                  track.copyWith(
                    title: title.trim(),
                    category: category.trim(),
                  ),
                );
              }
            },
            child: const Text('Save tape'),
          ),
        ],
      ),
    );
    if (!mounted || edit == null) return;
    await _perform(() async {
      await widget.onTrackEdited(edit);
      if (mounted) {
        setState(() {
          _tracks[_tracks.indexOf(track)] = edit;
          _tracks.sort(compareTracks);
        });
      }
      return 'Tape saved.';
    }, 'Could not save the tape.');
  }

  Future<String?> _chooseImportCategory(int count) {
    final form = GlobalKey<FormState>();
    var category = '';
    void submit(BuildContext context) {
      if (form.currentState!.validate()) {
        Navigator.pop(context, category.trim());
      }
    }

    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(
          'Import $count ${count == 1 ? 'audio file' : 'audio files'}',
        ),
        content: Form(
          key: form,
          child: TextFormField(
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Tape theme',
              helperText: 'Leave blank to group these tapes under Other.',
              helperMaxLines: 2,
            ),
            onChanged: (value) => category = value,
            onFieldSubmitted: (_) => submit(context),
            validator: _validateCategory,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => submit(context),
            child: const Text('Start import'),
          ),
        ],
      ),
    );
  }

  Future<void> _importAudio({required bool folder}) => _perform(() async {
    try {
      final selection = await (folder
          ? widget.importer.importFolder()
          : widget.importer.importFiles());
      if (!mounted || selection == null) return null;
      final files = selection
          .where((source) => isAudioPath(source.displayPath))
          .toList();
      final unsupported = selection.length - files.length;
      final category = files.isEmpty
          ? ''
          : await _chooseImportCategory(files.length);
      if (!mounted || category == null) return null;
      setState(() => _report = null);
      final added = <Track>[];
      final failures = <String>[];
      var conflicts = 0;
      for (final (index, file) in files.indexed) {
        if (!mounted) break;
        setState(() => _progress = (current: index + 1, total: files.length));
        try {
          final imported = await widget.media.copy(file, category);
          if (imported == null) {
            conflicts++;
          } else {
            added.add(imported);
          }
        } catch (error) {
          failures.add(
            '${file.displayPath}: ${_errorText(error, 'Could not copy this file.')}',
          );
        }
      }
      if (added.isNotEmpty) await widget.onTracksAdded(added);
      if (mounted) {
        setState(() {
          _tracks = [..._tracks, ...added]..sort(compareTracks);
          _report = (
            added: added.length,
            unsupported: unsupported,
            conflicts: conflicts,
            failures: failures,
          );
        });
      }
      return null;
    } finally {
      await widget.importer.release();
    }
  }, 'Could not import audio. Try again.');

  Future<void> _removeTrack(Track track) => _perform(() async {
    await widget.onTrackRemoved(track);
    if (mounted) setState(() => _tracks.remove(track));
    return track.isExample ? 'Example removed.' : 'Audio deleted.';
  }, 'Could not remove the tape. Try again.');

  Widget _mediaList() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            onPressed: _busy ? null : () => _importAudio(folder: false),
            icon: const Icon(Icons.upload_file),
            label: const Text('Add audio files'),
          ),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _importAudio(folder: true),
            icon: const Icon(Icons.folder_open),
            label: const Text('Add folder'),
          ),
        ],
      ),
      if (_progress case (:final current, :final total)) ...[
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: Text('Importing $current of $total…'),
        ),
        const SizedBox(height: 4),
        LinearProgressIndicator(value: (current - 1) / total),
      ],
      if (_report case (
        :final added,
        :final unsupported,
        :final conflicts,
        :final failures,
      )) ...[
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: Text(
            added + unsupported + conflicts + failures.length == 0
                ? 'No audio files found.'
                : '$added added · ${unsupported + conflicts} skipped · ${failures.length} failed',
          ),
        ),
        if (unsupported > 0 || conflicts > 0)
          Text(
            'Skipped: ${[if (unsupported > 0) '$unsupported unsupported', if (conflicts > 0) '$conflicts already in use'].join(', ')}.',
          ),
        if (failures.length == 1) Text(failures.single),
        if (failures.length > 1)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Show import errors'),
            children: [for (final failure in failures) Text(failure)],
          ),
      ],
      if (_tracks.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Text('No tapes found.'),
        ),
      for (final track in _tracks)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(track.title),
          subtitle: Text(
            [
              if (track.isExample)
                'Bundled example'
              else if (track.slug.startsWith('media/'))
                track.slug.substring(6)
              else
                p.basename(track.filePath),
              if (track.category.isNotEmpty) track.category,
            ].join('\n'),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Edit ${track.title}',
                onPressed: _busy ? null : () => _editTrack(track),
                icon: const Icon(Icons.edit_outlined),
              ),
              IconButton(
                tooltip:
                    '${track.isExample ? 'Remove' : 'Delete'} ${track.title}',
                onPressed: _busy ? null : () => _removeTrack(track),
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final titleStyle = Theme.of(context).textTheme.titleLarge;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('App theme'),
                      trailing: DropdownButton<ThemeMode>(
                        value: Theme.of(context).brightness == Brightness.dark
                            ? ThemeMode.dark
                            : ThemeMode.light,
                        onChanged: _busy
                            ? null
                            : (theme) {
                                if (theme != null) {
                                  _perform(() async {
                                    await widget.onThemeChanged(theme);
                                    return null;
                                  }, 'Could not save app theme.');
                                }
                              },
                        items: const [
                          DropdownMenuItem(
                            value: ThemeMode.dark,
                            child: Text('Dark'),
                          ),
                          DropdownMenuItem(
                            value: ThemeMode.light,
                            child: Text('Light'),
                          ),
                        ],
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Listening total'),
                      subtitle: Text(formatTotal(_totalSeconds)),
                      trailing: IconButton(
                        tooltip: 'Edit listening total',
                        onPressed: _busy ? null : _editTotal,
                        icon: const Icon(Icons.edit_outlined),
                      ),
                    ),
                    const Divider(),
                    const SizedBox(height: 8),
                    Text('Completion quotes', style: titleStyle),
                    _quoteList(),
                    const SizedBox(height: 24),
                    const Divider(),
                    const SizedBox(height: 12),
                    Text('Your media', style: titleStyle),
                    const SizedBox(height: 8),
                    _mediaList(),
                    FutureBuilder<String?>(
                      future: _version,
                      builder: (context, snapshot) {
                        final version = snapshot.data;
                        if (version == null) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(top: 24),
                          child: Text(
                            'TapeDeck $version',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
