import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'models.dart';
import 'quote_json.dart';

typedef _UploadReport = ({
  int added,
  int unsupported,
  int conflicts,
  List<String> failures,
});

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    required this.api,
    required this.pickAudio,
    required this.quoteFiles,
    required this.onThemeChanged,
    this.pickFolder,
    super.key,
  });

  final TapeDeckApi api;
  final AudioPicker pickAudio;
  final AudioPicker? pickFolder;
  final QuoteFiles quoteFiles;
  final ValueChanged<DeckTheme> onThemeChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const _pageSize = 6;
  static const _maxImportCategoryLength = 120;
  static const _maxTotalSeconds = 9007199254740991;
  List<CompletionQuote> _quotes = [];
  int _quotePage = 0;
  bool _quotesChanged = false;

  int get _lastPage => _quotes.isEmpty ? 0 : (_quotes.length - 1) ~/ _pageSize;
  List<Tape> _tapes = [];
  DeckTheme _theme = DeckTheme.dark;
  int _totalSeconds = 0;
  bool _loading = true;
  bool _ready = false;
  bool _expired = false;
  bool _busy = false;
  ({int current, int total})? _uploadProgress;
  _UploadReport? _uploadReport;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final quotes = await widget.api.quotes();
      final preferences = await widget.api.preferences();
      final tapes = await widget.api.tapes(preferences.tapes);
      final listening = await widget.api.state();
      if (!mounted) return;
      setState(() {
        _quotes = quotes;
        _tapes = tapes;
        _theme = preferences.theme;
        _totalSeconds = listening.seconds;
        _ready = true;
      });
    } catch (error) {
      if (mounted && _unauthorized(error)) {
        setState(() => _expired = true);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _unauthorized(Object? error) => error is ApiError && error.code == 401;

  Future<void> _perform(
    Future<String?> Function() action,
    String fallback, {
    String? Function(Object)? errorMessage,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    void message(String text) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
    try {
      final result = await action();
      if (mounted && result != null) message(result);
    } catch (error) {
      if (!mounted) return;
      if (_unauthorized(error)) {
        setState(() => _expired = true);
        return;
      }
      message(errorMessage?.call(error) ?? fallback);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _uploadProgress = null;
        });
      }
    }
  }

  Future<void> _editTotal() async {
    final form = GlobalKey<FormState>();
    var minutes = _totalSeconds ~/ 60;
    var seconds = _totalSeconds % 60;
    final total = await showDialog<int>(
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
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Minutes'),
                validator: (value) {
                  final parsed = int.tryParse(value?.trim() ?? '', radix: 10);
                  return parsed == null ||
                          parsed < 0 ||
                          parsed > (_maxTotalSeconds - seconds) ~/ 60
                      ? 'Enter a valid number of minutes.'
                      : null;
                },
                onSaved: (value) => minutes = int.parse(value!.trim()),
              ),
              TextFormField(
                initialValue: '$seconds',
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Seconds'),
                onChanged: (value) =>
                    seconds = int.tryParse(value.trim(), radix: 10) ?? 0,
                validator: (value) {
                  final parsed = int.tryParse(value?.trim() ?? '', radix: 10);
                  return parsed == null || parsed < 0 || parsed > 59
                      ? 'Enter seconds from 0 to 59.'
                      : null;
                },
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
    if (!mounted || total == null || total == _totalSeconds) return;
    await _perform(() async {
      await widget.api.saveTotal(total);
      if (mounted) setState(() => _totalSeconds = total);
      return 'Listening total saved.';
    }, 'Could not save your listening total. Try again.');
  }

  Future<void> _saveQuotes() => _perform(
    () async {
      await widget.api.saveQuotes(_quotes);
      if (mounted) setState(() => _quotesChanged = false);
      return 'Completion quotes saved.';
    },
    'Could not save your quotes. Try again.',
    errorMessage: (error) => switch (error) {
      ApiError(code: 413) => 'The saved quote list must be smaller than 2 MiB.',
      ApiError(code: 405) => 'Restart TapeDeck to load the updated server.',
      _ => 'Could not save your quotes. Try again.',
    },
  );

  Future<void> _importQuotes() => _perform(
    () async {
      final json = await widget.quoteFiles.pick();
      if (!mounted || json == null) return null;
      final parsed = decodeQuoteJson(json);
      setState(() {
        _quotes = parsed;
        _quotePage = 0;
        _quotesChanged = true;
      });
      return 'Imported ${parsed.length} quotes. Save quotes to apply.';
    },
    'Could not import quotes.',
    errorMessage: (error) =>
        error is FormatException ? error.message : 'Could not import quotes.',
  );

  void _exportQuotes() => widget.quoteFiles.save(encodeQuoteJson(_quotes));

  Future<void> _editQuote([int? index]) async {
    final form = GlobalKey<FormState>();
    var text = index == null ? '' : _quotes[index].text;
    var author = index == null ? '' : _quotes[index].author;
    final result = await showDialog<CompletionQuote>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(index == null ? 'Add quote' : 'Edit quote'),
        content: SizedBox(
          width: 460,
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: text,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 6,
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
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState?.validate() == true) {
                Navigator.pop(context, (
                  text: text.trim(),
                  author: author.trim(),
                ));
              }
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    setState(() {
      if (index == null) {
        _quotes.add(result);
        _quotePage = _lastPage;
      } else {
        _quotes[index] = result;
      }
      _quotesChanged = true;
    });
  }

  void _removeQuote(int index) => setState(() {
    _quotes.removeAt(index);
    if (_quotePage > _lastPage) _quotePage = _lastPage;
    _quotesChanged = true;
  });

  Future<void> _changeTheme(DeckTheme? theme) async {
    if (theme == null || theme == _theme) return;
    await _perform(() async {
      await widget.api.saveTheme(theme);
      if (mounted) {
        setState(() => _theme = theme);
        widget.onThemeChanged(theme);
      }
      return null;
    }, 'Could not save your app theme. Try again.');
  }

  Future<void> _editTape(Tape tape) async {
    final form = GlobalKey<FormState>();
    var title = tape.title;
    var category = tape.category;
    final details = await showDialog<TapeDetails>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit tape'),
        scrollable: true,
        content: SizedBox(
          width: 460,
          child: Form(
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
                  onChanged: (value) => category = value,
                ),
              ],
            ),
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
                Navigator.pop(context, (
                  title: title.trim(),
                  category: category.trim(),
                ));
              }
            },
            child: const Text('Save tape'),
          ),
        ],
      ),
    );
    if (!mounted || details == null) return;
    await _perform(() async {
      await widget.api.saveTapeDetails(tape, details);
      if (mounted) {
        setState(() {
          _tapes[_tapes.indexOf(tape)] = tape.withDetails(details);
          _tapes.sort(compareTapes);
        });
      }
      return 'Tape saved.';
    }, 'Could not save the tape. Try again.');
  }

  Future<String?> _chooseImportCategory(int count) {
    final form = GlobalKey<FormState>();
    var category = '';
    void submit(BuildContext context) {
      if (form.currentState!.validate())
        Navigator.pop(context, category.trim());
    }

    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          'Import $count ${count == 1 ? 'audio file' : 'audio files'}',
        ),
        scrollable: true,
        content: SizedBox(
          width: 460,
          child: Form(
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
              validator: (value) =>
                  (value?.trim().length ?? 0) > _maxImportCategoryLength
                  ? 'Enter a theme of $_maxImportCategoryLength characters or fewer.'
                  : null,
            ),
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

  Future<void> _upload(AudioPicker pick) => _perform(
    () async {
      final selection = await pick();
      if (selection == null || !mounted) return null;
      final (:files, :skipped) = selection;
      if (files.isEmpty) {
        setState(
          () => _uploadReport = (
            added: 0,
            unsupported: skipped,
            conflicts: 0,
            failures: [],
          ),
        );
        return null;
      }
      final category = await _chooseImportCategory(files.length);
      if (category == null || !mounted) return null;
      setState(() => _uploadReport = null);
      final added = <Tape>[];
      final failures = <String>[];
      var conflicts = 0;
      for (final (index, file) in files.indexed) {
        if (!mounted) return null;
        setState(
          () => _uploadProgress = (current: index + 1, total: files.length),
        );
        try {
          await widget.api.upload(file, category: category);
          added.add(
            Tape.personal(
              'media/${file.relativePath}',
            ).withDetails((title: null, category: category)),
          );
        } catch (error) {
          if (_unauthorized(error)) rethrow;
          if (error is ApiError && error.code == 409) {
            conflicts++;
          } else {
            failures.add('${file.relativePath}: ${uploadError(error)}');
          }
        }
      }
      if (mounted) {
        setState(() {
          _tapes.addAll(added);
          _tapes.sort(compareTapes);
          _uploadReport = (
            added: added.length,
            unsupported: skipped,
            conflicts: conflicts,
            failures: failures,
          );
        });
      }
      return null;
    },
    'Could not open the audio picker. Try again.',
    errorMessage: (error) => error is FormatException ? error.message : null,
  );

  Widget _uploadResult(_UploadReport report) {
    final (:added, :unsupported, :conflicts, :failures) = report;
    final skipped = unsupported + conflicts;
    final reasons = [
      if (unsupported > 0) '$unsupported unsupported',
      if (conflicts > 0) '$conflicts already in use',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            added + skipped + failures.length == 0
                ? 'No audio files found.'
                : '$added added · $skipped skipped · ${failures.length} failed',
          ),
        ),
        if (reasons.isNotEmpty) Text('Skipped: ${reasons.join(', ')}.'),
        if (failures.length == 1) Text(failures.single),
        if (failures.length > 1)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            title: const Text('Show upload errors'),
            children: [for (final failure in failures) Text(failure)],
          ),
      ],
    );
  }

  Future<void> _delete(Tape tape) => _perform(
    () async {
      await widget.api.deleteTape(tape);
      if (mounted) setState(() => _tapes.remove(tape));
      return tape.isExample ? 'Example removed.' : 'Audio deleted.';
    },
    tape.isExample
        ? 'Could not remove the example. Try again.'
        : 'Could not delete the file. Try again.',
  );

  String _fileName(Tape tape) => tape.url.pathSegments.skip(1).join('/');

  Widget _tapeRow(Tape tape) {
    final name = tape.isExample ? tape.title : _fileName(tape);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(tape.title),
      isThreeLine: tape.category.isNotEmpty,
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tape.isExample ? 'Bundled example' : name),
          if (tape.category.isNotEmpty) Text(tape.category),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Edit $name',
            onPressed: _busy ? null : () => _editTape(tape),
            icon: const Icon(Icons.edit_outlined),
          ),
          IconButton(
            tooltip: tape.isExample ? 'Remove $name' : 'Delete $name',
            onPressed: _busy ? null : () => _delete(tape),
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
    );
  }

  Widget _quoteRow(CompletionQuote quote, int index) => ListTile(
    dense: true,
    contentPadding: EdgeInsets.zero,
    title: Text(quote.text, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: quote.author.isEmpty
        ? null
        : Text(quote.author, maxLines: 1, overflow: TextOverflow.ellipsis),
    onTap: _busy ? null : () => _editQuote(index),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Edit quote ${index + 1}',
          onPressed: _busy ? null : () => _editQuote(index),
          icon: const Icon(Icons.edit_outlined),
        ),
        IconButton(
          tooltip: 'Remove quote ${index + 1}',
          onPressed: _busy ? null : () => _removeQuote(index),
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    ),
  );

  Widget _quoteList() {
    final start = _quotePage * _pageSize;
    final visible = _quotes.skip(start).take(_pageSize);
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
        const SizedBox(height: 8),
        for (final (offset, quote) in visible.indexed)
          _quoteRow(quote, start + offset),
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

  Widget _content(BuildContext context) => SingleChildScrollView(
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
              trailing: DropdownButton<DeckTheme>(
                value: _theme,
                onChanged: _busy ? null : _changeTheme,
                items: const [
                  DropdownMenuItem(value: DeckTheme.dark, child: Text('Dark')),
                  DropdownMenuItem(
                    value: DeckTheme.light,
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
            Text(
              'Completion quotes',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            _quoteList(),
            const SizedBox(height: 24),
            const Divider(),
            const SizedBox(height: 12),
            Text('Your media', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  icon: const Icon(Icons.upload_file),
                  onPressed: _busy ? null : () => _upload(widget.pickAudio),
                  label: const Text('Add audio files'),
                ),
                if (widget.pickFolder case final pick?)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.folder_open),
                    onPressed: _busy ? null : () => _upload(pick),
                    label: const Text('Add folder'),
                  ),
              ],
            ),
            if (_uploadProgress case (:final current, :final total)) ...[
              const SizedBox(height: 8),
              Semantics(
                liveRegion: true,
                child: Text('Uploading $current of $total…'),
              ),
              const SizedBox(height: 4),
              LinearProgressIndicator(value: (current - 1) / total),
            ],
            if (_uploadReport case final report?) ...[
              const SizedBox(height: 8),
              _uploadResult(report),
            ],
            if (_tapes.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('No tapes found.'),
              ),
            for (final tape in _tapes) _tapeRow(tape),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _expired
            ? const Center(
                child: Text('Your session expired. Go back to sign in.'),
              )
            : !_ready
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('Could not load settings.'),
                    TextButton(
                      onPressed: _load,
                      child: const Text('Try again'),
                    ),
                  ],
                ),
              )
            : _content(context),
      ),
    ),
  );
}
