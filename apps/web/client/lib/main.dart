import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

import 'api.dart';
import 'app.dart';
import 'browser_audio.dart';
import 'browser_picker.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Expose the web accessibility tree from the first frame.
  SemanticsBinding.instance.ensureSemantics();
  final api = TapeDeckApi(http.Client(), Uri.base.resolve('/'));
  runApp(
    TapeDeckApp(
      api: api,
      audio: BrowserAudio(),
      pickAudio: pickBrowserAudio,
      pickFolder: browserFolderPicker,
      quoteFiles: browserQuoteFiles,
    ),
  );
  WidgetsBinding.instance.addPostFrameCallback(
    (_) => web.document.getElementById('loading')?.remove(),
  );
}
