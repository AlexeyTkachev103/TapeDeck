import 'package:flutter/foundation.dart';

abstract class TapeAudio extends ChangeNotifier {
  double get position;
  double? get duration;
  bool get paused;
  bool get failed;
  Stream<void> get ended;
  Future<void> start(Uri uri);
  Future<void> play();
  void pause();
  void seek(double seconds);
  void stop();
}
