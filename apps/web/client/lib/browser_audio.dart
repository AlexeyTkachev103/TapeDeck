import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'audio.dart';

class BrowserAudio extends TapeAudio {
  BrowserAudio() {
    _element.setAttribute('hidden', '');
    _element.id = 'tapedeck-audio';
    web.document.body?.append(_element);
    for (final event in [
      'play',
      'pause',
      'timeupdate',
      'loadedmetadata',
      'durationchange',
      'error',
      'ended',
    ]) {
      final handler = ((web.Event _) {
        if (event == 'ended') _ended.add(null);
        if (event == 'error') _failed = true;
        notifyListeners();
      }).toJS;
      _events[event] = handler;
      _element.addEventListener(event, handler);
    }
  }

  final _element = web.HTMLAudioElement();
  final _ended = StreamController<void>.broadcast();
  final _events = <String, JSFunction>{};
  bool _failed = false;
  bool _disposed = false;
  int _generation = 0;

  @override
  double get position =>
      _element.currentTime.isFinite ? _element.currentTime : 0;
  @override
  double? get duration => _element.duration.isFinite && _element.duration > 0
      ? _element.duration
      : null;
  @override
  bool get paused => _element.paused;
  @override
  bool get failed => _failed;
  @override
  Stream<void> get ended => _ended.stream;

  @override
  Future<void> start(Uri uri) {
    _generation++;
    _failed = false;
    _element.src = uri.toString();
    return play();
  }

  @override
  Future<void> play() async {
    final generation = _generation;
    try {
      await _element.play().toDart;
      if (_failed && !_disposed && generation == _generation) {
        _failed = false;
        notifyListeners();
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        _failed = true;
        notifyListeners();
      }
    }
  }

  @override
  void pause() => _element.pause();

  @override
  void seek(double seconds) {
    if (duration != null) _element.currentTime = seconds.clamp(0, duration!);
  }

  @override
  void stop() {
    _generation++;
    _element.pause();
    _element.removeAttribute('src');
    _element.load();
    _failed = false;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final entry in _events.entries) {
      _element.removeEventListener(entry.key, entry.value);
    }
    stop();
    _element.remove();
    unawaited(_ended.close());
    super.dispose();
  }
}
